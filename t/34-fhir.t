#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use JSON::XS;
use Storable qw(dclone);
use Test::Exception;
use Test::More;

use Convert::Pheno;
use Convert::Pheno::FHIR::Profile::MCode qw(has_profile);
use Convert::Pheno::FHIR::ToBFF qw(run_fhir_to_bundle);
use Convert::Pheno::FHIR::Util qw(
    canonical_reference reference_aliases resolve_reference
    codeable_concept_to_term coding_to_term quantity_unit_to_term source_term
);
use Convert::Pheno::Source qw(source_adapter);
use Test::ConvertPheno qw(load_json_file);

my $fixture_file = 't/fixtures/fhir/r4/in/patient-bundle.json';
my $fixture      = load_json_file($fixture_file);
my $patient_id   = '5b24c87b-6223-f5b4-51e9-82051159bd1d';
my $mcode_fixture_file =
  't/fixtures/fhir/r4/in/mcode-patient-bundle-jenny-m.json';

ok(
    has_profile(
        {
            meta => {
                profile => [
                    'http://hl7.org/fhir/us/mcode/StructureDefinition/mcode-primary-cancer-condition|4.0.0'
                ],
            },
        },
        'mcode-primary-cancer-condition',
    ),
    'mCODE detection accepts a versioned canonical profile URL'
);

ok(
    !has_profile(
        {
            meta => {
                profile => [
                    'http://hl7.org/fhir/us/mcode/StructureDefinition/mcode-primary-cancer-condition|3.0.0'
                ],
            },
        },
        'mcode-primary-cancer-condition',
    ),
    'mCODE 4.0 mapping is not applied to an explicitly unsupported profile version'
);

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'fhir2bff',
            in_files => [$fixture_file],
            test     => 1,
        }
    );
    my $source = source_adapter( $convert, 'fhir' )->load;

    is( scalar @{ $source->data }, 1, 'FHIR source emits one patient bucket' );
    is( $source->data->[0]{id}, $patient_id, 'FHIR source retains the Patient id' );
    is(
        scalar @{ $source->data->[0]{resources} },
        9,
        'FHIR source associates every patient-scoped resource across reference forms'
    );
    is(
        $source->artifact('bundle_metadata')->[0]{type},
        'collection',
        'FHIR source exposes Bundle metadata'
    );
    is(
        $source->artifact('derived_entity_overrides')->{datasets}{id},
        'research-study-1',
        'FHIR ResearchStudy prepopulates derived dataset metadata'
    );
    is(
        $source->artifact('derived_entity_overrides')->{cohorts}{id},
        'research-cohort-1',
        'FHIR Group prepopulates derived cohort metadata'
    );
    ok( $source->owned, 'normalized FHIR patient buckets are adapter-owned' );
}

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'fhir2bff',
            in_files => [$fixture_file],
            test     => 1,
        }
    );
    my $individuals = $convert->fhir2bff;
    my $expected    = load_json_file('t/fixtures/fhir/r4/out/bff/2.3.0/individuals.json');

    is_deeply( $individuals, $expected, 'fhir2bff matches the validated fixture' );
    is(
        $individuals->[0]{diseases}[0]{diseaseCode}{id},
        'SNOMEDCT:307426000',
        'FHIR Condition maps its coding to a disease CURIE'
    );
    is(
        $individuals->[0]{measurements}[0]{assayCode}{id},
        'LOINC:5792-7',
        'FHIR Observation maps its assay coding'
    );
    is(
        $individuals->[0]{phenotypicFeatures}[0]{featureType}{id},
        'HP:0001250',
        'HPO-coded Observation maps to a phenotypic feature'
    );
    is(
        $individuals->[0]{info}{phenopacket}{biosamples}[0]{measurements}[0]{assay}{id},
        'LOINC:718-7',
        'Specimen-linked Observation remains attached to its PXF biosample'
    );
    is_deeply(
        $individuals->[0]{info}{phenopacket}{biosamples}[0]{materialSample},
        {
            id    => 'FHIR:SpecimenStatus.available',
            label => 'Available',
        },
        'FHIR Specimen status retains its source code with the canonical display'
    );
}

{
    my $individuals = Convert::Pheno->new(
        {
            method   => 'fhir2bff',
            in_files => [$mcode_fixture_file],
            test     => 1,
        }
    )->fhir2bff;
    my $individual = $individuals->[0];

    is(
        $individual->{id},
        'cancer-patient-jenny-m',
        'official mCODE Bundle maps its cancer patient'
    );
    is(
        $individual->{diseases}[0]{stage}{id},
        'SNOMEDCT:1222806003',
        'mCODE primary cancer Condition maps its summary stage'
    );
    is(
        $individual->{info}{fhir}{profiles}{mcode}{supportedVersion},
        '4.0.0',
        'mCODE provenance identifies the supported profile version'
    );
    ok(
        ( scalar grep { $_ eq 'mcode-genomic-variant' }
              @{ $individual->{info}{fhir}{profiles}{mcode}{detectedProfiles} } ),
        'mCODE provenance records detected oncology profiles'
    );
    ok(
        ( scalar grep { $_ eq 'mcode-patient-bundle' }
              @{ $individual->{info}{fhir}{profiles}{mcode}{detectedProfiles} } ),
        'mCODE provenance records the governing patient Bundle profile'
    );
    ok(
        ( scalar grep { $_->{assayCode}{id} eq 'LOINC:89247-1' }
              @{ $individual->{measurements} } ),
        'mCODE ECOG performance status remains a structured measure'
    );
    ok(
        ( scalar grep { $_->{treatmentCode}{id} eq 'RxNorm:3002' }
              @{ $individual->{treatments} } ),
        'mCODE cancer medication remains a structured treatment'
    );
    is(
        $individual->{info}{phenopacket}{biosamples}[0]{id},
        'human-specimen-left-breast-jenny-m',
        'mCODE human specimen maps through the generic FHIR biosample path'
    );
}

