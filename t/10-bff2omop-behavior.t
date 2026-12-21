#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use JSON::PP ();
use Test::More;
use Test::Exception;
use Test::Warn;
use Convert::Pheno::BFF::ToOMOP qw(do_bff2omop);
use File::Temp qw(tempdir);
use Test::ConvertPheno qw(build_convert test_ohdsi_db_dir);

subtest 'explicitly excluded diagnoses are not OMOP conditions, even without reporting' => sub {
    my $pxf = [{
        id => 'packet', subject => {id => 'example', sex => 'FEMALE'},
        diseases => [{term => {id => 'SNOMED:195967001', label => 'Asthma'}, excluded => JSON::PP::true}],
    }];
    my $bff = build_convert(method => 'pxf2bff', in_textfile => 0, data => $pxf)->pxf2bff;
    ok( $bff->[0]{diseases}[0]{excluded}, 'Beacon preserves the Phenopacket exclusion' );

    my $fhir = {resourceType => 'Bundle', type => 'collection', entry => [
        {resource => {resourceType => 'Patient', id => 'example', gender => 'female'}},
        map { +{resource => {
            resourceType => 'Condition', subject => {reference => 'Patient/example'},
            code => {text => 'Asthma'}, verificationStatus => {coding => [{code => $_}]},
        } } } qw(refuted entered-in-error)
    ]};
    for my $case ( ['pxf2omop', $pxf], ['fhir2omop', $fhir] ) {
        my ($method, $data) = @$case;
        my $convert = build_convert(
            method => $method, data => $data, in_textfile => 0,
            ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
        );
        my $tables = $convert->$method;
        is( scalar @{ $tables->{PERSON} }, 1, "$method retains the person" );
        is( scalar @{ $tables->{CONDITION_OCCURRENCE} || [] }, 0, "$method omits refuted diagnoses" );
    }
};

subtest 'Phenopacket onset timestamps and sub-year ages reach OMOP without a birth date' => sub {
    my $convert = build_convert(
        method           => 'pxf2omop',
        in_textfile      => 0,
        ohdsi_db         => 1,
        path_to_ohdsi_db => test_ohdsi_db_dir(),
        data => [{
            subject => { id => 'example' },
            phenotypicFeatures => [
                { type => { label => 'Fever' }, onset => { timestamp => '2021-02-01T05:00:00Z' } },
                { type => { label => 'Seizure' }, onset => { age => { iso8601duration => 'P9M' } } },
            ],
        }],
    );
    my $tables;
    warnings_like { $tables = $convert->pxf2omop }
      [ qr/Unsupported duration format: P9M/, qr/New OMOP person_id values assigned: 1\b/ ],
      'reports both the unsupported age and the assigned person ID';
    is_deeply( [ map { $_->{observation_date} } @{ $tables->{OBSERVATION} } ],
        ['2021-02-01', '1900-01-01'], 'keeps the timestamp date and defaults only the unsupported age' );
};

subtest 'geographicOrigin preservation is not an ethnicity lookup failure' => sub {
    my $tmp = tempdir(CLEANUP => 1);
    my $convert = build_convert(method => 'bff2omop', term_audit_file => "$tmp/audit.tsv");
    $convert->{term_audit_file} = "$tmp/audit.tsv"; # Private mapper test bypasses request setup.
    my @lookups;
    no warnings 'redefine';
    local *Convert::Pheno::BFF::ToOMOP::inverse_map = sub {
        my ($type, $term) = @_;
        push @lookups, $type;
        return (0, $term->{label}, 0, {}) if $type eq 'gender';
        return (38003563, $term->{label}, 38003563, {target_domain => 'Ethnicity'});
    };
    my $bff = {sex => {label => 'male'}, geographicOrigin => {id => 'GAZ:00002641', label => 'England'}};
    my $omop = {};
    Convert::Pheno::BFF::ToOMOP::_map_person($convert, $bff, $omop, 1);
    is($omop->{PERSON}{ethnicity_source_value}, 'England', 'preserves geography as source text');
    is($omop->{PERSON}{ethnicity_concept_id}, 0, 'does not assign an ethnicity concept');
    is($omop->{PERSON}{ethnicity_source_concept_id}, 0, 'does not assign a source ethnicity concept');
    is_deeply(\@lookups, ['gender'], 'never searches geography in the ethnicity vocabulary');
    my $review = $convert->{_term_audit_writer}->review;
    is($review->{counts}{preserve_source}, 1, 'records the distinct preserved category');
    is($review->{counts}{resolve_or_accept_fallback}, 0, 'does not count preservation as unresolved');
    my $row = $review->{rows}[0];
    is($row->{source_field}, 'geographicOrigin', 'audit identifies the actual source field');
    is($row->{effective_search_mode}, 'not_used', 'audit records that no search was performed');
    ok(!defined($row->{converted_term_id}), 'does not invent a placeholder ontology identifier');
    Convert::Pheno::BFF::ToOMOP::_map_person($convert, {%$bff, ethnicity => {label => 'Hispanic'}}, $omop, 2);
    is($omop->{PERSON}{ethnicity_concept_id}, 38003563, 'real ethnicity takes priority');
    is($omop->{PERSON}{ethnicity_source_value}, 'Hispanic', 'does not overwrite a resolved ethnicity');
    is($convert->{_term_audit_writer}->review->{counts}{preserve_source}, 1, 'does not log unused geography');
    $convert->finalize_term_audit;
};

