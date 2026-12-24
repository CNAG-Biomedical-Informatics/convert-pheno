#!/usr/bin/env perl
use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use JSON::XS qw(decode_json encode_json);
use Test::ConvertPheno qw(
  build_convert cli_script_path load_csv_table load_json_file slurp_file
  test_ohdsi_db_dir write_csv_rows write_json_file
);

my $db = test_ohdsi_db_dir();

sub compositions {
    return {
        patient => { id => 'synthetic-01' },
        compositions => [ map { load_json_file("t/fixtures/openehr/in/$_.json") }
            qw(gecco_personendaten ips_canonical laboratory_report compo_corona) ],
    };
}

sub convert {
    my ( $method, $data, %options ) = @_;
    return build_convert(
        method => $method, data => $data, in_textfile => 0,
        collect_report => 1, ohdsi_db => ($method =~ /2omop$/ ? 1 : 0),
        path_to_ohdsi_db => $db, %options,
    );
}

sub counts {
    my ( $stage, $source, $target ) = @_;
    my ($row) = grep { $_->{source} eq $source && $_->{target} eq $target }
        @{ $stage->{records} };
    return unless $row;
    return [ @$row{qw(input written excluded skipped)} ];
}

sub occurrences {
    my ( $stage, $source, $status ) = @_;
    my $total = 0;
    for ( @{ $stage->{checks} } ) {
        $total += $_->{count} if $_->{source} eq $source && $_->{status} eq $status;
    }
    return $total;
}

subtest 'one composition set, two separate stages' => sub {
    my $engine = convert( 'openehr2omop', compositions() );
    my $tables = $engine->openehr2omop;
    my $report = $engine->conversion_report;
    is( $report->{schemaVersion}, 1, 'versioned report' );
    is( $report->{conversion}, 'openehr2omop', 'requested route' );
    is_deeply( [ map { $_->{stage} } @{ $report->{stages} } ],
        [qw(openehr2bff bff2omop)], 'both stages in order' );
    my ( $first, $last ) = @{ $report->{stages} };
    is_deeply( counts( $first, 'COMPOSITION', 'individuals' ), [4,1,0,0],
        'aggregation does not count as lost compositions' );
    is_deeply( counts( $first, 'openEHR-EHR-OBSERVATION.body_temperature.v2', 'measurements' ),
        [2,1,0,1], 'missing quantity is distinguished from an excluded finding' );
    is_deeply( $first->{counts}{terminology}, { source_code => 1, derived_id => 17, label_only => 2 },
        'distinguishes supplied codes, locally generated identifiers and text units before OHDSI matching' );
    ok( !exists $first->{resolution}, 'no spurious lookup rate on a stage with no lookups' );
    is( occurrences( $first, 'Medication action time', 'source_only' ), 2,
        'action times are not dose intervals' );
    is( occurrences( $first, 'Symptom presence', 'transformed' ), 7, 'presence and absence encoded' );
    is_deeply( counts( $last, 'phenotypicFeatures', 'OBSERVATION' ), [7,3,4,0],
        'only positive or unspecified findings become observations' );
    is( scalar @{ $tables->{OBSERVATION} }, 3, 'actual observation rows' );
    is_deeply( [ map { $_->{measurement_date} } @{ $tables->{MEASUREMENT} } ],
        [qw(2014-02-05 2020-05-11)], 'observation timestamps supply dates' );
    is_deeply( [ map { $_->{value_as_number} } @{ $tables->{MEASUREMENT} } ],
        [203,39], 'measurement values survive both stages' );
    is( $tables->{MEASUREMENT}[0]{range_high}, 200, 'one-sided reference range' );
    is( occurrences( $last, 'measurements.timeObserved.timestamp', 'transformed' ), 2,
        'timestamp conversion is not a date fallback' );
    is( $last->{counts}{relationship}{linked}, 11, 'each clinical row linked to PERSON' );
    is( occurrences( $last, 'interventionsOrProcedures.bodySite', 'unmapped' ), 1,
        'unmapped field reported separately' );
    unlike( encode_json($report), qr/synthetic-01|Cholesterol|2014-02-05|mg\/dL/,
        'aggregate report contains no patient IDs, clinical values or labels' );

    $engine->data( { compositions => [] } );
    eval { $engine->openehr2omop };
    ok( $@ && !defined $engine->conversion_report, 'a failed repeat leaves no stale report' );
};

subtest 'tabular mapping rules and OHDSI matching are separate steps' => sub {
    my $engine = build_convert(
        method => 'csv2omop', in_file => 't/fixtures/csv/in/csv_data.csv',
        mapping_file => 't/fixtures/csv/in/csv_mapping.yaml', sep => ',',
        collect_report => 1, ohdsi_db => 1, path_to_ohdsi_db => $db,
    );
    my $tables = $engine->csv2omop;
    my ( $input, $output ) = @{ $engine->conversion_report->{stages} };
    is( $input->{stage}, 'csv2bff', 'mapping file stage first' );
    is_deeply( counts( $input, 'Source rows', 'individuals' ), [20,20,0,0], 'one individual per row' );
    is_deeply( counts( $input, 'AlcoholUse', 'exposures' ), [20,8,12,0], 'condition filters inputs' );
    is( occurrences( $input, 'Sex (ncit.label)', 'resolved' ), 20, 'each label lookup counted once' );
    is( occurrences( $input, 'Disease_1 (ncit.label)', 'resolved' ), 20, 'includes repeated lookups' );
    is( $output->{stage}, 'bff2omop', 'OHDSI stage last' );
    is_deeply( counts( $output, 'individuals', 'PERSON' ), [20,20,0,0], 'all source rows reach PERSON' );
    is( scalar @{ $tables->{PERSON} }, 20, 'actual number of output rows' );
    is( occurrences( $output, 'measurements.date', 'preserved' ), 80,
        'dates defaulted during CSV mapping are copied in the OMOP step' );
    is( $input->{counts}{field}{defaulted}, 80, 'defaulted dates still visible at the first step' );
};