{
    my $before = JSON::XS->new->canonical->encode($fixture);
    my $convert = Convert::Pheno->new(
        {
            method => 'fhir2bff',
            data   => $fixture,
            test   => 1,
        }
    );

    my $first = $convert->fhir2bff;
    is(
        JSON::XS->new->canonical->encode($fixture),
        $before,
        'FHIR conversion does not mutate a caller-owned Bundle'
    );
    my $second = $convert->fhir2bff;
    is_deeply(
        [ map { $_->{id} } @{$second} ],
        [ map { $_->{id} } @{$first} ],
        'an in-memory FHIR converter can be reused'
    );
}

{
    my $individuals = Convert::Pheno->new(
        {
            method      => 'fhir2bff',
            data        => $fixture,
            source_info => 0,
            test        => 1,
        }
    )->fhir2bff;

    ok(
        !exists $individuals->[0]{info}{fhir},
        '--no-source-info omits raw FHIR resources'
    );
    ok(
        exists $individuals->[0]{info}{phenopacket}{biosamples},
        'semantic Phenopacket biosamples remain without raw FHIR provenance'
    );
}

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'fhir2bff',
            in_files => [$fixture_file],
            entities => [qw(individuals biosamples datasets cohorts)],
            derived_entity_overrides => {
                datasets => { name => 'Configured FHIR study name' },
            },
            test => 1,
        }
    );
    my $bundle = $convert->_run_bundle_view;

    is(
        $bundle->entities('biosamples')->[0]{measurements}[0]{assayCode}{id},
        'LOINC:718-7',
        'FHIR Specimen emits a first-class BFF biosample with measurements'
    );
    is(
        $bundle->entities('datasets')->[0]{name},
        'Configured FHIR study name',
        'explicit entity metadata overrides FHIR ResearchStudy metadata'
    );
    is(
        $bundle->entities('cohorts')->[0]{cohortSize},
        1,
        'FHIR Group supplies the derived cohort size'
    );
}

{
    my ($patient) = map { $_->{resource} }
      grep { $_->{resource}{resourceType} eq 'Patient' } @{ $fixture->{entry} };
    my ($condition) = map { $_->{resource} }
      grep { $_->{resource}{resourceType} eq 'Condition' } @{ $fixture->{entry} };
    my ($procedure) = map { $_->{resource} }
      grep { $_->{resource}{resourceType} eq 'Procedure' } @{ $fixture->{entry} };

    my $bundle_a = {
        resourceType => 'Bundle',
        type         => 'collection',
        entry        => [
            { fullUrl => "urn:uuid:$patient_id", resource => dclone($patient) },
            { resource => dclone($condition) },
        ],
    };
    my $bundle_b = {
        resourceType => 'Bundle',
        type         => 'collection',
        entry        => [
            { fullUrl => "urn:uuid:$patient_id", resource => dclone($patient) },
            { resource => dclone($procedure) },
        ],
    };

    my $source = source_adapter(
        Convert::Pheno->new(
            {
                method => 'fhir2bff',
                data   => [ $bundle_a, $bundle_b ],
            }
        ),
        'fhir'
    )->load;

    is( scalar @{ $source->data }, 1, 'multiple Bundles merge a repeated Patient identity' );
    is(
        scalar @{ $source->data->[0]{resources} },
        2,
        'patient-scoped resources from multiple Bundles share one bucket'
    );
}

{
    my $bad = dclone($fixture);
    $bad->{type} = 'not-a-bundle-type';
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new( { method => 'fhir2bff', data => $bad } ),
                'fhir'
            )->load;
        },
        qr/invalid or missing type/,
        'FHIR source rejects an invalid Bundle type'
    );
}

{
    my $bad = dclone($fixture);
    $bad->{entry} = [
        grep { $_->{resource}{resourceType} ne 'Patient' } @{ $bad->{entry} }
    ];
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new( { method => 'fhir2bff', data => $bad } ),
                'fhir'
            )->load;
        },
        qr/must contain at least one Patient/,
        'FHIR source requires a Patient resource'
    );
}

sub collection {
    return {
        resourceType => 'Bundle', type => 'collection',
        entry => [map { +{resource => $_} } @_],
    };
}

