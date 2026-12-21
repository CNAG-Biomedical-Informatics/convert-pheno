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

done_testing();