subtest 'reviewed assignments are not counted as database matches' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    write_csv_rows( "$dir/data.csv", [qw(Patient Sex Diagnosis)], [
        {Patient => 'synthetic-10', Sex => 'Female', Diagnosis => 'Reviewed'},
        {Patient => 'synthetic-11', Sex => 'Female', Diagnosis => 'NCIT:C28397'},
        {Patient => 'synthetic-12', Sex => 'Female', Diagnosis => 'NCIT:UNKNOWN'},
        {Patient => 'synthetic-13', Sex => '', Diagnosis => 'Reviewed'},
    ] );
    write_json_file( "$dir/mapping.json", {
        mappingVersion => 2, source => { profile => 'csv' },
        target => { model => 'beacon', schemaVersion => '2.0.0' },
        project => { id => 'study', version => '1' }, defaults => { ontology => 'ncit' },
        records => {}, beacon => { individuals => {
            id => { sourceFields => ['Patient'], primaryKey => 'Patient' },
            sex => { sourceField => 'Sex', query => { from => 'value' } },
            diseases => { rules => [{sourceField => 'Diagnosis', diseaseCode => {
                terms => { Reviewed => {id => 'NCIT:C28397', label => 'Reviewed label'} },
                query => { from => 'value', column => 'id' },
            }}] },
        } },
    } );
    my %args = ( method => 'csv2bff', in_file => "$dir/data.csv", mapping_file => "$dir/mapping.json", sep => ';' );
    my $engine = build_convert( %args, collect_report => 1, term_audit_file => "$dir/terms.tsv" );
    my $people = $engine->csv2bff;
    my $stage = $engine->conversion_report->{stages}[0];
    is_deeply( counts( $stage, 'Source rows', 'individuals' ), [4,3,0,1], 'required source value missing' );
    is( occurrences( $stage, 'Sex', 'missing' ), 1, 'names the missing column' );
    is( occurrences( $stage, 'Diagnosis', 'assigned' ), 1, 'one reviewed assignment' );
    is( occurrences( $stage, 'Diagnosis (ncit.id)', 'resolved' ), 1, 'one exact ID match' );
    is( occurrences( $stage, 'Diagnosis (ncit.id)', 'unresolved' ), 1, 'one failed ID lookup' );
    is_deeply( $stage->{resolution}, { attempted => 5, resolved => 4 },
        'counts all three gender lookups and two ID lookups, but not the direct assignment' );
    unlike( encode_json($stage), qr/synthetic-|Female|Reviewed|C28397|NCIT:UNKNOWN/,
        'only the column names, never cell contents' );
    is_deeply( $people, build_convert(%args)->csv2bff, 'same data with both reports disabled' );
    my $report_only = build_convert( %args, collect_report => 1 );
    $report_only->csv2bff;
    is_deeply( $report_only->conversion_report, $engine->conversion_report,
        'does not depend on creating a detailed terminology audit' );
};