subtest 'results and vital status stay with their own patient' => sub {
    my $data = collection(
        { resourceType => 'Patient', id => 'a', deceasedBoolean => JSON::XS::false },
        { resourceType => 'Patient', id => 'b', deceasedDateTime => '2020-03-15T12:00:00Z' },
        {
            resourceType => 'Observation', status => 'final', code => {text => 'Panel'},
            subject => {reference => 'https://example.org/Patient/a/_history/2'},
            effectivePeriod => {start => '2019-10-12'}, method => {text => 'Manual'},
            component => [
                {code => {text => 'Count'}, valueInteger => 0},
                {code => {text => 'Detected'}, valueBoolean => JSON::XS::false},
                {code => {text => 'Comment'}, valueString => 'No change'},
                {code => {text => 'Not recorded'}, dataAbsentReason => {text => 'Unknown'}},
            ],
        },
        {
            resourceType => 'Observation', status => 'final', subject => {reference => 'Patient/b'},
            code => {text => 'Finding'}, issued => '2019-09-10T12:00:00Z',
            valueCodeableConcept => {coding => [{code => 'HP_0001250', display => 'Seizure'}]},
        },
        {
            resourceType => 'Observation', status => 'final', subject => {reference => 'Patient/missing'},
            code => {text => 'Unlinked'}, valueInteger => 9,
        },
    );
    my $individuals = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1})->fhir2bff;
    my %person = map { $_->{id} => $_ } @$individuals;
    is_deeply( [sort keys %person], [qw(a b)], 'an unknown reference does not create a patient' );
    is( $person{a}{info}{phenopacket}{vitalStatus}{status}, 'ALIVE', 'false is explicit' );
    is_deeply( $person{b}{info}{phenopacket}{vitalStatus},
        {status => 'DECEASED', timeOfDeath => {timestamp => '2020-03-15T12:00:00Z'}},
        'death timestamp is preserved' );
    my $measurements = $person{a}{measurements};
    is_deeply( [map { $_->{assayCode}{label} } @$measurements], [qw(Count Detected Comment)],
        'only components with values become measurements' );
    is( $measurements->[0]{measurementValue}{value}, 0, 'a zero count is a result' );
    is( $measurements->[1]{measurementValue}{label}, 'false', 'a negative result is not missing' );
    is( $measurements->[2]{measurementValue}{label}, 'No change', 'retains a text result' );
    is( $measurements->[0]{date}, '2019-10-12', 'components inherit the panel date' );
    is( $measurements->[0]{procedure}{procedureCode}{label}, 'Manual', 'components inherit the method' );
    ok( !exists $person{b}{measurements}, 'neither the panel nor the unlinked result leaks to patient b' );
    my $feature = $person{b}{phenotypicFeatures}[0];
    is( $feature->{featureType}{id}, 'HP:0001250', 'HPO in the value identifies a finding' );
    is( $feature->{onset}, '2019-09-10T12:00:00Z', 'keeps the timestamp without a birth date' );
};

subtest 'reference ranges, local medication references and event dates' => sub {
    my $subject = {reference => 'Patient/a'};
    my $data = collection(
        {resourceType => 'Patient', id => 'a'},
        {
            resourceType => 'Observation', status => 'final', subject => $subject,
            code => {text => 'Synthetic assay'}, valueQuantity => {value => 2, unit => 'mg/L'},
            referenceRange => [
                {low => {value => 1}},
                {low => {value => 0}, high => {value => 4}},
            ],
        },
        {
            resourceType => 'MedicationAdministration', status => 'completed', subject => $subject,
            contained => [{resourceType => 'Medication', id => 'local', code => {text => 'Example drug'}}],
            medicationReference => {reference => '#local'}, dosage => {route => {text => 'Oral'}},
            effectivePeriod => {start => '2020-02-01'},
        },
        {
            resourceType => 'MedicationStatement', status => 'active', subject => $subject,
            medicationReference => {reference => '#local'},
        },
        {
            resourceType => 'Procedure', status => 'completed', subject => $subject,
            code => {text => 'Examination'}, bodySite => [{text => 'Knee'}],
            performedPeriod => {start => '2020-02-02'},
        },
    );
    my $person = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1})->fhir2bff->[0];
    my $quantity = $person->{measurements}[0]{measurementValue};
    is_deeply( $quantity->{referenceRange}, {low => 0, high => 4, unit => $quantity->{unit}},
        'uses the complete range with the original unit and zero lower bound' );
    is( scalar @{$person->{treatments}}, 1, 'a contained medication cannot be resolved outside its owner' );
    my $drug = $person->{treatments}[0];
    is( $drug->{treatmentCode}{label}, 'Example drug', 'resolves a contained medication' );
    is( $drug->{routeOfAdministration}{label}, 'Oral', 'uses the administration route' );
    is( $drug->{ageOfOnset}, '2020-02-01T00:00:00Z', 'preserves period start without inventing age' );
    my $procedure = $person->{interventionsOrProcedures}[0];
    is( $procedure->{dateOfProcedure}, '2020-02-02', 'uses the procedure period start' );
    is( $procedure->{bodySite}{label}, 'Knee', 'keeps the body site' );
};

subtest 'incomplete and ambiguous FHIR identities' => sub {
    my $patient = {resourceType => 'Patient', identifier => [{value => 'local-id'}]};
    my $person = Convert::Pheno->new({
        method => 'fhir2bff', data => collection($patient), test => 1,
    })->fhir2bff->[0];
    is( $person->{id}, 'local-id', 'identifier.value can supply the missing Patient.id' );
    for my $case (
        [collection({resourceType => 'Patient'}), qr/neither id nor identifier.value/],
        [collection($patient, {resourceType => 'Observation', id => 'dup'},
            {resourceType => 'Observation', id => 'dup'}), qr/duplicate resource reference/],
        [collection($patient, {}), qr/entry 2 is missing resourceType/],
        [collection($patient, undef), qr/entry 2 is missing its resource object/],
    ) {
        throws_ok {
            source_adapter(Convert::Pheno->new({method => 'fhir2bff', data => $case->[0]}), 'fhir')->load;
        } $case->[1], 'rejects invalid Bundle before mapping';
    }
};

