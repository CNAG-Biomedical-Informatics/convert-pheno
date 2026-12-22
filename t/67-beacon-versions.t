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
        my ($status, undef, $error) = run_command_capture(command => [
            $^X, cli_script_path(), '-ibff', "t/fixtures/bff/$version/in/individuals.json",
            '-oomop', '--out-dir', $dir, '--ohdsi-db', '--path-to-ohdsi-db', $db, '--test'
        ]);
        is($status, 0, "BFF $version to OMOP") or diag $error;
        return if $status;
        opendir my $dh, $dir or die $!;
        for my $name (grep { /\.csv$/ } readdir $dh) {
            $tables{$version}{$name} = slurp_file("$dir/$name");
        }
        closedir $dh;
        like($tables{$version}{'MEASUREMENT.csv'}, qr/26\.63838307/, 'retains numeric BMI');
    }
    is_deeply($tables{'2.3.0'}, $tables{'2.0.0'}, 'same rows and values in every table');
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

done_testing();
