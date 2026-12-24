use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Storable qw(dclone);
use JSON::XS qw(decode_json);
use Test::ConvertPheno qw(build_convert load_json_file write_json_file load_data_file
    cli_script_path run_command_capture slurp_file test_ohdsi_db_dir);
use Convert::Pheno::Mapping::Compiler qw(compile_mapping);
use Convert::Pheno::BFF::Schema qw(beacon_output_adapter resolve_beacon_version);
use Convert::Pheno::HTTP::Service qw(catalog execute);

my $tmp = tempdir(CLEANUP => 1);
my $source = 't/fixtures/omop/5.5/in';
my $db = test_ohdsi_db_dir();

subtest 'the output adapter belongs to the request, not the process' => sub {
    my ($route) = grep { $_->{id} eq 'pxf2bff' } @{catalog()->{data}};
    is($route->{target}{defaultVersion}, '2.3.0', 'Desktop knows the fallback without requesting it');
    my $pxf = { id => 'example', subject => {id => '1', sex => 'MALE'},
        measurements => [{assay => {id => 'LOINC:39156-5', label => 'BMI'},
            value => {quantity => {value => 0, unit => {id => 'UCUM:1', label => '1'}}}}] };
    my $before = dclone($pxf);
    for my $version ('2.0.0', '2.3.0', '2.0.0', undef) {
        my $selected = $version // '2.3.0';
        my $options = $version ? {output_version => $version} : {};
        my $out = execute('pxf2bff', { input => {data => [$pxf]}, options => $options });
        is($out->{meta}{outputVersion}, $selected, 'version available without a report');
        my $person = decode_json($out->{artifacts}[0]{content})->[0];
        is($person->{info}{convertPheno}{beaconSchemaVersion}, $selected, 'version in metadata');
        if ($selected eq '2.0.0') {
            ok(!exists $person->{measurements}, 'no duplicate collection');
            is($person->{measures}[0]{measurementValue}{quantity}{value}, 0, 'old quantity');
        }
        else {
            ok(!exists $person->{measures}, 'no legacy key');
            is($person->{measurements}[0]{measurementValue}{value}, 0, 'current quantity');
        }
    }
    is_deeply($pxf, $before, 'the original record can be reused');
    for my $version (qw(2.0.0 2.3.0)) {
        my $convert = build_convert(method => 'pxf2bff', data => [$pxf], in_textfile => 0,
            collect_report => 1, output_version => $version);
        $convert->pxf2bff;
        my $stage = $convert->conversion_report->{stages}[0];
        my ($value) = grep { $_->{source} eq 'measurements.value.quantity.value' } @{$stage->{checks}};
        my $expected = $version eq '2.0.0' ? 'measures.measurementValue.quantity.value'
            : 'measurements.measurementValue.value';
        is($value->{target}, $expected, "report points to the numeric value in $version");
        my ($measurements) = grep { $_->{source} eq 'measurements' } @{$stage->{records}};
        is($measurements->{target}, (split /\./, $expected)[0], "record totals name the $version collection");
    }
};

subtest 'OMOP stream and bundle select the same schema' => sub {
    for my $version (qw(2.0.0 2.3.0)) {
        my %args = (method => 'omop2bff', in_files => [$source], output_version => $version, collect_report => 1);
        my $bundle = build_convert(%args, entities => [qw(individuals biosamples)])->_run_bundle_view;
        my $person = $bundle->entities('individuals')->[0];
        my $file = "$tmp/individuals-$version.json";
        my $stream = build_convert(%args, stream => 1, out_file => $file);
        $stream->omop2bff;
        is($stream->conversion_report->{stages}[0]{beacon}{outputVersion}, $version, 'stream report version');
        my $key = $version eq '2.0.0' ? 'measures' : 'measurements';
        my @records = map { decode_json($_) } split /\n/, slurp_file($file);
        my @streamed = map { @{ $_->{$key} || [] } } @records;
        is_deeply(\@streamed, $person->{$key}, "streamed measurements match $version");
        is($person->{$key}[0]{measurementValue}{id}, 'SNOMED:260385009', 'categorical result');
        ok(exists $person->{$key}[0]{_info}{MEASUREMENT}{OMOP_columns}, 'keeps source provenance');
    }
};