subtest 'invalid bundle structure is rejected before resolving patient references' => sub {
    my $b = collection({resourceType => 'Patient', id => 'a'});
    throws_ok { source_adapter({}, 'fhir')->load } qr/requires at least one JSON Bundle/;
    is(source_adapter({in_file => $fixture_file}, 'fhir')->load->data->[0]{id}, $patient_id,
        'single-file input resolves the same patient');
    for my $bad (
        [[], qr/no.*Bundle documents/], [[[]], qr/must contain a JSON object/],
        [[$b, 'not JSON'], qr/Bundle 2.*must contain a JSON object/],
        [{}, qr/FHIR Bundle resource/], [{resourceType => 'Patient'}, qr/FHIR Bundle resource/],
        [{resourceType => 'Bundle'}, qr/missing type/], [{%$b, type => []}, qr/missing type/],
        [{%$b, entry => {}}, qr/entry array/], [{%$b, entry => [undef]}, qr/entry 1 must contain an object/],
        [collection({resourceType => []}), qr/missing resourceType/],
        [collection({resourceType => ''}), qr/missing resourceType/],
        [collection({resourceType => 'Patient', identifier => [undef, {}, {value => []}, {value => ''}]}),
            qr/neither id nor identifier.value/],
    ) {
        throws_ok { source_adapter({data => $bad->[0]}, 'fhir')->load } $bad->[1];
    }
};

subtest 'study and group fallbacks do not depend on clinical records' => sub {
    my $patient = {resourceType => 'Patient', id => 'p'};
    my $study = {resourceType => 'ResearchStudy'};
    my $group = {resourceType => 'Group'};
    my $input = collection($patient, $study, $group);
    my $source = source_adapter({data => $input}, 'fhir')->load;
    my $meta = $source->artifact('derived_entity_overrides');
    is( $meta->{datasets}{name}, 'fhir-study-1', 'study without title, name or ID' );
    is( $meta->{cohorts}{name}, 'fhir-group-1', 'unnamed group' );
    is( $meta->{cohorts}{cohortSize}, 0, 'no reported members' );
    my $populated = collection($patient, {%$study, name => 'Trial'}, {%$group, member => [
        {entity => {reference => 'Patient/p'}}, {entity => {reference => 'Patient/q'}},
    ]});
    my $grouped = source_adapter({data => $populated, source_info => 0}, 'fhir')->load;
    my $overrides = $grouped->artifact('derived_entity_overrides');
    is( $overrides->{datasets}{name}, 'Trial', 'name used when title absent' );
    is( $overrides->{cohorts}{cohortSize}, 2, 'uses group membership, not the number of Patient resources' );
    ok( !exists $overrides->{datasets}{info}{fhir}, 'source metadata can be omitted' );
};

subtest 'incomplete demographic extensions, partial dates and explicit vital status' => sub {
    my $ethnicity = 'http://hl7.org/fhir/us/core/StructureDefinition/us-core-ethnicity';
    my $birth = 'http://hl7.org/fhir/StructureDefinition/patient-birthPlace';
    my $data = collection(
        {resourceType => 'Patient', identifier => [{value => '001'}], gender => 'unrecognized',
            birthDate => '1985', deceasedBoolean => JSON::XS::true, extension => [
                {url => $ethnicity, extension => [{url => 'text', valueString => 'Self-reported'}]},
                {url => $birth, valueAddress => {city => 'Barcelona', state => 'Catalonia'}},
            ]},
        {resourceType => 'Patient', id => '002', extension => [
            {url => $ethnicity, extension => [{url => 'text'}, {valueCoding => {}}]},
            {url => $birth, valueAddress => {country => 'Spain'}},
        ]},
        {resourceType => 'Patient', id => '003', extension => [
            {url => $ethnicity, extension => [{url => 'text', valueString => ''}]},
            {url => $birth, valueAddress => {country => ''}},
        ]},
    );
    my $engine = Convert::Pheno->new({method => 'fhir2bff', data => $data, collect_report => 1});
    my ($a, $b, $c) = @{ $engine->fhir2bff };
    is( $a->{id}, '001', 'preserves fallback identifier' );
    is( $a->{sex}{label}, 'Unknown', 'unrecognized gender' );
    is( $a->{info}{phenopacket}{dateOfBirth}, '1985', 'does not invent a month or day' );
    is_deeply( $a->{info}{phenopacket}{vitalStatus}, {status => 'DECEASED'}, 'no inferred death date' );
    is( $a->{ethnicity}{label}, 'Self-reported', 'text-only ethnicity' );
    is( $a->{geographicOrigin}{label}, 'Barcelona, Catalonia', 'city and state without country' );
    is( $b->{geographicOrigin}{label}, 'Spain', 'keeps a country name instead of calling it a code' );
    unlike( $b->{geographicOrigin}{id}, qr/^ISO3166/, 'does not invent an ISO code' );
    ok( !exists $b->{ethnicity} && !exists $c->{ethnicity}, 'no term for incomplete or blank ethnicity' );
    ok( !exists $c->{geographicOrigin}, 'no origin from an empty address' );
};