subtest 'terminology decisions and field checks use occurrences, not distinct terms' => sub {
    my $person = {
        id => 'synthetic-02', sex => { label => 'Female' },
        diseases => [ map { +{ diseaseCode => { id => 'SNOMED:195967001', label => 'Asthma' } } } 1..3 ],
        phenotypicFeatures => [
            { featureType => {label => 'Oral'} },
            { featureType => {label => 'No matching synthetic concept'} },
        ],
        interventionsOrProcedures => [{
            procedureCode => { label => 'Ligation of visceral branch of abdominal aorta NEC' },
        }],
        measures => [
            { date => '1900-01-01', observationMoment => '2000-01-01', measurementValue => 0 },
            { observationMoment => '2018-01-02T03:04:05', measurementValue => -1 },
            { observationMoment => { age => { iso8601duration => 'P1Y' } } },
        ],
    };
    $person->{diseases}[1]{excluded} = JSON::XS::true;
    $person->{diseases}[2]{excluded} = JSON::XS::false;
    my $engine = convert( 'bff2omop', [$person] );
    my $tables = $engine->bff2omop;
    my $stage = $engine->conversion_report->{stages}[0];
    is( occurrences( $stage, 'diseases.diseaseCode', 'resolved' ), 2,
        'both retained occurrences of a cached term counted' );
    is_deeply( counts($stage, 'diseases', 'CONDITION_OCCURRENCE'), [3,2,1,0],
        'an explicit exclusion is distinct from a missing flag or a skipped row' );
    my $rows = $tables->{CONDITION_OCCURRENCE};
    is( scalar @$rows, 2, 'missing and false flags both produce conditions' );
    is( $rows->[1]{condition_occurrence_id}, $rows->[0]{condition_occurrence_id} + 1,
        'the excluded disease did not consume an ID' );
    is( occurrences($stage, 'diseases.ageOfOnset', 'defaulted'), 2,
        'only emitted rows receive a default date' );
    is( occurrences($stage, 'diseases.excluded', 'unmapped'), 0,
        'an applied exclusion is not an unmapped field' );
    is( occurrences( $stage, 'phenotypicFeatures.featureType', 'ambiguous' ), 1, 'ambiguous exact match' );
    is( occurrences( $stage, 'phenotypicFeatures.featureType', 'unresolved' ), 1, 'unresolved label' );
    is( occurrences( $stage, 'interventionsOrProcedures.procedureCode', 'ineligible' ), 1,
        'inactive concept is not a successful match' );
    is( $tables->{PROCEDURE_OCCURRENCE}[0]{procedure_concept_id}, 0, 'report never assigns an inactive concept' );
    is( occurrences( $stage, 'measurements.measurementValue', 'preserved' ), 2, 'zero and literal -1 retained' );
    is( occurrences( $stage, 'measurements.measurementValue', 'defaulted' ), 1, 'missing number defaulted' );
    is( occurrences( $stage, 'measurements.date', 'preserved' ), 1, 'literal 1900 date retained' );
    is_deeply( [map { $_->{measurement_date} } @{ $tables->{MEASUREMENT} }],
        [qw(1900-01-01 2018-01-02 1900-01-01)], 'explicit date takes precedence; unusable age uses default' );
    $engine->bff2omop;
    is_deeply( $engine->conversion_report->{stages}[0], $stage, 'counts reset on repeat' );
};

subtest 'missing dates and one-sided treatment intervals are visible in the report' => sub {
    my $code = {id => 'LOCAL:event', label => 'Example'};
    my $person = {
        id => '1', geographicOrigin => {id => 'LOCAL:place'},
        exposures => [
            {exposureCode => $code, value => 0},
            {exposureCode => $code, date => '2020-03-04'},
        ],
        treatments => [
            {treatmentCode => $code, doseIntervals => []},
            {treatmentCode => $code, doseIntervals => [{interval => {start => '2020-01-02T03:04:05Z'}}]},
            {treatmentCode => $code, doseIntervals => [{interval => {end => '2021-02-03T00:00:00Z'},
                quantity => {value => 0, unit => {label => 'mg'}}}]},
            {treatmentCode => $code, doseIntervals => [{interval => {start => '', end => '2022-03-04'}}]},
            {treatmentCode => $code, doseIntervals => [{interval => {start => '2023-04-05', end => '\N'}}]},
        ],
    };
    for my $version (qw(5.4 5.5)) {
        my $engine = convert('bff2omop', [$person], output_version => $version);
        my $tables = $engine->bff2omop;
        my $stage = $engine->conversion_report->{stages}[0];
        is($tables->{PERSON}[0]{ethnicity_source_value}, 'LOCAL:place', 'source ID when the label is absent');
        is_deeply([map {$_->{observation_date}} @{$tables->{OBSERVATION}}],
            [qw(1900-01-01 2020-03-04)], "$version: required dates for both observations");
        is(occurrences($stage, 'exposures.date', 'defaulted'), 1, 'one default, not two');
        is(occurrences($stage, 'exposures.date', 'preserved'), 1, 'provided date retained');
        my $rows = $tables->{DRUG_EXPOSURE};
        for my $bound (qw(start end)) {
            is_deeply([map {$_->{"drug_exposure_".$bound."_date"}} @$rows],
                [qw(1900-01-01 2020-01-02 2021-02-03 2022-03-04 2023-04-05)],
                "$version: $bound uses the only known boundary");
        }
        is(occurrences($stage, 'treatments.doseIntervals.interval.start', 'defaulted'), 2, 'missing or blank start');
        is(occurrences($stage, 'treatments.doseIntervals.interval.end', 'defaulted'), 3, 'missing or null ends');
        is_deeply([map {$_->{quantity}} @$rows], [-1, -1, 0, -1, -1], 'no dose, missing dose, and actual zero');
    }
};

subtest 'negative assertions remain in the input, not in OMOP' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $term = { id => 'SNOMED:195967001', label => 'Asthma' };
    my $person = {
        id => 'negative-only', sex => { label => 'Female' },
        diseases => [
            { diseaseCode => $term, excluded => JSON::XS::true },
            { diseaseCode => $term, negated => JSON::XS::true },
        ],
    };
    my $engine = convert( 'bff2omop', [$person], term_audit_file => "$dir/terms.tsv" );
    my $tables = $engine->bff2omop;
    is( scalar @{ $tables->{PERSON} }, 1, 'keeps the person' );
    ok( !@{ $tables->{CONDITION_OCCURRENCE} || [] } && !@{ $tables->{OBSERVATION} || [] },
        'neither a diagnosis nor a substitute observation is written' );
    my $stage = $engine->conversion_report->{stages}[0];
    is_deeply( counts($stage, 'diseases', 'CONDITION_OCCURRENCE'), [2,0,2,0], 'both flags counted' );
    is( occurrences($stage, 'diseases.diseaseCode', 'resolved'), 0, 'no condition lookup' );
    unlike( slurp_file("$dir/terms.tsv"), qr/diseases\.diseaseCode|195967001|Asthma/,
        'excluded conditions never reach the terminology audit' );
    ok( $person->{diseases}[0]{excluded} && $person->{diseases}[1]{negated}, 'input unchanged' );
};