subtest 'legacy and current input produce identical OMOP tables' => sub {
    my %tables;
    for my $version (qw(2.0.0 2.3.0)) {
        my $dir = tempdir(CLEANUP => 1);
        my ($status, $stdout, $error) = run_command_capture(command => [
            $^X, cli_script_path(), '-ibff', "t/fixtures/bff/$version/in/individuals.json",
            '-oomop', '--out-dir', $dir, '--ohdsi-db', '--path-to-ohdsi-db', $db, '--test', '-v'
        ]);
        is($status, 0, "BFF $version to OMOP") or diag $error;
        return if $status;
        my $field = $version eq '2.0.0' ? 'measures' : 'measurements';
        like($stdout, qr/Input: Beacon \Q$version\E \(inferred from $field\)/, 'inference names its evidence');
        opendir my $dh, $dir or die $!;
        for my $name (grep { /\.csv$/ } readdir $dh) {
            $tables{$version}{$name} = slurp_file("$dir/$name");
        }
        closedir $dh;
        like($tables{$version}{'MEASUREMENT.csv'}, qr/26\.63838307/, 'retains numeric BMI');
    }
    is_deeply($tables{'2.3.0'}, $tables{'2.0.0'}, 'same rows and values in every table');
};

subtest 'Beacon input is identified only from evidence on individuals' => sub {
    my $person = {id => 'example', sex => {id => 'NCIT:C20197', label => 'Male'}};
    my $legacy = {%$person, measures => []};
    my $current = {%$person, measurements => []};
    my $declared = {%$person, info => {convertPheno => {beaconSchemaVersion => '2.0.0'}}};
    my $unspecified = {%$person, info => {measures => 'unrelated', biosamples => [{measurements => []}]}};
    for my $case (
        [[$person, $legacy], 'measures', '2.0.0'],
        [$current, 'measurements', '2.3.0'],
        [[$legacy, $declared], 'metadata', '2.0.0'],
        [{%$declared, measures => []}, 'metadata', '2.0.0'],
        [[$declared, $legacy], 'selected', '2.0.0'],
        [[$legacy, $current], 'mixed'],
        [$unspecified, 'undetermined'],
        [$person, 'selected', '2.0.0'],
    ) {
        my ($data, $source, $version) = @$case;
        my $before = dclone($data);
        my $engine = build_convert(method => 'bff2pxf', data => $data, in_textfile => 0, collect_report => 1,
            $source eq 'selected' ? (input_version => $version) : ());
        $engine->bff2pxf;
        is_deeply($engine->conversion_report->{stages}[0]{beacon}, {
            inputVersionSource => $source, defined $version ? (inputVersion => $version) : ()
        }, "evidence: $source");
        is_deeply($data, $before, 'no metadata or fields added to input');
    }
    for my $case (
        ['2.0.0', $current, qr/record 2.*measurements.*2\.0\.0.*measures/],
        ['2.3.0', $legacy, qr/record 2.*measures.*2\.3\.0.*measurements/],
        ['2.3.0', $declared, qr/record 2.*2\.0\.0.*2\.3\.0/],
        [undef, {%$declared, measurements => []}, qr/record 2.*measurements.*2\.0\.0/],
        [undef, {%$person, info => {convertPheno => {beaconSchemaVersion => '3.0.0'}}}, qr/record 2.*unsupported/i],
        [undef, {%$person, info => {convertPheno => {beaconSchemaVersion => ['2.0.0']}}}, qr/record 2.*unsupported/i],
        [undef, {%$person, measures => {}}, qr/measurements must be an array/],
        [undef, {%$person, measurements => undef}, qr/measurements must be an array/],
        [undef, {%$person, measurements => [undef]}, qr/Expected a Beacon measurement object/],
        [undef, 'example', qr/Beacon record 2 must be an object/],
        [undef, undef, qr/Beacon record 2 must be an object/],
        [undef, {subject => {id => 'example'}}, qr/already a pxf/i],
        ['5.5', $legacy, qr/Unsupported --input-version for <beacon>/],
    ) {
        my ($version, $bad, $error) = @$case;
        eval { build_convert(method => 'bff2pxf', data => [$person, $bad], in_textfile => 0,
            input_version => $version)->bff2pxf };
        like($@, $error);
        unlike($@, qr/example/, 'does not print participant IDs');
    }
};