subtest 'mCODE resolves an assessment only for a profiled cancer condition' => sub {
    my $subject = {reference => 'Patient/p'};
    my $profile = 'http://hl7.org/fhir/us/mcode/StructureDefinition/mcode-primary-cancer-condition';
    my $stage = {assessment => [
        {reference => 'Observation/missing'}, {reference => 'Patient/p'},
        {reference => 'Observation/empty'}, {reference => 'Observation/stage'},
    ]};
    my $dx = {resourceType => 'Condition', subject => $subject, code => {text => 'Diagnosis'}, stage => [$stage]};
    my $data = collection(
        {resourceType => 'Patient', id => 'p'},
        {%$dx, meta => {profile => [$profile]}, verificationStatus => {coding => [{code => 'refuted'}]}},
        {%$dx, meta => {profile => ['http://example.org/other']}},
        {resourceType => 'Observation', id => 'empty', subject => $subject, code => {text => 'Stage'}},
        {resourceType => 'Observation', id => 'stage', subject => $subject, code => {text => 'Stage'},
            valueCodeableConcept => {coding => [{}, {code => ''}, {code => 'LOCAL:II', display => 'Stage II'}]}},
    );
    my $person = Convert::Pheno->new({method => 'fhir2bff', data => $data, collect_report => 1})->fhir2bff->[0];
    my ($cancer, $generic) = @{$person->{diseases}};
    is_deeply( $cancer->{stage}, {id => 'LOCAL:II', label => 'Stage II'}, 'first usable assessment' );
    ok( $cancer->{excluded}, 'refuted diagnosis is excluded, not positive' );
    ok( !exists $generic->{stage} && !exists $generic->{excluded}, 'no inferred stage or exclusion on generic condition' );
};

subtest 'specimens, medications and incomplete observations stay distinct' => sub {
    my $s = {reference => 'Patient/p'};
    my $obs = {resourceType => 'Observation', subject => $s, code => {text => 'Assay'}};
    my $data = collection(
        {resourceType => 'Patient', id => 'p'},
        {resourceType => 'Specimen', subject => $s},
        {resourceType => 'Specimen', subject => $s, id => 'tissue',
            collection => {method => {text => 'Biopsy'}}, note => [{text => 'First'}, {}, {text => 'Second'}]},
        {resourceType => 'Specimen', subject => $s, id => 'tube', status => 'unavailable'},
        {resourceType => 'MedicationStatement', subject => $s, medicationCodeableConcept => {text => 'Drug'},
            dosage => [{route => {text => 'Oral'}}], effectiveDateTime => '2018-05-01'},
        {resourceType => 'MedicationRequest', subject => $s, medicationCodeableConcept => {text => 'Other'}},
        {resourceType => 'Condition', subject => $s},
        {resourceType => 'Procedure', subject => $s, code => {text => 'Examination'}},
        {%$obs, valueQuantity => {value => 'not numeric'}}, {%$obs, valueString => ''},
        {%$obs, valueBoolean => undef}, {%$obs, valueDecimal => JSON::XS::false},
        {%$obs, valueQuantity => {value => 0}, referenceRange => [{low => {value => 2}, high => {}}]},
        {%$obs, valueInteger => 0}, {%$obs, valueBoolean => JSON::XS::true},
        {%$obs, valueCode => 'trace'},
    );
    my $engine = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1,
        entities => [qw(individuals biosamples)], source_info => 0, collect_report => 1});
    my $bundle = $engine->_run_bundle_view;
    my $p = $bundle->entities('individuals')->[0];
    my $samples = $bundle->entities('biosamples');
    is_deeply( [map { $_->{id} } @$samples], [qw(tissue tube)], 'specimen without ID skipped' );
    is( $samples->[0]{notes}, "First\nSecond", 'keeps nonempty notes in order' );
    is( $samples->[0]{obtentionProcedure}{procedureCode}{label}, 'Biopsy', 'specimen collection method' );
    is( $p->{info}{phenopacket}{biosamples}[0]{procedure}{code}{label}, 'Biopsy',
        'sample collection procedure retained in embedded Phenopackets data' );
    is( $samples->[0]{biosampleStatus}{id}, 'FHIR:SpecimenStatus.unknown', 'missing specimen status' );
    is( $p->{treatments}[0]{routeOfAdministration}{label}, 'Oral', 'dosage array' );
    is( $p->{treatments}[0]{ageOfOnset}, '2018-05-01T00:00:00Z', 'administration time without a birth date' );
    ok( !exists $p->{treatments}[1]{ageOfOnset}, 'no invented treatment age' );
    ok( !exists $p->{diseases}, 'condition without a code is not a diagnosis' );
    my @v = map { $_->{measurementValue} } @{$p->{measurements}};
    is_deeply( [map { $_->{value} // $_->{label} } @v], [0, 0, 'true', 'trace'],
        'drops empty and malformed results, preserves zero and true' );
    ok( !exists $v[0]{referenceRange}, 'incomplete range not promoted' );
};

subtest 'empty and malformed flags never assert a finding or vital status' => sub {
    my $person = {resourceType => 'Patient', id => 'a', deceasedBoolean => undef};
    my $observation = {resourceType => 'Observation', subject => {reference => 'Patient/a'},
        code => {coding => [{code => 'HP_0001250'}]}};
    my $run = sub {
        Convert::Pheno->new({method => 'fhir2bff', data => collection(@_), test => 1})->fhir2bff->[0];
    };
    my $empty = $run->($person, {%$observation, dataAbsentReason => {text => 'Not recorded'}});
    ok(!exists $empty->{info}{phenopacket}{vitalStatus}, 'null is not an explicit declaration of life');
    ok(!exists $empty->{phenotypicFeatures}, 'a question without an answer is not a positive observation');
    for my $value ('', ' ', 'unknown', '2023-02-29', '2024-01-02T03:04:05', {}, []) {
        throws_ok { $run->({%$person, deceasedDateTime => $value}) } qr/Patient\.deceasedDateTime/,
            'a malformed date must never establish a death';
    }
    throws_ok { $run->({%$person, deceasedBoolean => 0, deceasedDateTime => '2024-01-02'}) }
        qr/deceasedBoolean.*deceasedDateTime/, 'conflicting declarations cannot override each other';
    for my $date (qw(2024 2024-01 2024-02-29 2024-01-02T03:04:05.321+01:00)) {
        my $result = $run->({%$person, deceasedDateTime => $date});
        is_deeply($result->{info}{phenopacket}{vitalStatus},
            {status => 'DECEASED', timeOfDeath => {timestamp => $date}}, 'preserves supplied precision');
    }
    is($run->({%$person, deceasedBoolean => 0})->{info}{phenopacket}{vitalStatus}{status}, 'ALIVE',
        'Perl numeric false is an explicit declaration');
    for my $bad (
        [{%$person, deceasedBoolean => 'false'}],
        [$person, {%$observation, valueBoolean => 'false'}],
        [$person, {%$observation, code => {text => 'Test'}, valueBoolean => {}}],
    ) {
        eval { $run->(@$bad) };
        like($@, qr/Boolean.*boolean/, 'reject a malformed flag rather than apply Perl truthiness');
    }
};

subtest 'non-finite quantities cannot be serialized as JSON numbers' => sub {
    for my $bad (
        {valueQuantity => {value => 'NaN'}},
        {valueDecimal => '-Inf'},
        {valueQuantity => {value => 0}, referenceRange => [{low => {value => 0}, high => {value => 'Inf'}}]},
    ) {
        my $data = collection({resourceType => 'Patient', id => 'a'}, {
            resourceType => 'Observation', subject => {reference => 'Patient/a'}, code => {text => 'Lab'}, %$bad});
        eval { Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1})->fhir2bff };
        like($@, qr/finite number.*Observation/, 'reports the affected measurement field');
    }
};

