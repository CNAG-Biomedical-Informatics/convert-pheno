#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use JSON::XS qw(encode_json);
use Convert::Pheno::Audit::Conversion;
use Convert::Pheno::Audit::OMOP qw(
    check_beacon_event check_event check_person check_specimen
    check_term skip_ungrouped_row skip_beacon_events count_beacon_events
);
use Convert::Pheno::Audit::Phenopacket qw(
    check_phenopacket check_pxf_individual check_pxf_biosample
);

# Feed the auditor deliberately mismatched pairs. A successful round trip
# cannot exercise the checks that are supposed to catch missing output.
sub statuses {
    my ( $report, $source ) = @_;
    my %counts;
    for my $check ( @{ $report->summary->{checks} } ) {
        $counts{ $check->{status} } += $check->{count} if $check->{source} eq $source;
    }
    return \%counts;
}

subtest 'quantity comparison is numeric, person and visit keys are not' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new('omop2bff');
    my $context = { _report => $report, visit_occurrence => { 14 => { person_id => '001' } } };
    my $row = {
        person_id => '001', visit_occurrence_id => 14, value_as_number => '4.00',
        measurement_concept_id => 25, value_as_concept_id => '\N', unit_concept_id => '',
        value_as_source_concept_id => 0,
    };
    for my $output ( 4, 4.1, undef ) {
        my $event = defined $output ? { measurementValue => { quantity => { value => $output } } } : {};
        check_beacon_event( $context, 'measurements', $row, $event, { id => 1 } );
    }
    is_deeply( statuses($report, 'MEASUREMENT.value_as_number'),
        { preserved => 1, changed => 1, lost => 1 }, 'distinguish formatting, value change and data loss' );
    is_deeply( statuses($report, 'MEASUREMENT.person_id'), { mismatch => 3 }, 'leading zeroes matter in identifiers' );
    is_deeply( statuses($report, 'MEASUREMENT.visit_occurrence_id'), { lost => 3 }, 'visit existed but was dropped' );
    is_deeply( statuses($report, 'MEASUREMENT.value_as_source_concept_id'), {}, 'zero is not a source concept' );
    is_deeply( $report->summary->{resolution}, { attempted => 3, resolved => 0 },
        'a missing output term is a failed lookup, an empty source unit is not' );

    my $reverse = Convert::Pheno::Audit::Conversion->new('bff2omop');
    check_event( $reverse, 'measurements', {
        measurementValue => { quantity => { value => '4.0', referenceRange => { low => '0.00', high => 8 } } },
        _visit => { occurrence_id => 'visit-A', detail_id => 73 },
    }, { value_as_number => 4, range_low => 0, range_high => 9, visit_occurrence_id => 'bogus', visit_detail_id => '' },
        { person_id => 1 } );
    is_deeply( statuses($reverse, 'measurements.measurementValue.quantity.value'), { preserved => 1 }, 'reverse conversion' );
    is_deeply( statuses($reverse, 'measurements.measurementValue.quantity.referenceRange.low'),
        { preserved => 1 }, 'numeric lower bound zero' );
    is_deeply( statuses($reverse, 'measurements.measurementValue.quantity.referenceRange.high'),
        { changed => 1 }, 'wrong upper bound' );
    for my $field (qw(PERSON.person_id measurements._visit.occurrence_id measurements._visit.detail_id)) {
        is_deeply( statuses($reverse, $field), { lost => 1 }, "missing or invalid key: $field" );
    }
};