subtest 'Beacon input selection in Desktop, HTTP and CLI' => sub {
    my %options = map { $_->{id} => { map { $_->{name} => $_ } @{$_->{options}} } } @{catalog()->{data}};
    is_deeply($options{bff2omop}{input_version}{values}, [qw(2.0.0 2.3.0)]);
    ok(!exists $options{bff2pxf}{input_version}{default}, 'no default Beacon input version');
    ok(!exists $options{cdiscodm2bff}{input_version}, 'no selector for self-describing ODM input');
    my $data = {id => '1', sex => {id => 'NCIT:C20197', label => 'Male'}, measures => []};
    my $result = execute('bff2pxf', {input => {data => $data}});
    is_deeply($result->{meta}{beaconInput}, {inputVersion => '2.0.0', inputVersionSource => 'measures'},
        'available without a report');
    is_deeply($result->{warnings}, [], 'recognition is not a warning');
    eval { execute('bff2pxf', {input => {data => $data}, options => {input_version => '2.3.0'}}) };
    ok($@, 'the API rejects a conflicting choice');

    my $file = "$tmp/individuals.json";
    write_json_file($file, $data);
    for my $version ([], ['-iv', '2.0.0'], ['--input-version', '2.3.0']) {
        my $out = "$tmp/input-" . ($version->[1] || 'auto') . '.json';
        my ($status, $stdout, $err) = run_command_capture(command => [
            $^X, cli_script_path(), '-ibff', $file, @$version, '-opxf', $out, '--test', '-v'
        ]);
        if ($version->[0] && $version->[0] eq '--input-version') {
            isnt($status, 0, 'version mismatch');
            like($err, qr/record 1.*measures.*2\.3\.0/);
            ok(!-e $out, 'no partial output');
        } else {
            is($status, 0, 'conversion succeeded') or diag $err;
            like($stdout, @$version ? qr/Input: Beacon 2\.0\.0 \(user-specified\)/ :
                qr/Input: Beacon 2\.0\.0 \(inferred from measures\)/);
        }
    }
    is_deeply(load_json_file("$tmp/input-auto.json"), load_json_file("$tmp/input-2.0.0.json"),
        'explicit version does not change compatible data');
};

subtest 'unambiguous input, partial ranges and literal provenance' => sub {
    my $person = { id => '1', sex => {id => 'NCIT:C20197', label => 'Male'},
        info => {measures => 'source data'}, measurements => [{
            assayCode => {id => 'LOINC:39156-5', label => 'BMI'}, date => '2024-01-02',
            measurementValue => {value => 0, unit => {id => 'UCUM:1', label => '1'},
                _referenceRange => {low => 0, unit => {id => 'UCUM:1', label => '1'}}}
        }] };
    my $before = dclone($person);
    my %args = (data => [$person], in_textfile => 0);
    my $pxf = build_convert(%args, method => 'bff2pxf')->bff2pxf;
    my $quantity = $pxf->[0]{measurements}[0]{value}{quantity};
    is($quantity->{value}, 0);
    is($quantity->{referenceRange}{low}, 0);
    ok(!exists $quantity->{referenceRange}{high}, 'no invented upper bound');
    my $omop = build_convert(%args, method => 'bff2omop', ohdsi_db => 1, path_to_ohdsi_db => $db)->bff2omop;
    is($omop->{MEASUREMENT}[0]{range_low}, 0, 'one-sided limit retained');
    is_deeply($person, $before, 'no input or metadata mutation');
    my $value = $person->{measurements}[0]{measurementValue};
    $value->{referenceRange} = {low => 1, high => 2, unit => $value->{unit}};
    eval { build_convert(%args, method => 'bff2pxf')->bff2pxf };
    like($@, qr/both referenceRange and _referenceRange/, 'conflicting ranges are not silently merged');
    delete $value->{referenceRange};

    $person->{measures} = [];
    eval { build_convert(%args, method => 'bff2pxf')->bff2pxf };
    like($@, qr/both measures and measurements/, 'ambiguous collections rejected');
};

