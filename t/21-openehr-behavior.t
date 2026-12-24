#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
use JSON::XS qw(encode_json);
use Convert::Pheno::Source qw(source_adapter);
use Convert::Pheno::OpenEHR::ToBFF qw(
  do_openehr2bff resolve_openehr_patient_id resolve_openehr_embedded_patient_id
);
use Test::ConvertPheno qw(
  build_convert
  load_json_file
  temp_output_file
  write_json_file
  structured_files_match
);

my $gender = load_json_file('t/fixtures/openehr/in/gecco_personendaten.json');
my $ips    = load_json_file('t/fixtures/openehr/in/ips_canonical.json');
my $lab    = load_json_file('t/fixtures/openehr/in/laboratory_report.json');
my $corona = load_json_file('t/fixtures/openehr/in/compo_corona.json');

sub with_subject_id {
    my ( $composition, $id ) = @_;
    my %copy = %{$composition};
    $copy{subject} = {
        _type        => 'PARTY_SELF',
        external_ref => {
            id        => { _type => 'GENERIC_ID', value => $id, scheme => 'PMI' },
            namespace => 'PMI',
            type      => 'PERSON',
        },
    };
    return \%copy;
}

sub rewrite_admin_gender {
    my ( $node, $name, $code ) = @_;
    return unless defined $node;

    if ( ref($node) eq 'HASH' ) {
        if ( exists $node->{name}
            && ref( $node->{name} ) eq 'HASH'
            && defined $node->{name}{value}
            && $node->{name}{value} =~ /Administratives Geschlecht/i
            && exists $node->{value}
            && ref( $node->{value} ) eq 'HASH'
            && exists $node->{value}{defining_code}
            && ref( $node->{value}{defining_code} ) eq 'HASH' )
        {
            $node->{name}{value} = $name if defined $name;
            $node->{value}{defining_code}{code_string} = $code if defined $code;
            return 1;
        }

        for my $value ( values %{$node} ) {
            my $updated = rewrite_admin_gender( $value, $name, $code );
            return 1 if $updated;
        }

        return 0;
    }

    if ( ref($node) eq 'ARRAY' ) {
        for my $entry ( @{$node} ) {
            my $updated = rewrite_admin_gender( $entry, $name, $code );
            return 1 if $updated;
        }
    }

    return 0;
}

subtest 'openehr2bff aggregates canonical compositions into one individual' => sub {
    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => {
            patient      => { id => 'openehr-patient-1' },
            compositions => [ $gender, $ips ],
        },
        in_textfile => 0,
    );

    my $individual = $convert->openehr2bff;

    is( $individual->{id}, 'openehr-patient-1', 'uses patient id from the envelope' );
    is( $individual->{sex}{id}, 'NCIT:C20197', 'maps administrative gender to Beacon sex term' );
    is( scalar @{ $individual->{info}{openehr}{compositions} }, 2, 'preserves all source compositions under info.openehr' );
};