subtest 'out-of-range dates are not missing visits' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new('omop2bff');
    for my $pair ( [ '', undef ], [ '\N', 0 ], [ undef, '\N' ], [ '2020-03-05', '' ] ) {
        check_beacon_event( { _report => $report }, 'diseases',
            { condition_start_date => $pair->[0], visit_occurrence_id => $pair->[1], person_id => 2 },
            {}, { id => 2 } );
    }
    check_beacon_event( { _report => $report }, 'treatments',
        { drug_exposure_start_date => '1988-08-03' },
        { ageAtOnset => { age => { iso8601duration => 'P-2Y' } } }, {} );
    is_deeply( statuses($report, 'CONDITION_OCCURRENCE.condition_start_date'),
        { missing => 3, lost => 1 }, 'distinguish input nulls from missing derived ages' );
    is_deeply( statuses($report, 'CONDITION_OCCURRENCE.visit_occurrence_id'), {}, 'ignore empty visit references' );
    is_deeply( statuses($report, 'DRUG_EXPOSURE.drug_exposure_start_date'), { mismatch => 1 }, 'treatment before birth' );
};

subtest 'sample quantity, units and parent are checked independently' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new( 'omop2bff', ['biosamples'] );
    my $row = {
        specimen_id => 7, person_id => 1, quantity => '1.50', specimen_concept_id => 19,
        anatomic_site_concept_id => '\N', specimen_type_concept_id => 3,
    };
    my $quantity = { value => 2, unit => { label => 'mL' } };
    my $out = { id => '7', individualId => '2', sampleOriginType => { id => 'OHDSI:NA0000' },
        measurements => [ { measurementValue => { quantity => $quantity } } ] };
    check_specimen( $report, { %$row, unit_concept_id => '\N', unit_source_value => 'mL' }, $out );
    check_specimen( $report, $row, {} );
    for my $amount ( '', '\N' ) {
        check_specimen( $report, { %$row, quantity => $amount }, $out );
    }
    is_deeply( statuses($report, 'SPECIMEN.quantity'), { changed => 1, unmapped => 1 }, 'ignore null specimen quantities' );
    is_deeply( statuses($report, 'SPECIMEN.unit_source_value'), { label_only => 1 }, 'no concept inferred for a text unit' );
    is_deeply( statuses($report, 'SPECIMEN.person_id'), { mismatch => 4 }, 'wrong and missing parent' );
    is_deeply( statuses($report, 'SPECIMEN.specimen_concept_id'), { unresolved => 4 }, 'placeholder is not a real term' );
    is_deeply( statuses($report, 'SPECIMEN.anatomic_site_concept_id'), {}, 'null site has no lookup' );
};

subtest 'records skipped during grouping belong to the requested collection' => sub {
    my $samples = Convert::Pheno::Audit::Conversion->new( 'omop2bff', ['biosamples'] );
    skip_ungrouped_row( $samples, $_ ) for qw(SPECIMEN PERSON DRUG_EXPOSURE);
    is_deeply( [map { [@$_{qw(source target skipped)}] } @{ $samples->summary->{records} }],
        [['SPECIMEN','biosamples',1]], 'biosample-only run does not count unrelated rows' );
    my $report = Convert::Pheno::Audit::Conversion->new('omop2bff');
    skip_ungrouped_row( $report, 'VISIT_OCCURRENCE' );
    my $rows = { DRUG_EXPOSURE => [ {person_id => 19}, {person_id => 19} ], MEASUREMENT => [] };
    skip_beacon_events( $report, $rows, 'Duplicate', 1 );
    skip_beacon_events( $report, $rows, 'Missing person', 0 );
    count_beacon_events( $report, { DRUG_EXPOSURE => [ {} ] }, {} );
    my $stage = $report->summary;
    is( scalar @{ $stage->{records} }, 1, 'no event record for visit context or empty groups' );
    is_deeply( [@{$stage->{records}[0]}{qw(input written excluded skipped)}], [5,0,2,3], 'all five rows accounted for' );
    is_deeply( statuses($report, 'DRUG_EXPOSURE.person_id'), { excluded => 2, missing => 2 }, 'whole group is counted' );
};