subtest 'a mapping selects final BFF output, not intermediate records' => sub {
    my $file = 't/fixtures/csv/in/csv_mapping.yaml';
    my $legacy = load_data_file($file);
    $legacy->{target}{schemaVersion} = '2.0.0';
    write_json_file("$tmp/legacy.json", $legacy);
    my %args = (in_file => 't/fixtures/csv/in/csv_data.csv', sep => ',');
    my $mapped = build_convert(%args, mapping_file => "$tmp/legacy.json", method => 'csv2bff', collect_report => 1);
    $mapped->csv2bff;
    is($mapped->conversion_report->{stages}[0]{beacon}{outputVersion}, '2.0.0', 'mapping wins over default');
    my $pxf = build_convert(%args, mapping_file => $file, method => 'csv2pxf')->csv2pxf;
    my $pipeline = build_convert(%args, mapping_file => "$tmp/legacy.json", method => 'csv2pxf', collect_report => 1);
    my $old = $pipeline->csv2pxf;
    ok(!exists $pipeline->conversion_report->{stages}[0]{beacon}, 'no public Beacon version for intermediate data');
    ok(!exists $pipeline->conversion_report->{stages}[1]{beacon}, 'no detected Beacon version for internal input');
    is_deeply($old, $pxf, 'changing the Beacon version does not affect PXF');
    my $out = "$tmp/conflict.json";
    eval { build_convert(%args, mapping_file => $file, method => 'csv2bff', output_version => '2.0.0',
        out_file => $out)->csv2bff };
    like($@, qr/conflicts with mapping target.schemaVersion/);
    ok(!-e $out, 'conflict detected before output');
    eval { build_convert(%args, mapping_file => $file, method => 'csv2pxf', output_version => '2.3.0') };
    like($@, qr/--output-version is not supported/);
    my $map = load_data_file('t/fixtures/bff/2.0.0/in/terminology.yaml');
    $map->{terminology}{'measures.assayCode'} = {query => {from => 'value', aliases => {foo => 'BMI'}}};
    my $rules = compile_mapping($map, source_profile => 'bff')->{terminology};
    is($rules->{'measurements.assayCode'}{query}{aliases}{foo}, 'BMI', 'legacy terminology rule');
    $map->{terminology}{'measurements.assayCode'} = {};
    eval { compile_mapping($map, source_profile => 'bff') };
    like($@, qr/defines both/, 'ambiguous terminology rule rejected');
};

subtest 'adapter selection requires a supported, unambiguous schema' => sub {
    for my $bad (undef, ['2.0.0']) {
        eval { resolve_beacon_version(undef, {target => {schemaVersion => $bad}}) };
        like($@, qr/(Missing|Unsupported) Beacon target/, 'missing or nonscalar version rejected');
    }
    eval { beacon_output_adapter('3.0.0') };
    like($@, qr/No Beacon output adapter/, 'no silent fallback to the current schema');
    my $target = {target => {schemaVersion => '2.3.0'}};
    is(resolve_beacon_version('2.3.0', $target), '2.3.0', 'explicit version agrees with mapping');
};

subtest '2.3.0 only emits complete ranges and does not infer a unit code' => sub {
    my $adapt = beacon_output_adapter('2.3.0');
    my $source = {measurements => [
        {measurementValue => {quantity => {value => 0, unit => {label => 'mg / mL'},
            referenceRange => {low => 0, high => 5}}}},
        {measurementValue => {quantity => {value => 2, unit => {},
            referenceRange => {low => 0, high => 5, unit => {label => ''}}}}},
        {measurementValue => {quantity => {unit => undef}}},
        {measurementValue => -1}, {assayCode => {id => 'LOCAL:test'}},
    ]};
    my $before = dclone($source);
    my $result = $adapt->('individuals', $source)->{measurements};
    my $first = $result->[0]{measurementValue};
    is($first->{unit}{id}, 'LOCAL:unit.mg%20%2F%20mL', 'escapes a literal label as a local identifier');
    is_deeply($first->{_referenceRange}, {low => 0, high => 5}, 'bounds without a unit are retained privately');
    ok(!exists $first->{referenceRange}, 'no standard interval without a unit');
    my $next = $result->[1]{measurementValue};
    is_deeply($next->{unit}, {}, 'no local identifier for a missing label');
    is_deeply($next->{referenceRange}{unit}, {label => ''}, 'no local identifier for a blank label');
    is_deeply($result->[2]{measurementValue}, {unit => undef}, 'no unit invented for unknown input');
    is($result->[3]{measurementValue}, -1, 'keeps the explicit scalar default');
    ok(!exists $result->[4]{measurementValue}, 'does not add a missing result');
    is_deeply($source, $before, 'version adapter does not alter source quantities');
};

done_testing();