subtest 'openehr2bff emits first-class arrays from multiple canonical compositions' => sub {
    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => {
            patient      => { id => 'openehr-patient-2' },
            compositions => [ $gender, $ips, $lab, $corona ],
        },
        in_textfile => 0,
    );

    my $individual = $convert->openehr2bff;

    is( scalar @{ $individual->{diseases} }, 3, 'maps problem diagnosis entries to diseases' );
    is( scalar @{ $individual->{measurements} }, 2, 'maps multiple observations with values to measurements' );
    is( scalar @{ $individual->{phenotypicFeatures} }, 7, 'maps symptom screening observations to phenotypicFeatures' );
    is( scalar @{ $individual->{interventionsOrProcedures} }, 1, 'maps procedure actions to interventionsOrProcedures' );
    is( scalar @{ $individual->{treatments} }, 2, 'maps medication actions to treatments' );

    my ($loinc_measure) = grep {
        exists $_->{assayCode}
          && ref( $_->{assayCode} ) eq 'HASH'
          && exists $_->{assayCode}{id}
          && $_->{assayCode}{id} eq 'LOINC:2093-3'
    } @{ $individual->{measurements} };

    ok( defined $loinc_measure, 'keeps coded laboratory observations as first-class measurements' );
    is( $loinc_measure->{measurementValue}{value}, 203, 'preserves numeric result values for coded lab measurements' );

    my ($present_feature) = grep { exists $_->{excluded} && $_->{excluded} == 0 }
      @{ $individual->{phenotypicFeatures} };
    my ($absent_feature) = grep { exists $_->{excluded} && $_->{excluded} == 1 }
      @{ $individual->{phenotypicFeatures} };

    ok( defined $present_feature, 'marks present symptoms as non-excluded phenotypic features' );
    ok( defined $absent_feature, 'marks absent symptoms as excluded phenotypic features' );

    my $tmp_file = temp_output_file( suffix => '.json', dir => 't' );
    write_json_file( $tmp_file, [$individual] );
    ok(
        structured_files_match( 't/fixtures/openehr/out/bff/2.3.0/individuals.json', $tmp_file ),
        'matches the openEHR fixture snapshot'
    );
};

subtest 'openehr2bff omits raw provenance when source_info is disabled' => sub {
    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => {
            patient      => { id => 'openehr-patient-no-source' },
            compositions => [ $gender, $ips, $lab ],
        },
        in_textfile => 0,
        source_info => 0,
    );

    my $individual = $convert->openehr2bff;

    ok( !exists $individual->{info}{openehr}, '--no-source-info omits the source compositions' );
    ok( @{ $individual->{diseases} }, 'mapped diseases remain available' );
    ok( @{ $individual->{measurements} }, 'mapped measurements remain available' );
    my @raw_source_items = grep {
        ref( $_->{_info} ) eq 'HASH' && exists $_->{_info}{openEHR}
    } ( @{ $individual->{diseases} }, @{ $individual->{measurements} } );
    is(
        scalar @raw_source_items,
        0,
        '--no-source-info omits item-level source nodes',
    );
};

subtest 'openehr2bff accepts openEHR ehr_id and ehr_status patient identifiers' => sub {
    {
        my $convert = build_convert(
            method      => 'openehr2bff',
            data        => {
                ehr_id       => { value => 'ehr-123' },
                compositions => [$gender],
            },
            in_textfile => 0,
        );

        my $individual = $convert->openehr2bff;
        is( $individual->{id}, 'ehr-123', 'uses ehr_id.value when present in the payload envelope' );
    }

    {
        my $convert = build_convert(
            method      => 'openehr2bff',
            data        => {
                ehr_id       => { value => 'ehr-123' },
                ehr_status   => {
                    subject => {
                        _type        => 'PARTY_SELF',
                        external_ref => {
                            id        => { _type => 'GENERIC_ID', value => 'subject-456', scheme => 'PMI' },
                            namespace => 'PMI',
                            type      => 'PERSON',
                        },
                    },
                },
                compositions => [$gender],
            },
            in_textfile => 0,
        );

        my $individual = $convert->openehr2bff;
        is( $individual->{id}, 'subject-456', 'prefers ehr_status.subject.external_ref.id.value over ehr_id when both are present' );
    }
};

subtest 'openehr2bff accepts PARTY_SELF external_ref identifiers inside compositions' => sub {
    my $gender_with_subject = load_json_file('t/fixtures/openehr/in/gecco_personendaten.json');
    $gender_with_subject->{subject} = {
        _type        => 'PARTY_SELF',
        external_ref => {
            id        => { _type => 'GENERIC_ID', value => 'subject-789', scheme => 'PMI' },
            namespace => 'PMI',
            type      => 'PERSON',
        },
    };

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => { compositions => [$gender_with_subject] },
        in_textfile => 0,
    );

    my $individual = $convert->openehr2bff;
    is( $individual->{id}, 'subject-789', 'uses PARTY_SELF.external_ref.id.value when present in a composition' );
};