subtest 'derived dates distinguish a real birth year from the default' => sub {
    my $people = [map { +{
        id => "synthetic-$_", sex => { label => 'Female' },
        diseases => [{ diseaseCode => { label => 'Asthma' },
            ageOfOnset => { age => { iso8601duration => 'P20Y' } } }],
    } } 1..2];
    $people->[0]{info}{dateOfBirth} = '1900-02-01T00:00:00Z';
    my $engine = convert( 'bff2omop', $people );
    my $tables = $engine->bff2omop;
    my $stage = $engine->conversion_report->{stages}[0];
    is_deeply( [map { $_->{condition_start_date} } @{ $tables->{CONDITION_OCCURRENCE} }],
        [qw(1920-01-01 1920-01-01)], 'identical derived dates' );
    is( occurrences( $stage, 'diseases.ageOfOnset', 'transformed' ), 1, 'known birth year' );
    is( occurrences( $stage, 'diseases.ageOfOnset', 'defaulted' ), 1, 'missing birth year' );
};

subtest 'OMOP visit context belongs to the event participant' => sub {
    for my $case ( [974, 'linked'], [999, 'mismatch'], [undef, 'missing'] ) {
        my ($person, $status) = @$case;
        my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
        $data->{VISIT_OCCURRENCE} = [{
            person_id => $person, visit_occurrence_id => 64994, visit_concept_id => 0,
            visit_type_concept_id => 44818517, visit_start_date => '1998-10-03', visit_end_date => '1998-10-03',
        }];
        my $engine = convert('omop2bff', $data);
        my $measure = $engine->omop2bff->[0]{measurements}[0];
        is( $measure->{measurementValue}{value}, 4, "$status: keeps the measurement" );
        is( exists $measure->{_visit} ? 1 : 0, $status eq 'linked' ? 1 : 0, "$status: checks ownership" );
        is( encode_json([$measure->{_visit}{_info}{VISIT_OCCURRENCE}{OMOP_columns}{person_id}]),
            '[974]', 'visit provenance retains a numeric person ID' ) if $status eq 'linked';
        is( occurrences($engine->conversion_report->{stages}[0], 'MEASUREMENT.visit_occurrence_id', $status),
            1, "$status: reports the visit relationship" );
    }
};