subtest 'each panel component has its own comparison and normal range' => sub {
    my $subject = {reference => 'Patient/p'};
    my $data = collection(
        {resourceType => 'Patient', id => 'p'},
        {resourceType => 'Specimen', id => 'sample', subject => $subject},
        {resourceType => 'Observation', status => 'final', code => {text => 'Panel'}, subject => $subject,
            valueQuantity => {value => 7, unit => 'mg/L'},
            referenceRange => [{low => {value => 1}, high => {value => 8}}],
            component => [
                {code => {text => 'Part A'}, valueQuantity => {value => 0, comparator => '<=', unit => 'g/L'},
                    referenceRange => [undef, {high => {value => 4}}, {low => {value => 'unknown'}, high => {value => 3}},
                        {low => {value => 0}, high => {value => 2}}]},
                {code => {text => 'Part B'}, valueQuantity => {value => 3, comparator => '>'}},
              undef, {code => {text => 'Pending'}, valueQuantity => {}},
            ]},
        {resourceType => 'Observation', status => 'final', subject => $subject, specimen => {reference => 'Specimen/sample'},
            code => {text => 'Sample assay'}, valueQuantity => {value => 2, comparator => '<', unit => 'mg/L'}},
        {resourceType => 'Observation', subject => $subject, specimen => {reference => 'Specimen/unknown'},
            code => {text => 'Unlinked assay'}, valueInteger => 1},
    );
    my $engine = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1,
        entities => [qw(individuals biosamples)], source_info => 0, collect_report => 1});
    my $out = $engine->_run_bundle_view;
    my $person = $out->primary_entity('individuals');
    my ($panel, $a, $b) = @{$person->{measurements}};
    is($panel->{measurementValue}{referenceRange}{high}, 8, 'panel limit');
    is($a->{measurementValue}{referenceRange}{high}, 2, 'uses the component range');
    ok(!exists $b->{measurementValue}{referenceRange}, 'never borrows a range from another result');
    is_deeply([map { $_->{_operator} } ($panel, $a, $b)], [undef, '<=', '>'], 'comparators stay with the values');
    my $sample = $out->primary_entity('biosamples');
    is(scalar @{$sample->{measurements}}, 1, 'unlinked result not attributed to the only sample');
    is($sample->{measurements}[0]{_operator}, '<', 'sample comparison');
    my $embedded = $person->{info}{phenopacket}{biosamples}[0]{measurements}[0];
    is($embedded->{description}, 'Result: <2', 'comparison retained in embedded Phenopacket');
    my $single = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1, collect_report => 1});
    my $only = $single->fhir2bff->[0];
    is_deeply($only->{info}{phenopacket}{biosamples}[0]{measurements}[0], $embedded,
        'omitting the separate sample file preserves the embedded result');
    my $stage = $single->conversion_report->{stages}[0];
    my ($description) = grep { $_->{target} eq 'info.phenopacket.biosamples.measurements.description' } @{$stage->{checks}};
    is($description->{status}, 'transformed', 'report points to the comparison in the embedded description');
    my ($miss) = grep { ($_->{note} // '') =~ /No matching specimen/ } @{$stage->{records}};
    is($miss->{skipped}, 1, 'the report identifies the missing specimen');
    $data->{entry}[2]{resource}{valueQuantity}{comparator} = 'not a comparison';
    eval { Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1})->fhir2bff };
    like($@, qr/Quantity\.comparator/, 'unsupported comparator cannot silently become equality');
    my ($check) = grep { $_->{source} eq 'Observation.component.valueQuantity.comparator' }
        @{$engine->conversion_report->{stages}[0]{checks}};
    is($check->{count}, 2, 'both component comparisons accounted for');
};