subtest 'openehr2bff fails clearly when patient id cannot be resolved' => sub {
    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => { compositions => [$gender] },
        in_textfile => 0,
    );

    my $ok = eval { $convert->openehr2bff; 1 };
    ok( !$ok, 'conversion failed' );
    like( $@, qr/patient id/i, 'error mentions missing patient id' );
};

subtest 'openehr2bff groups multiple patients before mapping' => sub {
    my $patient_a = with_subject_id( $gender, 'patient-a' );
    my $patient_b = with_subject_id( $gender, 'patient-b' );

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => [
            { compositions => [$patient_a] },
            { compositions => [$patient_b] },
        ],
        in_textfile => 0,
    );

    my $individuals = $convert->openehr2bff;
    is( ref($individuals), 'ARRAY', 'returns an array for multi-patient openEHR input' );
    is( scalar @{$individuals}, 2, 'emits one individual per patient bucket' );
    is_deeply(
        [ map { $_->{id} } @{$individuals} ],
        [ 'patient-a', 'patient-b' ],
        'keeps deterministic patient ordering'
    );
    is( $individuals->[0]{sex}{id}, 'NCIT:C20197', 'maps first patient sex' );
    is( $individuals->[1]{sex}{id}, 'NCIT:C20197', 'maps second patient sex' );
};

subtest 'openehr2bff splits raw composition arrays when distinct patient ids are embedded per composition' => sub {
    my $patient_a = with_subject_id( $gender, 'patient-a' );
    my $patient_b = with_subject_id( $gender, 'patient-b' );

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => [ $patient_a, $patient_b ],
        in_textfile => 0,
    );

    my $individuals = $convert->openehr2bff;
    is( ref($individuals), 'ARRAY', 'returns an array for mixed-patient raw composition input' );
    is_deeply(
        [ map { $_->{id} } @{$individuals} ],
        [ 'patient-a', 'patient-b' ],
        'splits raw composition arrays by embedded patient id'
    );
};

subtest 'openehr2bff splits enveloped composition arrays by embedded patient ids even when the envelope has its own id' => sub {
    my $patient_a = with_subject_id( $gender, 'patient-a' );
    my $patient_b = with_subject_id( $gender, 'patient-b' );

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => {
            id           => 'envelope-1',
            compositions => [ $patient_a, $patient_b ],
        },
        in_textfile => 0,
    );

    my $individuals = $convert->openehr2bff;
    is( ref($individuals), 'ARRAY', 'returns an array for mixed-patient enveloped input' );
    is_deeply(
        [ map { $_->{id} } @{$individuals} ],
        [ 'patient-a', 'patient-b' ],
        'does not let the envelope id suppress patient splitting'
    );
};

subtest 'openehr2bff does not split raw composition arrays by composition-level ids' => sub {
    my $patient_a = with_subject_id( $gender, 'patient-a' );
    my $patient_b = with_subject_id( $ips,    'patient-a' );
    $patient_a->{id} = 'composition-a';
    $patient_b->{id} = 'composition-b';

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => [ $patient_a, $patient_b ],
        in_textfile => 0,
    );

    my $individual = $convert->openehr2bff;
    is( ref($individual), 'HASH', 'keeps one individual when embedded patient id is the same' );
    is( $individual->{id}, 'patient-a', 'uses embedded patient id instead of composition ids' );
};

subtest 'openehr2bff accepts administrative gender values beyond male and female' => sub {
    my $gender_other = load_json_file('t/fixtures/openehr/in/gecco_personendaten.json');
    ok(
        rewrite_admin_gender( $gender_other, 'Administrative gender', 'other' ),
        'updated the fixture to an English administrative gender node with code <other>'
    );

    my $convert = build_convert(
        method      => 'openehr2bff',
        data        => {
            patient      => { id => 'openehr-patient-other' },
            compositions => [$gender_other],
        },
        in_textfile => 0,
    );

    my $individual = $convert->openehr2bff;
    is( $individual->{sex}{id}, 'NCIT:C17998', 'maps administrative gender <other> to Beacon sex <Other>' );
    is( $individual->{sex}{label}, 'Other', 'preserves the expected Beacon sex label' );
};