subtest 'a comparison qualifies the result, not the normal range' => sub {
    my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
    my @ids = (4171756, 4171754, 4172703, 4171755, 4172704);
    my $original = $data->{MEASUREMENT}[0];
    $data->{MEASUREMENT} = [map {
        +{%$original, measurement_id => $_, operator_concept_id => $_}
    } @ids, 4172756];  # This is not a measurement operator.
    my $rows = $data->{MEASUREMENT};
    @{$rows->[0]}{qw(range_low range_high)} = (0, '6.50');
    $rows->[1]{range_high} = 8;
    for my $version ('2.0.0', '2.3.0') {
        my $engine = convert('omop2bff', $data, output_version => $version, source_info => 0);
        my $people = $engine->omop2bff;
        my $items = $people->[0]{measurements} || $people->[0]{measures};
        is_deeply([map { $_->{_operator} } @$items], ['<', '<=', '=', '>=', '>', undef],
            "$version: only OMOP measurement operators are recognized");
        my @values = map { $_->{measurementValue}{quantity} // $_->{measurementValue} } @$items;
        is($values[0]{value}, 4, 'keeps the threshold as a number');
        is_deeply([@{$values[0]{referenceRange} || {}}{qw(low high)}], [0, 6.5],
            'keeps the actual laboratory range');
        ok(!defined $values[4]{referenceRange}, 'greater than is not an upper normal limit');
        my $stage = $engine->conversion_report->{stages}[0];
        is(occurrences($stage, 'MEASUREMENT.operator_concept_id', 'unmapped'), 1, 'unknown ID reported');
        is(occurrences($stage, 'MEASUREMENT.operator_concept_id', 'transformed'), 5, 'known operators preserved');
        is(occurrences($stage, 'MEASUREMENT.range_high', 'preserved'), 2, 'both upper bounds retained');
        my $back = convert('bff2omop', $people);
        my $out = $back->bff2omop->{MEASUREMENT};
        is(encode_json([map { $_->{operator_concept_id} } @$out[0..4]]), '[4171756,4171754,4172703,4171755,4172704]',
            'operator concept IDs survive a round trip as integers');
        is(occurrences($back->conversion_report->{stages}[0], 'measurements._operator', 'transformed'),
            5, 'report checks the reverse mapping');
        is_deeply([@{$out->[0]}{qw(range_low range_high)}, $out->[1]{range_high}], [0, 6.5, 8],
            'both complete and one-sided bounds survive round trip without source columns');
    }
    my $pxf = convert('omop2pxf', $data)->omop2pxf;
    my $first = $pxf->[0]{measurements}[0];
    like($first->{description}, qr/<\s*4/, 'the threshold is visible in the Phenopacket');
    ok(!exists $first->{_operator}, 'no private Beacon field in Phenopackets');

    my $copy = convert('omop2bff', $data)->omop2bff->[0]{measurements}[0]{_info}{MEASUREMENT}{OMOP_columns};
    is(encode_json([@$copy{qw(operator_concept_id range_low range_high)}]), '[4171756,0,"6.50"]',
        'looking up an operator does not change original scalar types');

    $rows->[0]{value_as_number} = '\N';
    my $incomplete = convert('omop2bff', $data);
    my $missing = $incomplete->omop2bff->[0]{measurements}[0];
    ok(!exists $missing->{_operator}, 'no comparison attached to a placeholder');
    is(occurrences($incomplete->conversion_report->{stages}[0], 'MEASUREMENT.range_low', 'source_only'),
        1, 'raw limit still available without a numeric result');
    my $compact = convert('omop2bff', $data, source_info => 0);
    $compact->omop2bff;
    is(occurrences($compact->conversion_report->{stages}[0], 'MEASUREMENT.range_low', 'unmapped'),
        1, 'unmapped when the raw copy is disabled');
};

subtest 'OMOP input: missing external visit, skipped measurement and derived output' => sub {
    my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
    $data->{MEASUREMENT}[0]{range_low} = 0;
    $data->{MEASUREMENT}[0]{range_high} = '0';
    $data->{DRUG_EXPOSURE} = [{
        person_id => 974, drug_exposure_start_date => '2000-02-01',
        route_concept_id => '00123', quantity => 0.25, days_supply => 0,
    }];
    push @{ $data->{MEASUREMENT} }, { %{ $data->{MEASUREMENT}[0] }, measurement_concept_id => 0 };
    my $plain = convert( 'omop2bff', decode_json(encode_json($data)), collect_report => 0 )->omop2bff;
    my $engine = convert( 'omop2bff', $data );
    my $reported = $engine->omop2bff;
    # is_deeply alone cannot distinguish the JSON number 0 from the string "0".
    my $json = JSON::XS->new->canonical;
    is( $json->encode($reported), $json->encode($plain), 'reporting preserves OMOP provenance types' );
    my $range = $reported->[0]{measurements}[0]{_info}{MEASUREMENT}{OMOP_columns};
    my $drug = $reported->[0]{treatments}[0]{_info}{DRUG_EXPOSURE}{OMOP_columns};
    is( encode_json([ @$range{qw(range_low range_high)}, @$drug{qw(route_concept_id quantity days_supply)} ]),
        '[0,"0","00123",0.25,0]', 'numeric zero, text zero, leading zeroes and decimals stay distinct' );
    my $stage = $engine->conversion_report->{stages}[0];
    is_deeply( counts( $stage, 'MEASUREMENT', 'measurements' ), [2,1,0,1],
        'missing assay skipped, not classified as an excluded finding' );
    is( occurrences( $stage, 'MEASUREMENT.visit_occurrence_id', 'missing' ), 1,
        'no VISIT_OCCURRENCE table for the referenced encounter' );
    is( occurrences( $stage, 'MEASUREMENT.unit_concept_id', 'defaulted' ), 1, 'placeholder for missing unit' );
    is( occurrences( $stage, 'MEASUREMENT.range_low', 'preserved' ), 1,
        'zero lower bound retained in the quantity' );
    my $compact = convert( 'omop2bff', $data, source_info => 0 );
    $compact->omop2bff;
    is( occurrences( $compact->conversion_report->{stages}[0], 'MEASUREMENT.range_low', 'preserved' ), 1,
        'same lower bound retained when source copies are disabled' );
    my $metadata = convert( 'omop2bff', $data, entities => [qw(datasets cohorts)] );
    $metadata->_run_bundle_view;
    my $derived = $metadata->conversion_report->{stages}[0];
    is_deeply( [ sort map { $_->{target} } @{ $derived->{records} } ], [qw(cohorts datasets)],
        'only requested entities, not intermediate individuals' );
    is_deeply( $derived->{checks}, [], 'no checks on unrequested individuals' );
};

subtest 'Phenopackets checks distinguish explicit values from defaults' => sub {
    my $term = { id => 'HP:0001250', label => 'Seizure' };
    my $data = [{
        id => 'synthetic-person',
        phenotypicFeatures => [
            { featureType => $term, excluded => JSON::XS::false },
            { featureType => $term, excluded => JSON::XS::true, _visit => { occurrence_id => 7 } },
            { featureType => $term },
        ],
        measures => [
            { assayCode => { id => 'LOINC:123', label => 'Example' }, date => '1985-01-02',
              measurementValue => { quantity => { value => 0, unit => {id => 'UCUM:mg', label => 'mg'} } } },
            { assayCode => { id => 'LOINC:456', label => 'Example two' }, measurementValue => $term },
            { assayCode => $term, measurementValue => { typedQuantities => [
                { quantityType => $term, quantity => { value => 1 } },
            ] } },
        ],
        treatments => [{ treatmentCode => $term }],
        interventionsOrProcedures => [{ procedureCode => $term }],
        exposures => [{ exposureCode => $term }],
    }, {
        id => 'synthetic-2', info => { phenopacket => { vitalStatus => { status => 'ALIVE' } } },
    }];
    my $engine = convert( 'bff2pxf', $data, test => 1 );
    my $packets = $engine->bff2pxf;
    my $stage = $engine->conversion_report->{stages}[0];
    my $plain = convert( 'bff2pxf', $data, test => 1, collect_report => 0 );
    my $json = JSON::XS->new->canonical;
    is( $json->encode($packets), $json->encode($plain->bff2pxf), 'reporting preserves Phenopackets types' );
    is( encode_json([ map { $_->{excluded} } @{ $packets->[0]{phenotypicFeatures} } ]),
        '[false,true,false]', 'explicit and defaulted exclusions remain JSON booleans' );
    is_deeply( counts( $stage, 'individuals', 'Phenopackets' ), [2,2,0,0], 'one packet per individual' );
    is_deeply( counts( $stage, 'exposures', 'No target' ), [1,0,1,0], 'no Phenopackets v2 exposure' );
    is( occurrences( $stage, 'phenotypicFeatures.excluded', 'preserved' ), 2, 'explicit true and false' );
    is( occurrences( $stage, 'phenotypicFeatures.excluded', 'defaulted' ), 1, 'absent flag' );
    is( occurrences( $stage, 'phenotypicFeatures._visit', 'unmapped' ), 1, 'private visit link' );
    is( occurrences( $stage, 'info.vitalStatus.status', 'defaulted' ), 1, 'only one status was supplied' );
    is( occurrences( $stage, 'info.phenopacket.vitalStatus.status', 'preserved' ), 1, 'original PXF status' );
    is( occurrences( $stage, 'measurements.measurementValue.quantity.value', 'preserved' ), 1, 'zero preserved' );
    is( occurrences( $stage, 'measurements.measurementValue.id', 'preserved' ), 1, 'categorical result' );
    is( occurrences( $stage, 'measurements.date', 'transformed' ), 1, 'date converted to timestamp' );
    is( occurrences( $stage, 'measurements.measurementValue.typedQuantities.quantityType.id', 'preserved' ),
        1, 'quantity type preserved under a new name' );
    is( occurrences( $stage, 'treatments.treatmentCode.id', 'preserved' ), 1, 'treatment after procedure' );
    unlike( encode_json($stage), qr/synthetic-person|HP:0001250|Seizure/, 'no patient or term values' );

    my $source = convert( 'openehr2pxf', compositions(), test => 1 );
    my $packet = $source->openehr2pxf;
    my $steps = $source->conversion_report->{stages};
    is( occurrences( $steps->[0], 'OBSERVATION.time', 'preserved' ), 2, 'two observation times in BFF' );
    is( occurrences( $steps->[1], 'measurements.timeObserved.timestamp', 'preserved' ), 1, 'timestamp with offset' );
    is( occurrences( $steps->[1], 'measurements.timeObserved.timestamp', 'transformed' ), 1, 'local datetime to date' );
    is_deeply( [map { $_->{timeObserved}{timestamp} } @{ $packet->{measurements} }],
        ['2014-02-05T00:00:00Z', '2020-05-11T22:53:12.039139+02:00'],
        'PXF uses the date-only convention for local time and preserves a zoned timestamp' );
};

subtest 'report includes rows discarded while grouping OMOP tables' => sub {
    my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
    push @{ $data->{PERSON} }, { %{ $data->{PERSON}[0] } }, { gender_concept_id => 8532 };
    push @{ $data->{MEASUREMENT} }, { measurement_concept_id => 3006322 };
    my $engine = convert( 'omop2bff', $data );
    my $people = $engine->omop2bff;
    my $stage = $engine->conversion_report->{stages}[0];
    is_deeply( counts( $stage, 'PERSON', 'individuals' ), [3,1,0,2], 'one duplicate and one missing person ID' );
    is_deeply( counts( $stage, 'MEASUREMENT', 'measurements' ), [2,1,0,1], 'measurement without a person ID' );
    is( occurrences( $stage, 'PERSON.person_id', 'duplicate' ), 1, 'overwritten person row' );
    is( occurrences( $stage, 'MEASUREMENT.person_id', 'missing' ), 1, 'ungroupable measurement' );
    my $plain = convert( 'omop2bff', $data, collect_report => 0 );
    is_deeply( $people, $plain->omop2bff, 'enabling the report does not change the result' );
    ok( !defined $plain->conversion_report, 'module opt-in only' );
    $engine->omop2bff;
    is_deeply( $engine->conversion_report->{stages}[0], $stage, 'grouping counts reset on repeat' );
};

subtest 'processing limits are reported only when they omit data' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $input = "$dir/test.sql";
    open my $sql, '>:raw', $input or die $!;
    print {$sql} join "\n",
        'COPY test.condition_occurrence (person_id, condition_start_date) FROM stdin;',
        "1\t2020-05-01", "1\t2021-05-01", '\.',
        'COPY test.person (person_id, gender_concept_id, birth_datetime) FROM stdin;',
        "1\t8532\t1980-01-01 00:00:00", '\.',
        'COPY test.concept (concept_id, concept_name, concept_code, vocabulary_id) FROM stdin;',
        "8532\tFemale\tF\tGender", '\.', '';
    close $sql or die $!;
    for my $mode (qw(--no-stream --stream)) {
        for my $limit (0, 1) {
            my $out = tempdir( DIR => $dir, CLEANUP => 1 );
            my $target = !$limit && $mode eq '--no-stream' ? '-opxf' : '-obff';
            is( system( $^X, '-Ilib', cli_script_path(), '-iomop', $input,
                $target, 'result.json', '--out-dir', $out, $mode,
                '--omop-tables', 'CONDITION_OCCURRENCE', '--max-lines-sql', $limit,
                '--conversion-report', 'summary.json' ), 0, "$mode limit $limit" ) or next;
            my $stages = load_json_file("$out/summary.json")->{stages};
            my $stage = $stages->[0];
            is_deeply( $stage->{truncated}, $limit ? { CONDITION_OCCURRENCE => 1 } : undef,
                'no warning on exact-size PERSON and CONCEPT tables' );
            my $expected = $limit || 2;
            is_deeply( counts( $stage, 'CONDITION_OCCURRENCE', 'diseases' ),
                [$expected,$expected,0,0], 'zero reads all rows, a positive cap reads the first row' );
            if ( $target eq '-opxf' ) {
                is( $stages->[1]{stage}, 'bff2pxf', 'fused output reports both steps' );
                is_deeply( counts( $stages->[1], 'diseases', 'diseases' ), [2,2,0,0],
                    'both events were written in Phenopackets' );
            }
        }
    }
};