{
    no warnings 'redefine';

    local *Convert::Pheno::BFF::ToOMOP::inverse_map = sub {
        my ( $mapping_type, $hashref, $key, $self ) = @_;
        return ( 9000, $hashref->{$key} // '' );
    };

    my $bff = {
        id   => 123,
        sex  => { label => 'male' },
        info => {
            phenopacket => { dateOfBirth => '2000-01-01T00:00:00Z' },
        },
        diseases => [
            {
                diseaseCode => { label => 'Disease A' },
            },
        ],
        interventionsOrProcedures => [
            {
                procedureCode => { label => 'Procedure A' },
            },
        ],
        measures => [
            {
                assayCode        => { label => 'Scalar measure' },
                date             => '2017-05-04',
                observationMoment => '2020-03-20T00:00:00Z',
                measurementValue => 7,
            },
            {
                assayCode => { label => 'Quantity measure' },
                date => '',
                observationMoment => '2020-03-20T00:00:00Z',
                measurementValue => {
                    quantity => {
                        value => 10,
                        unit  => { label => 'Milligram' },
                        referenceRange => {
                            low  => 2,
                            high => 20,
                        },
                    },
                },
                procedure => {
                    procedureCode => { label => 'Procedure B' },
                },
            },
            {
                assayCode => { label => 'Missing value measure' },
            },
            {
                assayCode => { label => 'Categorical measure' },
                date => '  ',
                observationMoment => { iso8601duration => 'P3Y' },
                measurementValue => {
                    id    => 'CDISC:LBSTRESC.NEGATIVE',
                    label => 'Negative',
                },
            },
        ],
        treatments => [
            {
                treatmentCode => { label => 'Treatment A' },
                routeOfAdministration => { label => 'Route A' },
                ageOfOnset => { age => { iso8601duration => 'P2Y' } },
                cumulativeDose => {
                    unit  => { label => 'week' },
                    value => 2,
                },
            },
            {
                treatmentCode => { label => 'Treatment B' },
                routeOfAdministration => { label => 'Route B' },
                doseIntervals => [
                    {
                        quantity => {
                            value => 5,
                            unit  => { label => 'Milligram' },
                        },
                    },
                ],
                cumulativeDose => {
                    unit  => { label => 'day' },
                    value => 9,
                },
                _visit => { occurrence_id => 77, detail_id => 88 },
            },
            {
                treatmentCode => { label => 'Treatment C' },
                routeOfAdministration => { label => 'Route C' },
                doseIntervals => [
                    {
                        interval => {
                            start => '2005-06-01T00:00:00Z',
                        },
                    },
                ],
            },
        ],
    };

    my $got = do_bff2omop( bless( {}, 'Convert::Pheno' ), $bff );

    is( $got->{PERSON}{person_id}, 123, 'preserves numeric person id' );
    is( $got->{PERSON}{year_of_birth}, '2000', 'extracts year of birth' );
    is( $got->{CONDITION_OCCURRENCE}[0]{condition_start_date}, '1900-01-01', 'uses default disease date without ageOfOnset' );
    is( $got->{PROCEDURE_OCCURRENCE}[0]{procedure_date}, '1900-01-01', 'uses default procedure date when missing' );
    is( $got->{PROCEDURE_OCCURRENCE}[0]{procedure_datetime}, '1900-01-01T00:00:00Z', 'uses default procedure timestamp when missing' );

    is_deeply( [ map { $_->{measurement_date} } @{ $got->{MEASUREMENT} } ],
        [ '2017-05-04', '2020-03-20', '1900-01-01', '1900-01-01' ],
        'uses the measurement date, then the observation timestamp, then the required date fallback' );
    ok( !defined $got->{MEASUREMENT}[2]{measurement_datetime}
        && !defined $got->{MEASUREMENT}[2]{measurement_time}, 'leaves optional measurement times empty' );
    is( $got->{MEASUREMENT}[0]{value_as_number}, 7, 'maps scalar measurement value' );
    is( $got->{MEASUREMENT}[0]{measurement_type_concept_id}, 0, 'uses default measurement type without procedure' );
    is( $got->{MEASUREMENT}[1]{value_as_number}, 10, 'maps quantity measurement value' );
    is( $got->{MEASUREMENT}[1]{range_low}, 2, 'maps quantity reference low' );
    is( $got->{MEASUREMENT}[1]{range_high}, 20, 'maps quantity reference high' );
    is( $got->{MEASUREMENT}[1]{measurement_type_concept_id}, 0, 'does not treat a measurement procedure as OMOP provenance' );
    is( $got->{MEASUREMENT}[2]{value_as_number}, -1, 'defaults missing measurement value to -1' );
    is( $got->{MEASUREMENT}[3]{value_as_concept_id}, 9000, 'maps categorical measurement values to OMOP concepts' );
    is( $got->{MEASUREMENT}[3]{value_source_value}, 'Negative', 'preserves categorical measurement source values' );

    is( $got->{DRUG_EXPOSURE}[0]{drug_exposure_start_date}, '2002-01-01', 'derives treatment start date from ageOfOnset' );
    is( $got->{DRUG_EXPOSURE}[0]{drug_exposure_end_date}, '2002-01-01', 'defaults treatment end date to start date' );
    is( $got->{DRUG_EXPOSURE}[0]{quantity}, -1, 'defaults treatment quantity when doseIntervals are missing' );
    is( $got->{DRUG_EXPOSURE}[0]{days_supply}, 14, 'derives days supply from cumulativeDose value and unit' );
    is( $got->{DRUG_EXPOSURE}[1]{drug_exposure_start_date}, '1900-01-01', 'falls back to the default treatment start date when doseIntervals lack interval dates' );
    is( $got->{DRUG_EXPOSURE}[1]{drug_exposure_end_date}, '1900-01-01', 'falls back to the default treatment end date when doseIntervals lack interval dates' );
    is( $got->{DRUG_EXPOSURE}[1]{quantity}, 5, 'uses first dose interval quantity when present' );
    is( $got->{DRUG_EXPOSURE}[1]{days_supply}, 9, 'uses cumulativeDose duration rather than dose quantity for days supply' );
    is( $got->{DRUG_EXPOSURE}[1]{visit_occurrence_id}, 77, 'attaches visit occurrence id' );
    is( $got->{DRUG_EXPOSURE}[1]{visit_detail_id}, 88, 'attaches visit detail id' );
    is( $got->{DRUG_EXPOSURE}[2]{drug_exposure_start_date}, '2005-06-01', 'maps treatment start date from dose interval start timestamp' );
    is( $got->{DRUG_EXPOSURE}[2]{drug_exposure_end_date}, '2005-06-01', 'reuses the available dose interval date for treatment end date when end is missing' );
}

{
    no warnings 'redefine';

    local *Convert::Pheno::BFF::ToOMOP::inverse_map = sub {
        my ( $mapping_type, $hashref, $key, $self ) = @_;
        return ( 9000, $hashref->{$key} // '' );
    };

    my $bff = {
        id   => 'subject-a',
        sex  => { label => 'male' },
        info => { dateOfBirth => '2000-01-01T00:00:00Z' },
        diseases => [
            {
                diseaseCode => { label => 'Disease A' },
                _visit      => {
                    occurrence_id => 'visit-alpha',
                    composite     => 'subject-a.week-0',
                },
            },
        ],
        treatments => [
            {
                treatmentCode => { label => 'Treatment A' },
                routeOfAdministration => { label => 'Route A' },
                _visit => {
                    occurrence_id => 'visit-alpha',
                    composite     => 'subject-a.week-0',
                },
            },
        ],
    };

    my $got = do_bff2omop( bless( {}, 'Convert::Pheno' ), $bff );

    is( $got->{PERSON}{person_id}, 1, 'allocates a surrogate numeric person id for nonnumeric ids' );
    is( $got->{PERSON}{person_source_value}, 'subject-a', 'preserves original person id in person_source_value' );
    is( $got->{CONDITION_OCCURRENCE}[0]{visit_occurrence_id}, 1, 'allocates a surrogate numeric visit id for nonnumeric visit ids' );
    is( $got->{DRUG_EXPOSURE}[0]{visit_occurrence_id}, 1, 'reuses the same surrogate visit id for the same composite visit key' );
}

warning_like {
    my @result = Convert::Pheno::BFF::ToOMOP::inverse_map(
        'unknown',
        { label => 'x' },
        'label',
        undef,
    );
    is_deeply( \@result, [ 0, '', 0 ], 'unknown inverse mapping falls back to zeros' );
} qr/Unknown mapping type <unknown>/, 'inverse_map warns on unknown mapping type';

dies_ok {
    do_bff2omop( bless( {}, 'Convert::Pheno' ), { subject => { id => 'pxf-like' } } );
} 'do_bff2omop dies on non-BFF input';

is( do_bff2omop( bless( {}, 'Convert::Pheno' ), undef ), undef, 'do_bff2omop returns undef on missing input' );

done_testing();