subtest 'laboratory results distinguish zero, missing and one-sided ranges' => sub {
    my $assay = {
        _type => 'OBSERVATION', name => {value => 'Synthetic assay'},
        archetype_node_id => 'openEHR-EHR-OBSERVATION.laboratory_test_result.v1',
    };
    my $result = {
        _type => 'ELEMENT', name => {value => 'Result value'},
        value => {
            _type => 'DV_QUANTITY', magnitude => 0, units => 'mg/L',
            normal_range => {upper => {magnitude => 5, units => 'mg/L'}},
        },
    };
    my $composition = {
        _type => 'COMPOSITION',
        content => [
            {%$assay, data => {items => [{%$result, value => undef}]}},
            {%$assay, data => {items => [$result], origin => {value => '2025-01-02T10:00:00Z'}}},
            {%$assay, data => {items => [
                {%$result, value => {_type => 'DV_QUANTITY', magnitude => 3, units => 'mg/L',
                    normal_range => {lower => {magnitude => 0, units => 'mg/L'}}}},
            ]}},
        ],
    };
    my $person = build_convert(
        method => 'openehr2bff', in_textfile => 0, source_info => 0,
        data => {id => 'lab', compositions => [$gender, $composition]},
    )->openehr2bff;
    my $measurements = $person->{measurements};
    is( scalar @$measurements, 2, 'missing result is not a measurement' );
    is( $measurements->[0]{assayCode}{label}, 'Synthetic assay', 'falls back to the observation name' );
    is( $measurements->[0]{timeObserved}{timestamp}, '2025-01-02T10:00:00Z', 'keeps the observation origin' );
    ok( !exists $measurements->[1]{timeObserved}, 'does not reuse a previous timestamp' );
    my ($first, $second) = map { $_->{measurementValue} } @$measurements;
    is( $first->{value}, 0, 'zero result is retained' );
    is_deeply( $first->{_referenceRange}, {high => 5, unit => {label => 'mg/L'}},
        'no inferred lower bound' );
    is_deeply( $second->{_referenceRange}, {low => 0, unit => {label => 'mg/L'}},
        'zero lower bound retained without an inferred upper bound' );
};

subtest 'symptom presence needs an explicit answer, not a substring' => sub {
    my $screen = {
        _type => 'OBSERVATION', name => {value => 'Symptom A'},
        archetype_node_id => 'openEHR-EHR-OBSERVATION.symptom_sign_screening.v0',
        data => {items => [{
            _type => 'ELEMENT', name => {value => 'Vorhanden?'},
            value => {_type => 'DV_TEXT', value => 'Unknown'},
        }]},
    };
    my @cases = (
        ['Present', 0], [' vorhanden ', 0], ['Nicht vorhanden', 1], ['Not present', 1],
        ['Absent', 1], ['Unknown', undef], ['Possibly present', undef],
    );
    my @entries = map {
        my $answer = $screen->{data}{items}[0];
        +{%$screen, data => {items => [{%$answer, value => {_type => 'DV_TEXT', value => $_->[0]}}]}}
    } @cases;
    my $person = build_convert(
        method => 'openehr2bff', in_textfile => 0,
        data => {id => 'screen', compositions => [$gender, {_type => 'COMPOSITION', content => \@entries}]},
    )->openehr2bff;
    is($person->{phenotypicFeatures}[0]{featureType}{label}, 'Symptom A', 'preserves the symptom name');
    for my $i (0 .. $#cases) {
        my $feature = $person->{phenotypicFeatures}[$i];
        my ($status, $excluded) = @{$cases[$i]};
        is(exists $feature->{excluded} ? 0 + $feature->{excluded} : undef, $excluded, $status);
    }
};

