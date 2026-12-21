#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Config;
use File::Spec;
use File::Temp qw(tempdir);
use Test::More;
use Test::ConvertPheno qw(
  cli_script_path
  temp_output_file
  structured_files_match
  csv_files_match
  gunzip_file_content
  slurp_file
  load_data_file
  load_json_file
  write_json_file
  test_ohdsi_db_dir
  run_command_capture
);

my $cli = cli_script_path();
plan skip_all => "convert-pheno CLI not found at $cli" unless -f $cli;
plan skip_all => 'Skipping CLI regression tests on ld architectures due to known issues'
  if $Config{archname} =~ /-ld\b/;

my $tmpdir = tempdir( CLEANUP => 1 );
my $test_ohdsi_db_dir = test_ohdsi_db_dir();
my @datasetjson_files = sort glob 't/fixtures/dataset-json/1.1/in/*.json';
my @datasetxml_files = map { "t/fixtures/dataset-xml/1.0/in/$_.xml" } qw(dm mh lb ts);

my @cases = (
    {
        name     => 'bff2pxf_230',
        cmd      => [ '-ibff', 't/fixtures/bff/2.3.0/in/individuals.json', '-opxf', '__OUT__' ],
        expected => 't/fixtures/bff/2.3.0/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'bff2pxf',
        cmd      => [ '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-opxf', '__OUT__' ],
        expected => 't/fixtures/bff/2.0.0/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'pxf2bff',
        cmd      => [ '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', '__OUT__' ],
        expected => 't/fixtures/pxf/2.0.0/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'pxf2bff_generic_io',
        cmd      => [ '-i', 'pxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-o', 'bff', '__OUT__' ],
        expected => 't/fixtures/pxf/2.0.0/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'pxf2bff_biosamples',
        cmd      => [
            '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json',
            '-obff',
            '--entities', 'biosamples',
            '--out-dir',  $tmpdir,
        ],
        expected => 't/fixtures/pxf/2.0.0/out/bff/2.3.0/biosamples.json',
        suffix   => '.json',
        compare  => 'structured',
        entity_output => 'biosamples.json',
    },
    {
        name     => 'redcap2bff',
        cmd      => [
            '-iredcap',            't/fixtures/redcap/in/redcap_data.csv',
            '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
            '--mapping-file',      't/fixtures/redcap/in/redcap_mapping.yaml',
            '-obff',               '__OUT__',
        ],
        expected => 't/fixtures/redcap/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'redcap2pxf',
        cmd      => [
            '-iredcap',            't/fixtures/redcap/in/redcap_data.csv',
            '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
            '--mapping-file',      't/fixtures/redcap/in/redcap_mapping.yaml',
            '-opxf',               '__OUT__',
        ],
        expected => 't/fixtures/redcap/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'omop2bff',
        cmd      => [ '-iomop', 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql', '-obff', '__OUT__' ],
        expected => 't/fixtures/omop/5.4/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'omop2bff_csv_plain',
        cmd      => [
            '-iomop',
            't/fixtures/omop/5.4/in/PERSON.csv',
            't/fixtures/omop/5.4/in/CONCEPT.csv',
            't/fixtures/omop/5.4/in/DRUG_EXPOSURE.csv',
            '-obff', '__OUT__',
        ],
        expected => 't/fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'omop2bff_csv_plain_generic_io',
        cmd      => [
            '-i', 'omop',
            't/fixtures/omop/5.4/in/PERSON.csv',
            't/fixtures/omop/5.4/in/CONCEPT.csv',
            't/fixtures/omop/5.4/in/DRUG_EXPOSURE.csv',
            '-o', 'bff',
            '__OUT__',
        ],
        expected => 't/fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'omop2pxf',
        cmd      => [ '-iomop', 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql', '-opxf', '__OUT__' ],
        expected => 't/fixtures/omop/5.4/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'cdiscodm2bff',
        cmd      => [
            '-icdisc-odm',         't/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml',
            '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
            '--mapping-file',      't/fixtures/redcap/in/redcap_mapping.yaml',
            '-obff',               '__OUT__',
        ],
        expected => 't/fixtures/cdisc-odm/1.3/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'cdiscodm2pxf',
        cmd      => [
            '-icdisc-odm',         't/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml',
            '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
            '--mapping-file',      't/fixtures/redcap/in/redcap_mapping.yaml',
            '-opxf',               '__OUT__',
        ],
        expected => 't/fixtures/cdisc-odm/1.3/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'datasetjson2bff',
        cmd      => [ '-idataset-json', @datasetjson_files, '-obff', '__OUT__' ],
        expected => 't/fixtures/dataset-json/1.1/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'datasetjson2bff_generic_io',
        cmd      => [ '-i', 'dataset-json', @datasetjson_files, '-o', 'bff', '__OUT__' ],
        expected => 't/fixtures/dataset-json/1.1/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name => 'datasetjson2bff_terminology',
        cmd  => [
            '-idataset-json', @datasetjson_files,
            '--mapping-file', 't/fixtures/dataset-json/1.1/in/sdtm_terminology.yaml',
            '-obff', '__OUT__',
        ],
        expected => 't/fixtures/dataset-json/1.1/out/bff/2.3.0/terminology/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name => 'datasetxml2bff',
        cmd  => [
            '-idataset-xml', @datasetxml_files,
            '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml',
            '-obff', '__OUT__',
        ],
        expected => 't/fixtures/dataset-xml/1.0/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name => 'datasetxml2bff_terminology',
        cmd  => [
            '-idataset-xml', 't/fixtures/dataset-xml/1.0/in/terminology/dm.xml',
            '--define-xml', 't/fixtures/dataset-xml/1.0/in/terminology/define.xml',
            '-obff', '__OUT__',
        ],
        expected => 't/fixtures/dataset-xml/1.0/out/bff/2.3.0/terminology/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'datasetjson2pxf',
        cmd      => [ '-idataset-json', @datasetjson_files, '-opxf', '__OUT__' ],
        expected => 't/fixtures/dataset-json/1.1/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'fhir2bff',
        cmd      => [ '-ifhir', 't/fixtures/fhir/r4/in/patient-bundle.json', '-obff', '__OUT__' ],
        expected => 't/fixtures/fhir/r4/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'fhir2bff_generic_io',
        cmd      => [
            '-i', 'fhir', 't/fixtures/fhir/r4/in/patient-bundle.json',
            '-o', 'bff', '__OUT__',
        ],
        expected => 't/fixtures/fhir/r4/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'fhir2pxf',
        cmd      => [ '-ifhir', 't/fixtures/fhir/r4/in/patient-bundle.json', '-opxf', '__OUT__' ],
        expected => 't/fixtures/fhir/r4/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'i2b22bff',
        cmd      => [ '-ii2b2', 't/fixtures/i2b2/in', '-obff', '__OUT__' ],
        expected => 't/fixtures/i2b2/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'pcornet2bff',
        cmd      => [ '-ipcornet', 't/fixtures/pcornet/7.0/in', '-obff', '__OUT__' ],
        expected => 't/fixtures/pcornet/7.0/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'sentinel2bff',
        cmd      => [ '-isentinel', 't/fixtures/sentinel/in', '-obff', '__OUT__' ],
        expected => 't/fixtures/sentinel/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'bff2csv',
        cmd      => [ '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-ocsv', '__OUT__' ],
        expected => 't/fixtures/bff/2.0.0/out/csv/individuals.csv',
        suffix   => '.csv',
        compare  => 'csv',
    },
    {
        name     => 'bff2csv_gzip',
        cmd      => [ '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-ocsv', '__OUT__' ],
        expected => 't/fixtures/bff/2.0.0/out/csv/individuals.csv',
        suffix   => '.csv.gz',
        compare  => 'gunzip_to_plain',
    },
    {
        name     => 'bff2jsonf',
        cmd      => [ '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-ojsonf', '__OUT__' ],
        expected => 't/fixtures/bff/2.0.0/out/jsonf/individuals.fold.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'pxf2csv',
        cmd      => [ '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-ocsv', '__OUT__' ],
        expected => 't/fixtures/pxf/2.0.0/out/csv/pxf.csv',
        suffix   => '.csv',
        compare  => 'csv',
    },
    {
        name     => 'pxf2csv_gzip',
        cmd      => [ '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-ocsv', '__OUT__' ],
        expected => 't/fixtures/pxf/2.0.0/out/csv/pxf.csv',
        suffix   => '.csv.gz',
        compare  => 'gunzip_to_plain',
    },
    {
        name     => 'pxf2jsonf',
        cmd      => [ '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-ojsonf', '__OUT__' ],
        expected => 't/fixtures/pxf/2.0.0/out/jsonf/pxf.fold.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'csv2bff',
        cmd      => [
            '-icsv',          't/fixtures/csv/in/csv_data.csv',
            '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml',
            '--sep',          ',',
            '-obff',          '__OUT__',
        ],
        expected => 't/fixtures/csv/out/bff/2.3.0/individuals.json',
        suffix   => '.json',
        compare  => 'structured',
    },
    {
        name     => 'csv2pxf',
        cmd      => [
            '-icsv',          't/fixtures/csv/in/csv_data.csv',
            '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml',
            '--sep',          ',',
            '-opxf',          '__OUT__',
        ],
        expected => 't/fixtures/csv/out/pxf/2.0.0/pxf.json',
        suffix   => '.json',
        compare  => 'structured',
    },
);

sub compare_case_output {
    my ( $kind, $expected, $actual ) = @_;

    return structured_files_match( $expected, $actual ) if $kind eq 'structured';
    return csv_files_match( $expected, $actual )         if $kind eq 'csv';
    return gunzip_file_content($expected) eq gunzip_file_content($actual)
      if $kind eq 'gunzip';
    return slurp_file($expected) eq gunzip_file_content($actual)
      if $kind eq 'gunzip_to_plain';

    die "Unknown compare kind <$kind>";
}

sub run_cli {
    my (@cmd) = @_;
    my ( $status, $stdout, $stderr ) =
      run_command_capture( command => \@cmd );
    return ( $status, $stdout . $stderr );
}

# Exercise the old output contract once for every distinct Beacon reference.
# Older mapping files select the version without needing a command-line flag.
my %seen_bff;
my @legacy;
for my $case (@cases) {
    my $expected = $case->{expected};
    next unless $expected =~ s{/out/bff/2\.3\.0/}{/out/bff/2.0.0/};
    next if $seen_bff{$expected}++;
    my @cmd = @{ $case->{cmd} };
    my ($option) = grep { $cmd[$_] eq '--mapping-file' } 0 .. $#cmd;
    if (defined $option) {
        my $map = load_data_file($cmd[$option + 1]);
        $map->{target}{schemaVersion} = '2.0.0';
        if (my $person = ($map->{beacon} || {})->{individuals}) {
            $person->{measures} = delete $person->{measurements} if exists $person->{measurements};
        }
        my $file = temp_output_file(suffix => '.json', dir => $tmpdir);
        write_json_file($file, $map);
        $cmd[$option + 1] = $file;
    }
    else {
        push @cmd, '--output-version', '2.0.0';
    }
    push @legacy, { %$case, name => "$case->{name}_200", expected => $expected, cmd => \@cmd };
}

for my $case (@cases, @legacy) {
    my $tmp_file = temp_output_file( suffix => $case->{suffix}, dir => $tmpdir );
    my @cmd      = map { $_ eq '__OUT__' ? $tmp_file : $_ } @{ $case->{cmd} };
    unshift @cmd, $^X, $cli;
    push @cmd, '-O', '--test';

    my $actual_file = $case->{entity_output}
      ? File::Spec->catfile( $tmpdir, $case->{entity_output} )
      : $tmp_file;

    my ( $status, $output ) = run_cli(@cmd);
    diag($output) if $status != 0 && defined $output && length $output;
    is( $status, 0, "CLI $case->{name} exits successfully" );
    ok(
        compare_case_output( $case->{compare}, $case->{expected}, $actual_file ),
        "CLI $case->{name} matches reference output",
    );
}

{
    my $omop_dir = tempdir( CLEANUP => 1 );
    my @cmd = (
        $^X, $cli,
        '-ifhir', 't/fixtures/fhir/r4/in/patient-bundle.json',
        '-oomop',
        '--out-dir', $omop_dir,
        '--ohdsi-db',
        '--path-to-ohdsi-db', $test_ohdsi_db_dir,
        '-O',
        '--test',
    );
    my ( $status, $output ) = run_cli(@cmd);
    diag($output) if $status != 0 && defined $output && length $output;
    is( $status, 0, 'CLI fhir2omop exits successfully' );

    for my $table (qw(
      CONDITION_OCCURRENCE
      DRUG_EXPOSURE
      MEASUREMENT
      OBSERVATION
      PERSON
      PROCEDURE_OCCURRENCE
    )) {
        ok(
            csv_files_match(
                "t/fixtures/fhir/r4/out/omop/5.4/$table.csv",
                File::Spec->catfile( $omop_dir, "$table.csv" ),
            ),
            "CLI fhir2omop $table matches reference output",
        );
    }
}

{
    my $tmp_file  = temp_output_file( suffix => '.json', dir => $tmpdir );
    my $input_file = temp_output_file( suffix => '.json', dir => $tmpdir );

    my $payload = {
        patient      => { id => 'openehr-patient-2' },
        compositions => [
            load_json_file('t/fixtures/openehr/in/gecco_personendaten.json'),
            load_json_file('t/fixtures/openehr/in/ips_canonical.json'),
            load_json_file('t/fixtures/openehr/in/laboratory_report.json'),
            load_json_file('t/fixtures/openehr/in/compo_corona.json'),
        ],
    };
    write_json_file( $input_file, $payload );

    my @cmd = ( $^X, $cli, '-iopenehr', $input_file, '-opxf', $tmp_file, '-O', '--test' );
    my ( $exit, $output ) = run_cli(@cmd);

    is( $exit, 0, 'CLI openehr2pxf exits successfully' )
      or diag $output;
    ok(
        structured_files_match( 't/fixtures/openehr/out/pxf/2.0.0/pxf.json', $tmp_file ),
        'CLI openehr2pxf matches reference output'
    );
}

{
    my $tmp_file = temp_output_file( suffix => '.json', dir => $tmpdir );
    my @cmd = (
        $^X, $cli,
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json',
        '-opxf', $tmp_file,
        '--default-vital-status', 'UNKNOWN_STATUS',
        '-O',
        '--test',
    );

    my ( $status, $output ) = run_cli(@cmd);
    diag($output) if $status != 0 && defined $output && length $output;
    is( $status, 0, 'CLI bff2pxf accepts --default-vital-status' );

    my $pxf = load_json_file($tmp_file);
    is(
        $pxf->[0]{subject}{vitalStatus}{status},
        'UNKNOWN_STATUS',
        'CLI bff2pxf applies the configured default vitalStatus when no source value is available',
    );
}

done_testing();