subtest 'OMOP targets, review reasons and defaulted boundaries' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new('bff2omop');
    check_person( $report, { id => 'orig' }, {} );
    is_deeply( statuses($report, 'id'), { lost => 1 }, 'missing PERSON row' );
    check_event( $report, 'treatments', { doseIntervals => [ {interval => { end => '2025-01-21' }} ] },
        { drug_exposure_start_date => '2025-01-21', drug_exposure_end_date => '2025-01-21' }, {} );
    is_deeply( statuses($report, 'treatments.doseIntervals.interval.start'), { defaulted => 1 }, 'only the end is known' );
    check_event( $report, 'phenotypicFeatures',
        { _info => { OBSERVATION => { OMOP_columns => { value_as_date => '2024-06-11' } } } },
        { value_as_date => '2024-06-12' }, {} );
    is_deeply( statuses($report, 'phenotypicFeatures._info.OBSERVATION.OMOP_columns.value_as_date'),
        { changed => 1 }, 'OMOP 5.5 observation date changed' );
    check_term( $report, 'sex', { resolution => 'none', concept_id => 0, source_value => 'unknown',
        decision_reason => 'ambiguous match' } );
    check_term( $report, 'sex', { resolution => 'none', concept_id => 0 }, 'inactive' );
    is_deeply( statuses($report, 'sex'), { ambiguous => 1, ineligible => 1 }, 'separate conflicts from ineligible terms' );
};

subtest 'Phenopacket loss, exclusion flags and timestamps' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new('bff2pxf');
    my $term = { id => 'TEST:1', label => 'Finding' };
    my $moment = { age => { iso8601duration => 'P3Y' } };
    my $input = {
        diseases => { diseaseCode => $term, excluded => JSON::XS::true },
        treatments => [{ treatmentCode => $term }],
        measurements => [
            { observationMoment => $moment, measurementValue => { quantity => { value => '5.0' } } },
            { date => '2025-03-01', measurementValue => { quantity => { value => 25 } } },
            { observationMoment => $moment, measurementValue => { typedQuantities => [
                { quantityType => $term }, { quantity => { value => 2 } }
            ] } },
            { date => '2025-03-02' },
        ],
    };
    check_phenopacket( $report, $input, {
        subject => {}, diseases => [{ term => $term, excluded => JSON::XS::false }],
        measurements => [
            { timeObserved => $moment, value => { quantity => { value => 5 } } },
            { timeObserved => { timestamp => '2025-03-02T00:00:00Z' } },
        ],
    } );
    is_deeply( statuses($report, 'diseases.excluded'), { changed => 1 }, 'a negated condition became positive' );
    is_deeply( statuses($report, 'treatments.treatmentCode.id'), { lost => 1 }, 'missing medical action' );
    is_deeply( statuses($report, 'measurements.measurementValue.quantity.value'),
        { lost => 1, preserved => 1 }, 'quantity lost, not reformatted' );
    is_deeply( statuses($report, 'measurements.observationMoment'), { transformed => 1, lost => 1 }, 'time elements' );
    is_deeply( statuses($report, 'measurements.date'), { changed => 1, lost => 1 }, 'day shifted or absent' );
    is_deeply( statuses($report, 'measurements.measurementValue.typedQuantities.quantityType.id'),
        { lost => 1 }, 'typed result lost' );
};