subtest 'patient identity is not the document identifier' => sub {
    my $person = with_subject_id($gender, 'person-1');
    my $set = { id => 'document-1', compositions => $person };
    is( resolve_openehr_patient_id({}, $set), 'document-1', 'explicit envelope ID takes precedence' );
    is( resolve_openehr_embedded_patient_id($set), 'person-1', 'splitting uses the embedded ID instead' );
    is( resolve_openehr_embedded_patient_id([$gender, $person]), 'person-1', 'searches the full list' );

    my $status = { subject => {external_ref => {id => 'status-1'}} };
    is(resolve_openehr_patient_id({}, {patient => {id => {value => '001'}}}), '001',
        'nested patient ID is read as a value, not a stringified hash');
    is(resolve_openehr_patient_id({}, {patient => {id => []}, ehr_id => 'b'}), 'b',
        'a malformed identifier cannot override a usable ID');
    is(resolve_openehr_patient_id({}, {patient => {id => 0}, id => 'other'}), '0', 'zero is a valid patient ID');
    is( resolve_openehr_embedded_patient_id({%$set, ehr_status => $status}), 'status-1',
        'EHR status takes precedence over composition subject' );
    for my $in (
        { patient => {}, id => '', ehr_status => {}, ehr_id => 'ehr-1' },
        { patient => {id => ''}, id => {}, ehr_status => {subject => {}}, ehr_id => {value => 'ehr-1'} },
    ) {
        is( resolve_openehr_patient_id({}, $in), 'ehr-1', 'empty IDs fall through to EHR ID' );
    }
    for my $bad ( '', [], {}, {value => []}, {value => ''} ) {
        my $doc = { ehr_status => {subject => {external_ref => {id => $bad}}}, compositions => $person };
        is( resolve_openehr_embedded_patient_id($doc), 'person-1', 'malformed status ID is not a patient' );
    }

    my $multi = [$person, $gender, with_subject_id($gender, 'person-2')];
    eval { build_convert(method => 'openehr2bff', in_textfile => 0, data => $multi)->openehr2bff };
    like( $@, qr/mixes patient-identified and unidentified/, 'does not guess where the unassigned record belongs' );
    for my $bad ({patient => {id => []}}, {ehr_status => {subject => {external_ref => []}}}) {
        my $people = build_convert(method => 'openehr2bff', in_textfile => 0,
            data => {%$bad, compositions => [@$multi[0,2]]})->openehr2bff;
        is_deeply([map { $_->{id} } @$people], [qw(person-1 person-2)],
            'an unusable envelope identity does not combine distinct patients');
    }
};

subtest 'single-patient mapper rejects incomplete envelopes' => sub {
    for my $case (
        [undef, qr/does not contain any compositions/],
        [{compositions => []}, qr/does not contain any compositions/],
        [{compositions => [undef]}, qr/must be a JSON object/],
        [[{}], qr/canonical <COMPOSITION>/],
        [[{_type => 'OBSERVATION'}], qr/canonical <COMPOSITION>/],
        [[$gender], qr/patient id/],
        [{id => 'p', compositions => {_type => 'COMPOSITION'}}, qr/<sex>/],
    ) {
        eval { do_openehr2bff({}, $case->[0]) };
        like( $@, $case->[1], 'reports the missing part of the input' );
    }
    for my $pair ( ['female', 'NCIT:C16576'], ['UNKNOWN', 'NCIT:C46109'], ['unrecognized', undef] ) {
        my $comp = with_subject_id(load_json_file('t/fixtures/openehr/in/gecco_personendaten.json'), 'p');
        rewrite_admin_gender($comp, 'Administrative gender', $pair->[0]);
        my $out = eval { do_openehr2bff({}, [$comp]) };
        if (defined $pair->[1]) {
            is( $out->{sex}{id}, $pair->[1], "resolves $pair->[0] in a raw composition list" );
        } else {
            like( $@, qr/<sex>/, 'invalid gender is not an explicit unknown' );
        }
    }
};