subtest 'sparse resources never supply identifiers or empty clinical events' => sub {
    my $subject = {reference => 'Patient/p'};
    my $request = {resourceType => 'MedicationRequest', subject => $subject};
    my $unresolved = {resourceType => 'ResearchSubject'};
    my $data = collection(
        {resourceType => 'Patient', id => 'p', gender => 'female', birthDate => {},
            deceasedDateTime => '2025-01-01T10:00:00Z',
            extension => [undef, {}, {url => 'patient-birthPlace'},
                {url => 'patient-birthPlace', valueAddress => {country => []}},
                {url => 'us-core-ethnicity', extension => [undef, {}]}]},
        {%$unresolved, individual => $subject}, $unresolved,
        (map { +{%$unresolved, individual => {reference => $_}} } undef, [], ''),
        (map { +{resourceType => 'Condition', subject => {reference => $_}} } undef, [], ''),
        {resourceType => 'Specimen', subject => {reference => 'Patient/absent'}, id => 'absent'},
        {resourceType => 'Specimen', subject => $subject, id => ''},
        {resourceType => 'Procedure', subject => $subject, bodySite => []},
        {resourceType => 'Procedure', subject => $subject, bodySite => [{}], code => {text => 'Procedure'}},
        {%$request, medicationReference => {reference => '#item'},
            contained => [undef, {}, {id => 'other'}, {id => 'item', code => {text => 'Example'}}],
            dosage => [], dosageInstruction => [{}]},
        {%$request, medicationCodeableConcept => {text => 'Other'}, dosage => [undef], dosageInstruction => []},
        {%$request, medicationReference => {}}, {%$request, medicationReference => {reference => []}},
        {%$request, medicationReference => {reference => 'Medication/missing'}},
        {resourceType => 'Observation', subject => $subject, valueString => 'no assay'},
        {resourceType => 'Observation', subject => $subject, code => {text => 'Lab'}, valueString => {},
            valueCode => 'positive', effectivePeriod => {}, issued => '2024-06-02T10:00:00Z'},
    );
    my $engine = Convert::Pheno->new({method => 'fhir2bff', data => $data, collect_report => 1});
    my $person = $engine->fhir2bff->[0];
    is_deeply([map {$_->{treatmentCode}{label}} @{$person->{treatments}}], [qw(Example Other)],
        'only identified medications retained');
    is($person->{measurements}[0]{date}, '2024-06-02', 'uses the issued date when period start is absent');
    ok(!exists $person->{interventionsOrProcedures}[0]{bodySite}, 'no body site inferred from an empty coding');
    ok(!exists $person->{info}{phenopacket}{biosamples}, 'no samples from empty or unresolved references');
    is($person->{info}{phenopacket}{vitalStatus}{timeOfDeath}{timestamp}, '2025-01-01T10:00:00Z', 'explicit death date');
    is_deeply($person->{info}{fhir}{unmappedResourceTypes}, ['ResearchSubject'],
        'only the linked study record is retained as source information');
};

subtest 'one patient across Bundle aliases, with a partially known birthday' => sub {
    my $patient = { resourceType => 'Patient', id => 'p', birthDate => '1985-01' };
    my $event = { resourceType => 'Observation', status => 'final',
        code => {coding => [{code => 'HP_0001250'}]}, valueBoolean => JSON::XS::false };
    my $data = collection(
        $patient, {%$patient},
        {%$event, subject => {reference => 'urn:uuid:p'}, effectiveDateTime => '2024-01-03T10:00:00Z'},
        {%$event, subject => {reference => 'Patient/p/_history/2'}, effectiveDateTime => '2024'},
        {%$event, subject => {reference => 'Group/g'}},
        {resourceType => 'Group', id => 'g'},
    );
    $data->{entry}[1]{fullUrl} = 'urn:uuid:p';
    my $result = Convert::Pheno->new({ method => 'fhir2bff', data => $data, collect_report => 1 })->fhir2bff;
    is(scalar @$result, 1, 'repeated Patient does not duplicate individuals');
    my $features = $result->[0]{phenotypicFeatures};
    is(scalar @$features, 2, 'both references resolve, but a Group is not a Patient');
    ok($features->[0]{excluded}, 'false marks an absent phenotype');
    is($features->[0]{onset}, '2024-01-03T10:00:00Z', 'keeps event time rather than guessing an age');
    ok(!exists $features->[1]{onset}, 'no invented event day');
};

subtest 'only scalar resource IDs and references can link records' => sub {
    my $patient = {resourceType => 'Patient', identifier => [{value => '001'}]};
    for my $bad ('', [], {}) {
        my $data = collection({%$patient, id => $bad}, {resourceType => 'Condition',
            subject => {reference => 'urn:uuid:patient'}, code => {text => 'Example'}});
        $data->{entry}[0]{fullUrl} = 'urn:uuid:patient';
        my $person = Convert::Pheno->new({method => 'fhir2bff', data => $data, collect_report => 1})->fhir2bff->[0];
        is($person->{id}, '001', 'uses identifier.value when id is unusable');
        is(scalar @{$person->{diseases}}, 1, 'linked by fullUrl');
    }
    is(canonical_reference('  #contained '), '#contained', 'contained reference stays local');
    is_deeply(reference_aliases({resourceType => 'Patient', id => 'p'}, 'Patient/p'), ['Patient/p'],
        'identical aliases are indexed once');
    for my $bad (undef, '', [], {}) {
        is_deeply(reference_aliases($patient, $bad), [], 'invalid fullUrl and no id');
        ok(!defined resolve_reference({}, $bad), 'no match for invalid reference');
    }
    ok(!defined resolve_reference([], 'Patient/p'), 'no usable reference index');
};