subtest 'Phenopacket to Beacon: subject, clinical actions, observations and child samples' => sub {
    my $report = Convert::Pheno::Audit::Conversion->new('pxf2bff');
    my $term = { id => 'TEST:02', label => 'Observed' };
    my $packet = {
        subject => { id => 'A', date_of_birth => '1985-01-02' }, dateOfBirth => '1970-01-01',
        medicalActions => [{ treatment => {} }, { procedure => {} }],
        diseases => [{ term => $term }],
        phenotypicFeatures => [{ type => $term, negated => JSON::XS::false }],
        measurements => [
            { assay => $term, value => { ontologyClass => $term } },
            { assay => $term, value => { quantity => { value => 2 } } },
            { assay => $term, complexValue => { typedQuantities => [{ type => $term }] } },
            { assay => $term },
        ],
    };
    check_pxf_individual( $report, $packet, {
        id => 'A', info => { phenopacket => { dateOfBirth => '1985-01-02' } },
        measurements => [{ measurementValue => { id => 'TEST:02', label => 'Other' } }],
        phenotypicFeatures => [{ featureType => $term, excluded => JSON::XS::false }],
    } );
    is_deeply( statuses($report, 'subject.date_of_birth'), { preserved => 1 }, 'subject takes precedence over top-level alias' );
    is_deeply( statuses($report, 'phenotypicFeatures.negated'), { preserved => 1 }, 'false is not missing' );
    is_deeply( statuses($report, 'measurements.value.ontologyClass.label'), { changed => 1 }, 'label changed despite same ID' );
    is_deeply( statuses($report, 'measurements.value.quantity.value'), { lost => 1 }, 'lost numeric value' );
    is_deeply( statuses($report, 'measurements.complexValue.typedQuantities.type.id'), { lost => 1 }, 'lost typed result' );
    for my $field (qw(measurements.value medicalActions.treatment.agent medicalActions.procedure.code)) {
        is_deeply( statuses($report, $field), { defaulted => 1 }, "known default for $field" );
    }
    check_pxf_individual( $report, { date_of_birth => '2000-02-01' }, {} );
    is_deeply( statuses($report, 'date_of_birth'), { lost => 1 }, 'top-level date when there is no subject' );
    for my $pair ( [ undef, 'A' ], [ '', 'A' ], [ 'A', undef ], [ 'A', '' ], [ 'A', 'B' ] ) {
        check_pxf_biosample( $report, { sampleType => $term, materialSample => $term },
            { individualId => $pair->[1], sampleOriginType => $term }, $pair->[0] );
    }
    is_deeply( statuses($report, 'subject.id'), { preserved => 1, missing => 3, lost => 2, mismatch => 1 },
        'absent source, dropped parent and changed parent distinguished' );
    is_deeply( statuses($report, 'biosamples.materialSample.id'), { lost => 5 }, 'sample status dropped' );
};

subtest 'aggregate reports do not retain clinical values; optional previews stay bounded' => sub {
    my %examples;
    my $report = Convert::Pheno::Audit::Conversion->new('example', ['datasets'], \%examples);
    ok( !defined $report->sample_target, 'no biosample target for dataset metadata' );
    my $index = 0;
    for my $value ( { record => 'private' }, { id => [] }, { label => {} }, [ 'private' ], 'x' x 161 ) {
        $report->copied('unsafe' . ++$index, 'id', $value, undef);
    }
    is( scalar keys %examples, 0, 'nested or oversized values never copied to previews' );
    $report->source_term( 'code', 'term', 'local-example', { label => 'Test label' }, 1 );
    my ($example) = values %examples;
    is_deeply( $example, { input => 'local-example', output => 'Test label' }, 'label-only preview' );
    $report->copied( 'code' . $_, 'id', 'local-example', undef ) for 1 .. 205;
    is( scalar keys %examples, 200, 'strict cap on preview size' );
    unlike( encode_json($report->summary), qr/private|local-example|Test label/, 'no source values in summary' );
    $report->quantity('dose', 'amount', $_, 0, 'No dose') for undef, '', '\N';
    is_deeply( statuses($report, 'dose'), { defaulted => 3 }, 'fallback reported even if the default is zero' );
    $report->quantity( 'range', 'amount', $_->[0], $_->[1] ) for [ 'trace', 0 ], [ 0, 'trace' ];
    is_deeply( statuses($report, 'range'), { changed => 2 }, 'text is never coerced to numeric zero' );
    $report->date( 'sample.date', 'date', $_, undef ) for undef, '', '2020-02-02';
    is_deeply( statuses($report, 'sample.date'), { unmapped => 1 }, 'only the supplied date could be lost' );
};

done_testing;