subtest 'lab result groups preserve coded assays and report extra quantities' => sub {
    my $assay = { _type => 'DV_CODED_TEXT', value => 'Cholesterol',
        defining_code => { terminology_id => {value => 'LOINC'}, code_string => '2093-3' } };
    my $group = { _type => 'CLUSTER', name => {value => 'Result group'}, items => [
        undef, {}, {name => {value => 'Comment'}}, {name => {_type => 'DV_CODED_TEXT'}}, {name => $assay},
    ] };
    my $result = sub {
        return { _type => 'ELEMENT', name => {value => 'Result value'},
            value => { _type => 'DV_QUANTITY', @_ } };
    };
    my $time = '2025-03-04T10:00:00Z';
    my $lab = { _type => 'OBSERVATION', archetype_node_id => 'openEHR-EHR-OBSERVATION.lab_test-result.v1',
        data => { events => [{time => {value => $time}, items => [
            {_type => 'CLUSTER'}, {%$group, items => undef}, $group,
            {_type => 'ELEMENT'}, {_type => 'ELEMENT', name => {value => 'Result value'}, value => {_type => 'DV_TEXT'}},
            $result->(), $result->(magnitude => 150, units => 'mg/dL',
                normal_range => { lower => {magnitude => 100}, upper => {magnitude => 200, units => 'mg/dL'} }),
            $result->(magnitude => 160),
        ]}] } };
    my $engine = build_convert(method => 'openehr2bff', in_textfile => 0, collect_report => 1,
        data => {ehr_id => 'p', compositions => [$gender, {_type => 'COMPOSITION', content => [$lab]}]});
    my $m = $engine->openehr2bff->{measurements};
    is( scalar @$m, 1, 'one result per observation' );
    is_deeply( $m->[0]{assayCode}, {id => 'LOINC:2093-3', label => 'Cholesterol'}, 'code from cluster' );
    is( $m->[0]{timeObserved}{timestamp}, $time, 'event timestamp' );
    is( $m->[0]{measurementValue}{value}, 150, 'first complete quantity' );
    is_deeply( $m->[0]{measurementValue}{referenceRange},
        {low => 100, high => 200, unit => {label => 'mg/dL', id => 'LOCAL:unit.mg%2FdL'}},
        'keeps both range limits and the unit given on the upper bound' );
    my $checks = $engine->conversion_report->{stages}[0]{checks};
    ok( grep( { $_->{status} eq 'unmapped' && $_->{source} =~ /magnitude/ } @$checks ),
        'the unselected quantity is reported' );
};

subtest 'unrecorded clinical details are not invented' => sub {
    my $element = sub { return { _type => 'ELEMENT', name => {value => $_[0]}, value => $_[1] } };
    my $procedure = { _type => 'ACTION', archetype_node_id => 'openEHR-EHR-ACTION.procedure.v1' };
    my $medication = { _type => 'ACTION', archetype_node_id => 'openEHR-EHR-ACTION.medication.v1' };
    my $symptom = { _type => 'OBSERVATION', archetype_node_id => 'openEHR-EHR-OBSERVATION.symptom_sign_screening.v0' };
    my $diagnosis = { _type => 'EVALUATION', archetype_node_id => 'openEHR-EHR-EVALUATION.problem_diagnosis.v1' };
    my $data = { _type => 'COMPOSITION', content => [
        $procedure, $medication, $symptom, $diagnosis,
        {%$procedure, description => [$element->('Procedure name', 'Biopsy')]},
        {%$medication, description => [$element->('Medication item', {value => 'Example drug'})]},
        {%$symptom, name => {value => 'Cough'}},
        {%$diagnosis, data => [ map { $element->('Problem/Diagnosis name', $_) } undef, {}, '', [], {value => ''} ]},
    ] };
    my $out = build_convert(method => 'openehr2bff', in_textfile => 0, collect_report => 1,
        source_info => 0, data => {id => 'p', compositions => [$gender, $data]})->openehr2bff;
    ok( !exists $out->{diseases}, 'missing and malformed names produce no diagnosis' );
    for my $field (qw(treatments interventionsOrProcedures phenotypicFeatures)) {
        is( scalar @{$out->{$field}}, 1, "empty $field entries skipped" );
    }
    my $p = $out->{interventionsOrProcedures}[0];
    ok( !exists $data->{content}[4]{time}, 'reading a missing time leaves the original action untouched' );
    is( $p->{procedureCode}{label}, 'Biopsy', 'preserves plain text' );
    ok( !exists $p->{bodySite} && !exists $p->{dateOfProcedure}, 'no body site or date inferred' );
    my $t = $out->{treatments}[0];
    like( $t->{treatmentCode}{id}, qr/^openEHR:/, 'local drug name is not an ontology code' );
    ok( !exists $t->{routeOfAdministration}, 'route not inferred' );
    ok( !exists $out->{phenotypicFeatures}[0]{excluded}, 'missing symptom status does not imply absence' );
};

