use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Storable qw(dclone);
use JSON::XS ();
use Test::ConvertPheno qw(build_convert cli_script_path csv_headers_from_file load_csv_table
    load_json_file write_json_file test_ohdsi_db_dir run_command_capture);
use Convert::Pheno::HTTP::Service qw(catalog execute execute_files);
use Convert::Pheno::OMOP::Definitions qw(omop_headers_for);
use Convert::Pheno::Source::OMOP;

my $tmp = tempdir(CLEANUP => 1);
my $db = test_ohdsi_db_dir();
my $input = 't/fixtures/omop/5.5/in';
my $sql = 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql';
my $reader = build_convert(method => 'omop2bff', in_files => [$input]);
my $tables = Convert::Pheno::Source::OMOP->new($reader)->load->data;

sub layout {
    my ($data, %arg) = @_;
    my $c = build_convert(method => 'omop2bff', data => $data, %arg);
    return Convert::Pheno::Source::OMOP->new($c)->load->artifact('versions');
}

subtest 'Eunomia matches the folder and 5.4 layout' => sub {
    my $c = build_convert(method => 'omop2bff', in_files => [$sql], max_lines_sql => 1);
    my $src = Convert::Pheno::Source::OMOP->new($c)->load;
    is_deeply($src->artifact('versions'), { inputVersion => '5.4', declaredInputVersion => '5.4' });
    is($src->data->{CDM_SOURCE}[0]{cdm_version_concept_id}, 756265, '5.4 version concept');
    for my $table (sort keys %{$src->data}) {
        next unless @{$src->data->{$table}};
        is_deeply([sort keys %{$src->data->{$table}[0]}], [sort @{omop_headers_for('5.4')->{$table}}],
            "$table columns");
    }
};

subtest 'source version is independent of the selected reader' => sub {
    is_deeply(layout({cdm_source => [
        {cdm_version => '\N', cdm_version_concept_id => 0},
        {cdm_version => '\N', cdm_version_concept_id => 1147638},
        {cdm_version => 'v5.3.1', cdm_version_concept_id => 1147638},
    ]}), {inputVersion => '5.4', declaredInputVersion => '5.3.1'},
        'unknown version rows do not override the supplied version concept');
    is_deeply(layout({CDM_SOURCE => [{cdm_release_identifier => 'study-2026'}]}), {inputVersion => '5.5'},
        'the column implies 5.5 but the dataset release is not a declared CDM version');
    eval { layout({CDM_SOURCE => [{cdm_version => '5.4'}, {cdm_version => '5.5'}]}) };
    like($@, qr/Conflicting OMOP versions/, 'does not silently select one of two declared versions');
    my $rows = {specimen => [{specimen_id => 1}, {specimen_id => 2, visit_detail_id => undef}]};
    is_deeply(layout($rows), {inputVersion => '5.5'}, 'even a null 5.5 column in a later row identifies the layout');
    eval { layout($rows, input_version => '5.4') };
    like($@, qr/SPECIMEN\.visit_detail_id requires CDM 5\.5/, 'explicit reader checks the whole package');
    is_deeply(layout({}), {inputVersion => '5.4'}, 'no declaration invented');
    is_deeply(layout({CDM_SOURCE => [{cdm_version => 'v5.3.1'}]}),
        {inputVersion => '5.4', declaredInputVersion => '5.3.1'}, 'older exports keep their version');
    is_deeply(layout({CDM_SOURCE => [{cdm_version_concept_id => 902984}]}),
        {inputVersion => '5.5', declaredInputVersion => '5.5'}, 'version concept without version string');
    is_deeply(layout({MEASUREMENT => [{}, {value_as_source_concept_id => undef}]}),
        {inputVersion => '5.5'}, 'a later row may contain the first new field');
    is_deeply(layout({}, input_version => '5.5'), {inputVersion => '5.5'}, 'explicit input layout');
    eval { layout($tables, input_version => '5.4') };
    like($@, qr/conflicts with CDM_SOURCE/);
    eval { layout({CDM_SOURCE => [{cdm_version => '5.4', cdm_version_concept_id => 902984}]}) };
    like($@, qr/Conflicting OMOP/);
    eval { layout({CDM_SOURCE => [{cdm_version => 'v6.0'}]}) };
    like($@, qr/Unsupported CDM_SOURCE/);
    eval { layout({SPECIMEN => [{visit_detail_id => 42}]}, input_version => '5.4') };
    like($@, qr/SPECIMEN.visit_detail_id requires CDM 5.5/);
};