subtest 'a repeated OMOP stream keeps both specimens and counts their person once' => sub {
    my $dir = tempdir(CLEANUP => 1);
    my @files = map { "t/fixtures/omop/5.4/in/$_.csv" } qw(CONCEPT PERSON SPECIMEN);
    my $engine = build_convert(
        method => 'omop2bff', in_files => \@files, stream => 1, collect_report => 1,
        entities => [qw(individuals biosamples)], out_dir => $dir,
        output_name_overrides => {biosamples => "$dir/samples.json"},
    );
    for my $run (1, 2) {
        $engine->omop2bff;
        my @people = map { decode_json($_) } split /\n/, slurp_file("$dir/individuals.json");
        my @samples = map { decode_json($_) } split /\n/, slurp_file("$dir/samples.json");
        is(scalar @people, 1, "run $run writes one person");
        is_deeply([map { $_->{individualId} } @samples], [($people[0]{id}) x 2],
            "run $run links both samples to that person");
        isnt($samples[0]{id}, $samples[1]{id}, "run $run keeps the two specimen identities distinct");
        my $stage = $engine->conversion_report->{stages}[0];
        is_deeply(counts($stage, 'Person fragments', 'individuals'), [2,1,1,0],
            "run $run counts the second person fragment as excluded, not lost");
        is_deeply(counts($stage, 'SPECIMEN', 'biosamples'), [2,2,0,0],
            "run $run counts both written samples, not previous runs");
    }
};