subtest 'action times are not medication intervals and incomplete codes stay local' => sub {
    my $action = { _type => 'ACTION', archetype_node_id => 'openEHR-EHR-ACTION.medication.v1',
        time => {value => '2025-01-01T10:00:00Z'} };
    my @items = map {
        +{%$action, description => [{ _type => 'ELEMENT', name => {value => 'Name'},
            value => {value => 'Example', defining_code => $_} }]}
    } (
        {}, {code_string => 'A'}, {code_string => '', terminology_id => {value => 'SNOMED'}},
        {code_string => 'B', terminology_id => {}}, {code_string => 'C', terminology_id => {value => 'openehr'}},
        {code_string => [], terminology_id => {value => 'SNOMED'}},
        {code_string => 'D', terminology_id => {value => []}},
        {code_string => 'E', terminology_id => {value => ' '}},
    );
    my $engine = build_convert(method => 'openehr2bff', in_textfile => 0, collect_report => 1,
        source_info => 0, data => {id => 'p', compositions => [$gender, {_type => 'COMPOSITION', content => \@items}]});
    my $person = $engine->openehr2bff;
    my $treatments = $person->{treatments};
    is(scalar @$treatments, scalar @items, 'text is still usable');
    ok(!grep({ $_->{treatmentCode}{id} !~ /^openEHR:/ } @$treatments), 'no incomplete CURIE');
    my ($check) = grep { $_->{source} eq 'Medication action time' } @{$engine->conversion_report->{stages}[0]{checks}};
    is($check->{status}, 'unmapped', 'time has no destination when source details are omitted');
};

subtest 'a measured value requires a named test, not necessarily a normal range' => sub {
    my $observation = {_type => 'OBSERVATION', archetype_node_id => 'openEHR-EHR-OBSERVATION.body_temperature.v2',
        data => [{_type => 'ELEMENT', name => {value => 'Temperatur'},
            value => {_type => 'DV_QUANTITY', magnitude => 37, units => '',
                normal_range => {lower => {}, upper => {}}}}]};
    my $engine = build_convert(method => 'openehr2bff', in_textfile => 0, collect_report => 1,
        data => {id => 'p', compositions => [$gender, {_type => 'COMPOSITION', content => [
            $observation, {%$observation, archetype_node_id => 'openEHR-EHR-OBSERVATION.lab_test-result.v1'},
            {%$observation, name => {value => 'Temperature'}, time => {}, origin => {}},
        ]}]});
    my $out = $engine->openehr2bff;
    is(scalar @{$out->{measurements}}, 1, 'unnamed measurements skipped');
    is_deeply($out->{measurements}[0]{measurementValue}, {value => 37}, 'no invented unit or range');
    my ($check) = grep { $_->{source} eq 'DV_QUANTITY.magnitude' } @{$engine->conversion_report->{stages}[0]{checks}};
    is($check->{count}, 1, 'only reports a copied value for a written measurement');
};