subtest 'validate table structure before grouping participants' => sub {
    for my $bad (
        [[], qr/object keyed by table name/],
        [{unknown => []}, qr/unknown.*not a valid table/],
        [{person => [], PERSON => []}, qr/table <PERSON> more than once/],
        [{PERSON => {}}, qr/<PERSON> must contain an array/],
        [{PERSON => [{person_id => 1}, undef]}, qr/<PERSON> must contain only row objects/],
    ) {
        eval { layout($bad->[0]) };
        like($@, $bad->[1], 'reports a malformed table package before mapping');
    }
};

subtest 'SQL layout detection without CDM_SOURCE precedes file output' => sub {
    my $dir = tempdir(CLEANUP => 1);
    my $dump = "$dir/sample.sql";
    open my $fh, '>:raw', $dump or die $!;
    print {$fh} join "\n",
        'COPY demo.measurement (measurement_id, person_id, value_as_source_concept_id) FROM stdin;',
        "1\t1\t\\N", '\.', '';
    close $fh or die $!;
    for my $stream (0, 1) {
        my $c = build_convert(method => 'omop2bff', in_files => [$dump], stream => $stream);
        my $src = Convert::Pheno::Source::OMOP->new($c)->load;
        is_deeply($src->artifact('versions'), {inputVersion => '5.5'}, "SQL stream=$stream");
    }
    my $bad = build_convert(method => 'omop2bff', in_files => [$dump], input_version => '5.4',
        sql2csv => 1, out_dir => $dir);
    eval { Convert::Pheno::Source::OMOP->new($bad)->load };
    like($@, qr/MEASUREMENT\.value_as_source_concept_id requires CDM 5\.5/);
    ok(!-e "$dir/MEASUREMENT.csv", 'conflicting versions do not write tables');
};

my $people;
subtest '5.5 input and visit context' => sub {
    my $before = dclone($tables);
    my $c = build_convert(method => 'omop2bff', data => $tables, collect_report => 1,
        entities => [qw(individuals biosamples)]);
    my $bundle = $c->_run_bundle_view;
    $people = $bundle->entities('individuals');
    my $sample = $bundle->entities('biosamples')->[0];
    is($sample->{_visit}{occurrence_id}, 41, 'specimen visit');
    is($sample->{_visit}{detail_id}, 52, 'visit detail identifier');
    is($people->[0]{measurements}[0]{measurementValue}{id}, 'SNOMED:260385009', 'standard result');
    is($people->[0]{measurements}[0]{_info}{MEASUREMENT}{OMOP_columns}{value_as_source_concept_id},
        45878583, 'source result is separate');
    is($people->[0]{phenotypicFeatures}[0]{_info}{OBSERVATION}{OMOP_columns}{value_as_date},
        '2021-01-01', 'date value survives in provenance');
    is_deeply($c->conversion_report->{stages}[0]{omop},
        { inputVersion => '5.5', declaredInputVersion => '5.5' }, 'metadata captured in report');
    is_deeply($tables, $before, 'caller retains all tables including metadata');
    my $other = dclone($tables);
    $other->{VISIT_OCCURRENCE}[0]{person_id} = 2;
    my $result = build_convert(method => 'omop2bff', data => $other, entities => ['biosamples'],
        source_info => 0)->_run_bundle_view->entities('biosamples')->[0];
    ok(!exists $result->{_visit}, 'never attach another person\'s visit');
    ok(!exists $result->{info}, 'source copy is optional');
};