subtest 'counts agree with the files written by both OMOP readers' => sub {
    # 101 people have drug exposures; the two specimens belong to one other person.
    my @files = map { "t/fixtures/omop/5.4/in/$_.csv" } qw(CONCEPT DRUG_EXPOSURE PERSON SPECIMEN);
    for my $mode (qw(--no-stream --stream)) {
        my $streaming = $mode eq '--stream';
        my $dir = tempdir( CLEANUP => 1 );
        is( system( $^X, '-Ilib', cli_script_path(), '-iomop', @files,
            '-obff', '--entities', 'individuals', 'biosamples', '--out-dir', $dir,
            $mode, '--conversion-report', 'summary.json' ), 0, "$mode example" ) or next;
        my $stage = load_json_file("$dir/summary.json")->{stages}[0];
        my $read = sub {
            my $text = slurp_file("$dir/$_[0].json");
            return $streaming ? [map {decode_json($_)} split /\n/, $text] : decode_json($text);
        };
        my $people = $read->('individuals');
        my $samples = $read->('biosamples');
        is( scalar @$people, 102, "$mode writes all people in the 500-exposure fixture" );
        is( scalar @$samples, 2, "$mode writes both biosamples" );
        my $drugs = 0;
        $drugs += scalar @{ $_->{treatments} || [] } for @$people;
        is( $drugs, $streaming ? 101 : 500, "$mode treatment count" );
        is_deeply( counts( $stage, 'DRUG_EXPOSURE', 'treatments' ),
            [500, $drugs, $streaming ? 399 : 0, 0],
            "$mode no exposures skipped for missing people" );
        is( occurrences( $stage, 'DRUG_EXPOSURE.person_id', 'linked' ), $drugs,
            "$mode all written treatments belong to a person" );
        is_deeply( counts( $stage, 'SPECIMEN', 'biosamples' ),
            [2, scalar(@$samples), 0, 0], "$mode retains both specimens" );
        is( occurrences( $stage, 'SPECIMEN.unit_concept_id', 'resolved' ), 1, "$mode coded unit" );
        is( occurrences( $stage, 'SPECIMEN.unit_source_value', 'label_only' ), 1, "$mode unit text only" );
        is( occurrences( $stage, 'SPECIMEN.anatomic_site_concept_id', 'resolved' ), 1, "$mode coded body site" );
        is( counts( $stage, $streaming ? 'Person fragments' : 'PERSON', 'individuals' )->[1],
            scalar @$people, "$mode reports emitted individual objects only" );
        is( occurrences( $stage, 'DRUG_EXPOSURE.drug_concept_id', 'resolved' ), $drugs,
            "$mode only counts concept assignments in the written data" );
    }
};