subtest 'prefer usable FHIR codes over free text' => sub {
    my $selected;
    my $term = codeable_concept_to_term({text => 'Assay', coding => [
        undef, {code => []}, {code => '   ', display => 'No code'},
        {code => ' 123 ', system => 'http://loinc.org/'},
    ]}, 'Observation', \$selected);
    is_deeply($term, {id => 'LOINC:123', label => 'Assay'}, 'blank code cannot hide a valid coding');
    is($selected, ' 123 ', 'report retains the original code');
    is_deeply(coding_to_term({display => 'Sample'}), {id => 'FHIR:Coding.Sample', label => 'Sample'},
        'display alone does not invent an ontology');
    is(coding_to_term({code => '0', system => ' ', display => ' '})->{id}, 'FHIR:0', 'local zero code');
    is(codeable_concept_to_term({text => 'Uncoded test'})->{id}, 'FHIR:CodeableConcept.Uncoded_test', 'fallback namespace');
    is(source_term('', '???')->{id}, 'FHIR:Value.unknown', 'empty identifier after normalization');
    is_deeply(source_term(undef, 'local', []), {id => 'FHIR:Value.local'}, 'no array-valued label');
    for my $bad (undef, ' ', [], {}) {
        ok(!defined codeable_concept_to_term({text => $bad}), 'no synthetic term from non-text');
        ok(!defined quantity_unit_to_term({code => $bad, unit => $bad}), 'no unit from invalid code or label');
    }
};

subtest 'one sample, two procedure codes and no source fields' => sub {
    my $subject = {reference => 'Patient/p'};
    my $data = collection(
        {resourceType => 'Patient', id => 'p', extension => [{url => 'us-core-ethnicity'}]},
        {resourceType => 'Specimen', id => 's', subject => $subject,
            collection => {method => {text => 'Draw'}}, note => [undef, {}, {text => []}, {text => 'Collected'}]},
        {resourceType => 'Observation', subject => $subject, specimen => {reference => 'Specimen/s'},
            code => {text => 'Test'}, method => {text => 'Assay'}, valueQuantity => {value => 0, comparator => '<'}},
        {resourceType => 'ResearchSubject', individual => $subject},
    );
    for my $entities (['individuals'], [qw(individuals biosamples)]) {
        my $convert = Convert::Pheno->new({method => 'fhir2bff', data => $data, test => 1,
            entities => $entities, source_info => 0, collect_report => 1});
        my $bundle = $convert->_run_bundle_view;
        my $person = $bundle->primary_entity('individuals');
        my $embedded = $person->{info}{phenopacket}{biosamples}[0];
        is($embedded->{procedure}{code}{label}, 'Draw', 'sample collection procedure');
        is($embedded->{measurements}[0]{procedure}{code}{label}, 'Assay', 'assay method is distinct');
        is($embedded->{measurements}[0]{description}, 'Result: <0', 'comparison retained without source fields');
        ok(!exists $person->{info}{fhir}, 'no original Bundle attached');
        my $stage = $convert->conversion_report->{stages}[0];
        my %paths = map { $_->{source} => $_->{target} } @{$stage->{checks}};
        my $standalone = @$entities == 2;
        is($paths{'Specimen.collection.method'}, $standalone ? 'biosamples.obtentionProcedure.procedureCode'
            : 'info.phenopacket.biosamples.procedure.code', 'report points to collection procedure');
        is($paths{'Observation.method'}, $standalone ? 'biosamples.measurements.procedure.procedureCode'
            : 'info.phenopacket.biosamples.measurements.procedure.code', 'report points to assay method');
        my ($unused) = grep { $_->{source} eq 'Other patient resources' } @{$stage->{records}};
        is($unused->{note}, 'Source fields disabled', 'report does not claim retention of omitted sources');
        next unless $standalone;
        my $sample = $bundle->primary_entity('biosamples');
        is($sample->{notes}, 'Collected', 'only scalar notes included');
        ok(!exists $sample->{info}{fhir}, 'no original specimen attached');
    }
};

subtest 'the patient mapper accepts a minimal normalized record' => sub {
    my $patient = {resourceType => 'Patient'};
    my $context = {method => 'fhir2bff'};
    for my $bad (
        [[], qr/patient-scoped object/], [{}, qr/missing its Patient/],
        [{patient => {}}, qr/missing its Patient/],
        [{patient => $patient}, qr/without an identifier/],
        [{patient => $patient, id => ''}, qr/without an identifier/],
        [{patient => $patient, id => []}, qr/without an identifier/],
    ) {
        throws_ok { run_fhir_to_bundle($context, $bad->[0]) } $bad->[1];
    }
    my $out = run_fhir_to_bundle($context, {patient => $patient, id => '001'})->primary_entity('individuals');
    is($out->{id}, '001', 'identifier in normalized record is preserved as text');
    is_deeply($out->{info}{fhir}{resources}, [], 'no resources inferred');
    ok(!exists $out->{info}{convertPheno}, 'no implicit provenance');
};

done_testing();