subtest 'specimen-only reporting treats zero as a quantity, not a missing value' => sub {
    my $data = dclone($tables);
    my $row = $data->{SPECIMEN}[0];
    $row->{quantity} = '0';
    $row->{unit_concept_id} = '\N';
    $row->{unit_source_value} = '\N';
    $row->{anatomic_site_concept_id} = '\N';
    push @{$data->{SPECIMEN}}, {%$row, specimen_id => 12, quantity => '\N', visit_occurrence_id => '0'},
        {%$row, specimen_id => 13, person_id => undef};
    my $c = build_convert(method => 'omop2bff', data => $data, collect_report => 1,
        entities => ['biosamples'], omop_tables => [qw(PERSON CONCEPT VISIT_OCCURRENCE)]);
    my $samples = $c->_run_bundle_view->entities('biosamples');
    is(scalar @$samples, 2, 'only specimens attached to a person are emitted');
    my %by_id = map { $_->{id} => $_ } @$samples;
    is(JSON::XS::encode_json([$by_id{11}{measurements}[0]{measurementValue}{value}]),
        '[0]', 'numeric zero retained');
    ok(!exists $by_id{12}{measurements}, 'a null quantity is not a zero measurement');
    my $stage = $c->conversion_report->{stages}[0];
    my %status = map { $_->{source} => $_->{status} } grep { $_->{status} ne 'linked' } @{$stage->{checks}};
    is($status{'SPECIMEN.person_id'}, 'missing', 'the orphan specimen is visible in the report');
    is($status{'SPECIMEN.quantity'}, 'preserved', 'numeric zero is counted as a preserved quantity');
    my ($check) = grep { $_->{source} eq 'SPECIMEN.quantity' } @{$stage->{checks}};
    is($check->{target}, 'biosamples.measurements.measurementValue.value', 'report points to the written biosample quantity');
    is($status{'SPECIMEN.unit_concept_id'}, 'defaulted', 'no code or label means a default unit, not an unsuccessful search');
};

sub to_omop {
    my ($data, %args) = @_;
    return build_convert(method => 'bff2omop', data => $data, in_textfile => 0,
        ohdsi_db => 1, path_to_ohdsi_db => $db, %args)->bff2omop;
}

subtest '5.5 values and isolated 5.4 defaults' => sub {
    my $out = to_omop($people, output_version => '5.5');
    my $obs = $out->{OBSERVATION}[0];
    is($obs->{value_as_date}, '2021-01-01', 'recorded value');
    is($obs->{observation_date}, '2026-11-12', 'date of observation');
    ok(!defined $obs->{value_as_number}, 'not also a placeholder number');
    is($out->{MEASUREMENT}[0]{value_as_source_concept_id}, 45878583);
    is($out->{MEASUREMENT}[0]{value_as_concept_id}, 9189);
    my $plain = dclone($people);
    delete $plain->[0]{measurements}[0]{_info};
    my $event = $plain->[0]{phenotypicFeatures}[0];
    delete $event->{_info};
    $event->{unit} = {id => 'UCUM:kg', label => 'kilogram'};
    $out = to_omop($plain, output_version => '5.5');
    is($out->{MEASUREMENT}[0]{value_as_source_concept_id}, 9189, 'source ID from resolved BFF value');
    is($out->{OBSERVATION}[0]{unit_source_concept_id}, 9529, 'source ID from BFF unit');
    ok(!defined $out->{OBSERVATION}[0]{value_as_date}, 'onset is not a date value');
    my $old = to_omop($people);
    ok(!exists $old->{OBSERVATION}[0]{value_as_date}, 'unchanged default');
    ok(!exists $old->{MEASUREMENT}[0]{value_as_source_concept_id}, 'no 5.5 columns leak into 5.4');
};

subtest '5.5 observation source columns do not replace the event date or a real zero' => sub {
    my $source = {observation_date => '2020-12-05', value_as_date => '2019-01-02',
                  unit_source_concept_id => 9529, value_as_source_concept_id => 45878583};
    my $info = {OBSERVATION => {OMOP_columns => $source}};
    my $term = {id => 'LOCAL:observation', label => 'Observation'};
    my $person = {id => '1', info => {dateOfBirth => '2000-01-01T00:00:00Z'},
        exposures => [map {+{exposureCode => $term, date => '2024-01-01', value => $_, _info => $info}} (-1, 0)],
        phenotypicFeatures => [
            {featureType => $term, _info => $info, onset => {iso8601duration => 'P20Y'}, value => 0},
            {featureType => $term, _info => $info, onset => '2021-03-01'},
            {featureType => $term, _info => {OTHER => {}}, onset => 'not a date'},
            {featureType => $term, _info => {OBSERVATION => {}}, onset => {weeks => 36}},
        ]};
    my $rows = to_omop([$person], output_version => '5.5', collect_report => 1)->{OBSERVATION};
    is_deeply([map {$_->{observation_date}} @$rows],
        [qw(2024-01-01 2024-01-01 2020-12-05 2021-03-01 1900-01-01 1900-01-01)],
        'only an unchanged onset age restores the original observation date');
    is_deeply([map {$_->{value_as_number}} @$rows[0..3]], [undef, 0, 0, undef],
        'no extra numeric placeholder beside a date value');
    is_deeply([@{$rows->[2]}{qw(value_as_date unit_source_concept_id value_as_source_concept_id)}],
        [qw(2019-01-02 9529 45878583)], 'source date and concept IDs retained');
    ok(!defined $rows->[4]{value_as_date} && !defined $rows->[5]{value_as_date}, 'no provenance invented');
};