subtest 'opt-in CLI output is independent of the term audit' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $input = "$dir/compositions.json";
    write_json_file( $input, compositions() );
    my @command = ( $^X, '-Ilib', cli_script_path(), '-iopenehr', $input, '-oomop',
        '--ohdsi-db', '--path-to-ohdsi-db', $db, '--out-dir', $dir );
    is( system(@command), 0, 'ordinary conversion' ) or return;
    ok( !-e "$dir/summary.json", 'no report by default' );
    my %original = map { ( "$dir/$_.csv" => slurp_file("$dir/$_.csv") ) }
        qw(PERSON CONDITION_OCCURRENCE OBSERVATION MEASUREMENT PROCEDURE_OCCURRENCE DRUG_EXPOSURE);
    is( system(@command, '-O', '--conversion-report', 'summary.json', '--term-audit', 'audit.tsv'),
        0, 'one command writes both reports' ) or return;
    is_deeply( {map { $_ => slurp_file($_) } keys %original}, \%original,
        'reporting leaves all generated CSVs byte-for-byte unchanged' );
    my $report = load_json_file("$dir/summary.json");
    ok( -s "$dir/audit.tsv", 'separate term-level audit' );
    my $rows = load_csv_table("$dir/MEASUREMENT.csv");
    is_deeply( counts( $report->{stages}[1], 'measurements', 'MEASUREMENT' ),
        [2,scalar(@$rows),0,0], 'report agrees with written CSV' );
};

subtest 'OMOP observations: origin, exposures and clinical findings stay separate' => sub {
    my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
    push @{ $data->{CONCEPT} }, map {
        { concept_id => $_->[0], concept_code => $_->[0], concept_name => $_->[1], vocabulary_id => 'TEST' }
    } ( [91, 'Country of birth [Location]'], [92, 'Italy'], [93, 'Finding'], [35609831, 'Exposure'] );
    my %common = ( person_id => 974, observation_date => '2020-04-04' );
    $data->{OBSERVATION} = [
        { %common, observation_source_value => 'Country of birth', observation_concept_id => 0,
            value_as_concept_id => '\N', value_as_string => '', value_source_value => '\N' },
        { %common, observation_source_value => '\N', observation_concept_id => 91, value_as_concept_id => 0,
            value_as_string => undef, value_source_value => 'Spain' },
        { %common, observation_source_value => 'Country of birth (reported)', observation_concept_id => '\N',
            value_as_concept_id => 92 },
        { %common, observation_concept_id => 93, observation_source_value => '', value_as_concept_id => 0 },
        { %common, observation_concept_id => 35609831, unit_concept_id => 0, value_as_number => '0.00' },
    ];
    $data->{PROCEDURE_OCCURRENCE} = [ { person_id => 974, procedure_date => '2020-04-05', procedure_concept_id => 93 } ];
    $data->{CONDITION_OCCURRENCE} = [ { person_id => 974, condition_start_date => '2020-04-04',
        condition_concept_id => 93, condition_status_concept_id => 93 } ];
    my $measurement = $data->{MEASUREMENT}[0];
    @$measurement{qw(unit_concept_id value_as_concept_id value_as_number)} = ('\N', '\N', '4.00');
    my $engine = convert('omop2bff', $data, source_info => 0);
    my $person = $engine->omop2bff->[0];
    my $stage = $engine->conversion_report->{stages}[0];
    is( $person->{geographicOrigin}{label}, 'Spain', 'first usable country, from text after nulls' );
    is_deeply( counts($stage, 'OBSERVATION', 'geographicOrigin'), [3,1,0,2], 'only one origin per person' );
    is_deeply( counts($stage, 'OBSERVATION', 'phenotypicFeatures'), [1,1,0,0], 'one other finding' );
    is_deeply( counts($stage, 'OBSERVATION', 'exposures'), [1,1,0,0], 'one exposure' );
    is( $person->{exposures}[0]{value}, 0, 'zero exposure is not replaced with the default' );
    is( occurrences($stage, 'MEASUREMENT.value_as_number', 'preserved'), 1, 'numeric format only' );
    is( occurrences($stage, 'OBSERVATION.value_as_number', 'preserved'), 1, 'zero exposure retained in report' );
    is( $person->{diseases}[0]{stage}{id}, 'TEST:93', 'condition status preserved' );
    for my $field (qw(phenotypicFeatures exposures diseases interventionsOrProcedures)) {
        ok( !exists $person->{$field}[0]{_info}, "source_info disabled for $field" );
        ok( !exists $person->{$field}[0]{_visit}, "no invented visit in $field" );
    }
    $data->{OBSERVATION} = [ { %common, observation_concept_id => 91, value_as_string => 'Italy' } ];
    is( convert('omop2bff', $data)->omop2bff->[0]{geographicOrigin}{label}, 'Italy', 'plain value_as_string' );
    $data->{OBSERVATION} = [ { %common, observation_concept_id => 91 } ];
    my $empty = convert('omop2bff', $data);
    $empty->omop2bff;
    is_deeply( counts($empty->conversion_report->{stages}[0], 'OBSERVATION', 'geographicOrigin'), [1,0,0,1],
        'no country counted when only PERSON supplied a fallback' );
};

done_testing;
