#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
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

subtest 'unknown symptom status is neither positive nor negative' => sub {
    my $screen = {
        _type => 'OBSERVATION', name => {value => 'Symptom A'},
        archetype_node_id => 'openEHR-EHR-OBSERVATION.symptom_sign_screening.v0',
        data => {items => [{
            _type => 'ELEMENT', name => {value => 'Vorhanden?'},
            value => {_type => 'DV_TEXT', value => 'Unknown'},
        }]},
    };
    my $person = build_convert(
        method => 'openehr2bff', in_textfile => 0,
        data => {id => 'screen', compositions => [$gender, {_type => 'COMPOSITION', content => [$screen]}]},
    )->openehr2bff;
    my $feature = $person->{phenotypicFeatures}[0];
    is( $feature->{featureType}{label}, 'Symptom A', 'preserves the symptom name' );
    ok( !exists $feature->{excluded}, 'does not infer presence or absence' );
};

done_testing;