subtest 'CLI pipelines and file headers' => sub {
    my ($status, undef, $error) = run_command_capture(command => [
        $^X, cli_script_path(), '-icsv', 't/fixtures/csv/in/csv_data.csv', '--sep', ',',
        '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml', '-oomop', '--out-dir', $tmp,
        '--output-version', '5.5', '--ohdsi-db', '--path-to-ohdsi-db', $db,
        '--conversion-report', "$tmp/report.json", '--test', '-O'
    ]);
    is($status, 0, '5.5 applies only to final stage') or diag $error;
    return if $status;
    is(load_json_file("$tmp/report.json")->{stages}[-1]{omop}{outputVersion}, '5.5');
    for my $table (qw(OBSERVATION MEASUREMENT)) {
        is_deeply(csv_headers_from_file("$tmp/$table.csv"), csv_headers_from_file("$input/$table.csv"),
            "$table matches the 5.5 fixture");
    }
    for my $stream (0, 1) {
        my $c = build_convert(method => 'omop2bff', stream => $stream, in_files => [$input],
            out_file => "$tmp/result-$stream.json", collect_report => 1);
        $c->omop2bff;
        is($c->conversion_report->{stages}[0]{omop}{inputVersion}, '5.5', "CSV stream=$stream");
    }
};

subtest 'HTTP and Desktop use the selected layout and the final mapping' => sub {
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = $db;
    my %routes = map { $_->{id} => { map { $_->{name} => $_ } @{$_->{options}} } } @{ catalog()->{data} };
    is_deeply($routes{omop2bff}{input_version}{values}, [qw(5.4 5.5)]);
    is_deeply($routes{omop2bff}{output_version}{values}, [qw(2.0.0 2.3.0)]);
    ok(!exists $routes{bff2omop}{output_version}{default}, 'Desktop does not override the mapping');
    my $response = execute('bff2omop', {input => {data => $people}, options => {output_version => '5.5'}});
    is(JSON::XS::encode_json([$response->{meta}{outputVersion}]), '["5.5"]',
        'OMOP output version is a string even without a report');
    my ($csv) = grep { $_->{id} eq 'observation' } @{$response->{artifacts}};
    like($csv->{content}, qr/value_as_concept_id;value_as_date;/, 'HTTP serializes the 5.5 header');
    eval { execute('bff2omop', {input => {data => $people}, options => {output_version => '2.0.0'}}) };
    ok($@, 'API rejects versions for a different format');
    my $mapping = {mappingVersion => 2, source => {profile => 'bff'}, project => {id => 'example', version => '1'},
        target => {model => 'omop', schemaVersion => '5.5'},
        terminology => {'diseases.diseaseCode' => {query => {from => 'id', column => 'id',
            aliases => {'LOCAL:viral' => 'SNOMED:195662009'}}}}};
    write_json_file("$tmp/map.json", $mapping);
    write_json_file("$tmp/individuals.json", $people);
    my $dir = tempdir(CLEANUP => 1);
    my $job = execute_files('bff2omop', {options => {}}, {
        source => [{path => "$tmp/individuals.json", filename => 'individuals.json'}],
        mapping => [{path => "$tmp/map.json", filename => 'map.json'}],
    }, {workspace => $dir, native => 1, directory => $dir});
    is($job->{meta}{outputVersion}, '5.5', 'Desktop receives the layout selected by the mapping');
    is(load_csv_table("$dir/OBSERVATION.csv")->[0]{value_as_date}, '2021-01-01', 'mapping chooses 5.5');
    eval { to_omop($people, mapping_file => "$tmp/map.json", output_version => '5.4') };
    like($@, qr/conflicts with mapping/);
};

done_testing();