subtest 'quantity and range magnitudes are JSON numbers, not text' => sub {
    my $value = {
        _type => 'DV_QUANTITY', magnitude => '0.00', units => 'mg/L',
        normal_range => {lower => {magnitude => '0', units => 'mg/L'}, upper => {magnitude => '2.5'}},
    };
    my $assay = {
        _type => 'OBSERVATION', name => {value => 'Assay'},
        archetype_node_id => 'openEHR-EHR-OBSERVATION.laboratory_test_result.v1',
        data => {items => [{_type => 'ELEMENT', name => {value => 'Result value'}, value => $value}]},
    };
    my $data = {id => '001', compositions => [$gender, {_type => 'COMPOSITION', content => [$assay]}]};
    my $convert = sub {
        build_convert(method => 'openehr2bff', in_textfile => 0, data => $data, collect_report => 1)->openehr2bff;
    };
    my $out = $convert->();
    my $q = $out->{measurements}[0]{measurementValue};
    is(encode_json([$q->{value}, @{$q->{referenceRange}}{qw(low high)}]), '[0,0,2.5]',
        'zero and both limits stay numeric after reporting');
    is(encode_json([$out->{id}, $value->{magnitude}, $value->{normal_range}{lower}{magnitude}]),
        '["001","0.00","0"]', 'source precision and identity remain text');
    for my $bad (
        [$value, 'unknown', qr/number.*DV_QUANTITY\.magnitude/],
        [$value, 'Inf', qr/finite.*DV_QUANTITY\.magnitude/],
        [$value->{normal_range}{upper}, 'NaN', qr/finite.*normal_range\.upper/],
        [$value->{normal_range}{lower}, [], qr/number.*normal_range\.lower/],
    ) {
        local $bad->[0]{magnitude} = $bad->[1];
        eval { $convert->() };
        like($@, $bad->[2], 'invalid quantity identifies the field, not the value');
    }
};

subtest 'repeated patient envelopes are grouped once, in first-seen order' => sub {
    my $status = {subject => {external_ref => {id => {value => '001'}}}};
    my $documents = [
        {ehr_status => $status, compositions => $gender},
        {patient => {id => '1'}, compositions => $gender},
        {patient => {id => '001'}, compositions => {_type => 'COMPOSITION'}},
    ];
    my $file = temp_output_file(suffix => '.json');
    write_json_file($file, $documents);
    my $from_file = {in_file => $file, convertPheno => {version => 'test'}};
    my $reader = source_adapter($from_file, 'openehr');
    ok($reader->prepare && $reader->prepare, 'preparing a source twice is idempotent');
    is_deeply([map { $_->{patient}{id} } @{$from_file->{data}}], ['001', '1'], 'distinct text identifiers');
    is_deeply([map { scalar @{$_->{compositions}} } @{$from_file->{data}}], [2, 1],
        'nonconsecutive compositions linked to their owner only');
    is_deeply($from_file->{convertPheno}, {version => 'test'}, 'retains supplied metadata');

    my $person = do_openehr2bff({convertPheno => {version => 'test'}}, $from_file->{data}[0]);
    is($person->{info}{convertPheno}{version}, 'test', 'production output includes converter metadata');
    is(scalar @{$person->{info}{openehr}{compositions}}, 2, 'both original compositions are available');
    my $blank = source_adapter({data => undef}, 'openehr')->load;
    is_deeply($blank->data, [], 'an absent document is not a blank composition');
};

subtest 'incomplete demographic and terminology nodes cannot override a usable code' => sub {
    my $name = {value => 'Administrative gender'};
    my $partial = {_type => 'COMPOSITION', content => [
        undef, {name => {value => ''}}, {name => $name}, {name => $name, value => {}},
        {name => $name, value => {defining_code => {}}},
    ]};
    my $record = with_subject_id($gender, '001');
    my $out = do_openehr2bff({test => 1}, [$partial, $record]);
    is_deeply($out->{sex}, do_openehr2bff({test => 1}, $record)->{sex}, 'skips incomplete gender entries');
    is($out->{id}, '001', 'identity from an embedded party in a standalone composition');
};

done_testing;
