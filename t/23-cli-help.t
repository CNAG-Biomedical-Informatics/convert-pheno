#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Spec;
use File::Temp qw(tempdir);
use Test::More;
use Test::ConvertPheno qw(cli_script_path run_command_capture test_ohdsi_db_dir test_tmpdir);
use Convert::Pheno::CLI::Args qw(build_cli_request);

my $tmpdir = test_tmpdir();

sub parse_cli_request {
    my (@argv) = @_;
    return build_cli_request(
        argv        => \@argv,
        usage_error => sub { die @_ },
        schema_file => 'share/schema/mapping-v2.json',
        out_dir     => $tmpdir,
        color       => 1,
    );
}

sub parse_cli_error {
    my (@argv) = @_;
    my $error;
    eval { parse_cli_request(@argv); 1 } or $error = $@;
    return $error;
}

my $request = build_cli_request(
    argv => [
        '-icsv',          't/fixtures/csv/in/csv_data.csv',
        '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml',
        '-obff',          'individuals.json',
        '-u',             'alice',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is(
    $request->{data}{username},
    'alice',
    'CLI parser accepts -u as an alias for --username'
);

$request = build_cli_request(
    argv => [
        '-ibff',                  't/fixtures/bff/2.0.0/in/individuals.json',
        '-opxf',                  'phenopackets.json',
        '--default-vital-status', 'UNKNOWN_STATUS',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is(
    $request->{data}{default_vital_status},
    'UNKNOWN_STATUS',
    'CLI parser accepts --default-vital-status for PXF output'
);

$request = build_cli_request(
    argv => [
        '-iomop', 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql',
        '-obff',  'individuals.json',
        '--no-source-info',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is(
    $request->{data}{source_info},
    0,
    'CLI parser accepts --no-source-info'
);

$request = build_cli_request(
    argv => [
        '-iomop', 't/fixtures/omop/5.4/in/mimic_specimen',
        '-obff',  'individuals.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);
is_deeply(
    $request->{data}{in_files},
    ['t/fixtures/omop/5.4/in/mimic_specimen'],
    'CLI parser accepts an OMOP table directory',
);

$request = build_cli_request(
    argv => [
        '-ipxf',     't/fixtures/pxf/2.0.0/in/pxf.json',
        '-obff',
        '--entities', 'biosamples',
        '--out-dir', $tmpdir,
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => '.',
    color       => 1,
);

is(
    $request->{data}{method},
    'pxf2bff',
    'CLI parser keeps -obff as the explicit BFF selector in entity mode'
);

is_deeply(
    $request->{data}{entities},
    ['biosamples'],
    'CLI parser accepts -obff together with --entities'
);

$request = build_cli_request(
    argv => [
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json',
        '-oomop',
        '--out-dir', $tmpdir,
        '--out-name', 'PERSON=patients.csv',
        '--ohdsi-db',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => '.',
    color       => 1,
);

is(
    $request->{data}{method},
    'bff2omop',
    'CLI parser accepts -oomop without a prefix value'
);

is(
    $request->{data}{output_name_overrides}{PERSON},
    File::Spec->catfile( $tmpdir, 'patients.csv' ),
    'CLI parser accepts --out-name for OMOP table output'
);

$request = build_cli_request(
    argv => [
        '-i', 'bff',
        't/fixtures/bff/2.0.0/in/individuals.json',
        '-o', 'omop',
        '--out-dir', $tmpdir,
        '--ohdsi-db',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => '.',
    color       => 1,
);

is(
    $request->{data}{method},
    'bff2omop',
    'CLI parser accepts generic -o omop without an output prefix'
);

my @datasetjson_files = sort glob 't/fixtures/dataset-json/1.1/in/*.json';
$request = build_cli_request(
    argv => [
        '-i', 'dataset-json',
        @datasetjson_files,
        '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml',
        '-o', 'pxf',
        'phenopackets.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is( $request->{data}{method}, 'datasetjson2pxf', 'CLI parser accepts Dataset-JSON input' );
is_deeply(
    $request->{data}{in_files},
    \@datasetjson_files,
    'CLI parser retains every Dataset-JSON domain file'
);
is(
    $request->{data}{define_xml},
    't/fixtures/dataset-xml/1.0/in/define.xml',
    'CLI parser accepts optional Define-XML metadata with Dataset-JSON'
);

$request = build_cli_request(
    argv => [
        '-idataset-json', @datasetjson_files,
        '-oomop',
        '--out-dir', $tmpdir,
        '--ohdsi-db',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => '.',
    color       => 1,
);

is(
    $request->{data}{method},
    'datasetjson2omop',
    'CLI parser accepts Dataset-JSON to OMOP output'
);

for my $case (
    [ i2b2 => 't/fixtures/i2b2/in', '-ii2b2', 'i2b22bff' ],
    [ pcornet => 't/fixtures/pcornet/7.0/in', '-ipcornet', 'pcornet2bff' ],
    [ sentinel => 't/fixtures/sentinel/in', '-isentinel', 'sentinel2bff' ],
) {
    my ( $source, $directory, $flag, $method ) = @{$case};
    $request = build_cli_request(
        argv => [ $flag, $directory, '-obff', 'individuals.json' ],
        usage_error => sub { die @_ },
        schema_file => 'share/schema/mapping-v2.json',
        out_dir     => $tmpdir,
        color       => 1,
    );
    is( $request->{data}{method}, $method, "CLI parser accepts compact $source input" );
    is_deeply( $request->{data}{in_files}, [$directory], "CLI parser retains the $source table package" );
}

$request = build_cli_request(
    argv => [
        '-i', 'PCORnet-CDM', 't/fixtures/pcornet/7.0/in',
        '-o', 'pxf', 'phenopackets.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);
is( $request->{data}{method}, 'pcornet2pxf', 'CLI parser normalizes the generic PCORnet CDM name' );

my @datasetxml_files = map { "t/fixtures/dataset-xml/1.0/in/$_.xml" } qw(dm mh lb ts);
$request = build_cli_request(
    argv => [
        '-i', 'dataset-xml',
        @datasetxml_files,
        '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml',
        '-o', 'pxf',
        'phenopackets.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is( $request->{data}{method}, 'datasetxml2pxf', 'CLI parser accepts Dataset-XML input' );
is_deeply(
    $request->{data}{in_files},
    \@datasetxml_files,
    'CLI parser retains every Dataset-XML domain file'
);
is(
    $request->{data}{define_xml},
    't/fixtures/dataset-xml/1.0/in/define.xml',
    'CLI parser retains the accompanying Define-XML file'
);

$request = build_cli_request(
    argv => [
        '-i', 'fhir',
        't/fixtures/fhir/r4/in/patient-bundle.json',
        '-o', 'pxf',
        'phenopacket.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is( $request->{data}{method}, 'fhir2pxf', 'CLI parser accepts generic FHIR input' );
is_deeply(
    $request->{data}{in_files},
    ['t/fixtures/fhir/r4/in/patient-bundle.json'],
    'CLI parser retains FHIR Bundle files'
);

$request = build_cli_request(
    argv => [
        '-i', 'cbioportal',
        't/fixtures/cbioportal/in/acyc_mgh_2016',
        '-o', 'pxf',
        'phenopackets.json',
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => $tmpdir,
    color       => 1,
);

is( $request->{data}{method}, 'cbioportal2pxf', 'CLI parser accepts generic cBioPortal input' );
is(
    $request->{data}{in_file},
    't/fixtures/cbioportal/in/acyc_mgh_2016',
    'CLI parser retains the cBioPortal study path'
);

$request = build_cli_request(
    argv => [
        '-ifhir', 't/fixtures/fhir/r4/in/patient-bundle.json',
        '-obff',
        '--entities', 'biosamples',
        '--out-dir', $tmpdir,
    ],
    usage_error => sub { die @_ },
    schema_file => 'share/schema/mapping-v2.json',
    out_dir     => '.',
    color       => 1,
);

is( $request->{data}{method}, 'fhir2bff', 'CLI parser accepts compact FHIR input' );
is_deeply(
    $request->{data}{entities},
    ['biosamples'],
    'CLI parser accepts FHIR biosample output'
);

is( parse_cli_request('--help')->{action},    'help',    'CLI parser returns the help action' );
is( parse_cli_request('--man')->{action},     'man',     'CLI parser returns the manual action' );
is( parse_cli_request('--version')->{action}, 'version', 'CLI parser returns the version action' );

my $sql = 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql';
subtest 'application defaults and CLI overrides' => sub {
    my $schema = 'share/schema/mapping-v2.json';
    my $request = build_cli_request(argv => ['-i', 'omop', $sql, '-o', 'bff', 'converted.json', '-v'],
        schema_file => $schema, stream => 1, ohdsi_db => 1);
    is($request->{data}{out_dir}, '.', 'default output directory');
    is_deeply([@{$request->{data}}{qw(stream ohdsi_db verbose)}], [1, 1, 1], 'uses supplied defaults and verbosity');
    eval { build_cli_request(schema_file => $schema) };
    like($@, qr/input/i, 'no arguments uses the built-in error handler');
};
is_deeply(
    parse_cli_request('-iomop', $sql, '-iv', '5.4', '-obff', 'individuals.json', '-ov', '2.0.0'),
    parse_cli_request('-iomop', $sql, '--input-version', '5.4', '-obff', 'individuals.json', '--output-version', '2.0.0'),
    'short version flags build the same request as the long options'
);
my $versioned = parse_cli_request('-i', 'omop', $sql, '-iv', '5.4', '-o', 'bff', 'out.json', '-ov', '2.3.0');
is_deeply(
    [ @{$versioned->{data}}{qw(method input_version output_version)} ],
    [qw(omop2bff 5.4 2.3.0)],
    'version flags do not interfere with -i and -o'
);
like(
    parse_cli_error('-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', 'out.json', '-ov', '5.5'),
    qr/Unsupported --output-version for <beacon>/,
    'short version flags use the same format validation'
);

$request = parse_cli_request(
    '-iredcap',            't/fixtures/redcap/in/redcap_data.csv',
    '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
    '--mapping-file',      't/fixtures/redcap/in/redcap_mapping.yaml',
    '-opxf',               'redcap.json',
    '--separator',         ',',
    '--self-validate-schema',
    '--debug',             2,
    '--verbose',
    '--no-color',
    '--log=parser.json',
    '--term-audit',       'term-audit.xlsx',
    '--path-to-ohdsi-db', test_ohdsi_db_dir(),
    '--exposures-file',   'share/db/concepts_candidates_2_exposure.csv',
    '--test',
    '-O',
);

is( $request->{data}{method}, 'redcap2pxf', 'CLI parser builds the REDCap to PXF route' );
is( $request->{data}{redcap_dictionary}, 't/fixtures/redcap/in/redcap_dictionary.csv', 'CLI parser retains the REDCap dictionary' );
is( $request->{data}{sep}, ',', 'CLI parser retains the requested separator' );
is( $request->{data}{debug}, 2, 'CLI parser retains the debug level' );
is( $request->{data}{verbose}, 1, 'CLI parser enables verbose mode' );
is( $request->{data}{self_validate_schema}, 1, 'CLI parser enables mapping-schema self-validation' );
is( $request->{color}, 0, 'CLI parser accepts --no-color' );
is( $request->{overwrite}, 1, 'CLI parser accepts overwrite mode' );
is( $request->{log_file}, File::Spec->catfile( $tmpdir, 'parser.json' ), 'CLI parser resolves the log path' );
is( $request->{data}{term_audit_file}, File::Spec->catfile( $tmpdir, 'term-audit.xlsx' ), 'CLI parser resolves the terminology audit path' );

$request = parse_cli_request(
    '-icdisc-odm',   't/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml',
    '--mapping-file', 't/fixtures/redcap/in/redcap_mapping.yaml',
    '-obff',          'cdisc.json',
);
is( $request->{data}{method}, 'cdiscodm2bff', 'CLI parser builds the CDISC-ODM route' );

$request = parse_cli_request(
    '-i', 'phenopackets',
    't/fixtures/pxf/2.0.0/in/pxf.json',
    '-o', 'beacon',
    'individuals.json',
);
is( $request->{data}{method}, 'pxf2bff', 'generic CLI syntax accepts model-name aliases' );

$request = parse_cli_request(
    '-i', 'omop-cdm',
    't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql',
    '-o', 'bff',
    'individuals.json',
);
is( $request->{data}{method}, 'omop2bff', 'generic CLI syntax accepts OMOP input' );

$request = parse_cli_request(
    '-i', 'ehrbase',
    't/fixtures/openehr/in/gecco_personendaten_patient.json',
    '-o', 'bff',
    'individuals.json',
);
is( $request->{data}{method}, 'openehr2bff', 'generic CLI syntax accepts the EHRbase alias' );

$request = parse_cli_request(
    '-ipxf',      't/fixtures/pxf/2.0.0/in/pxf.json',
    '-obff',
    '--entities', qw(individuals biosamples),
    '--out-dir',  $tmpdir,
    '--out-name', 'biosamples=samples.json',
);
is(
    $request->{data}{output_name_overrides}{biosamples},
    File::Spec->catfile( $tmpdir, 'samples.json' ),
    'CLI parser resolves entity output-name overrides',
);

my @generic_route_cases = (
    [ 'defaults OMOP-CDM input to BFF output', 'omop2bff',
        [ '-i', 'omop', 't/fixtures/omop/5.4/in/omop_cdm_eunomia.sql' ] ],
    [ 'defaults FHIR input to BFF output', 'fhir2bff',
        [ '-i', 'fhir', 't/fixtures/fhir/r4/in/patient-bundle.json' ] ],
    [ 'defaults openEHR input to BFF output', 'openehr2bff',
        [ '-i', 'openehr', 't/fixtures/openehr/in/gecco_personendaten_patient.json' ] ],
    [ 'accepts openEHR to OMOP output', 'openehr2omop',
        [ '-i', 'openehr', 't/fixtures/openehr/in/gecco_personendaten_patient.json',
            '-o', 'omop', '--ohdsi-db', '--conversion-report', 'report.json' ] ],
    [ 'defaults Dataset-JSON input to BFF output', 'datasetjson2bff',
        [ '-i', 'dataset-json', @datasetjson_files ] ],
    [ 'defaults Dataset-XML input to BFF output', 'datasetxml2bff',
        [ '-i', 'dataset-xml', @datasetxml_files,
            '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml' ] ],
    [ 'accepts FHIR to OMOP output', 'fhir2omop',
        [ '-i', 'fhir', 't/fixtures/fhir/r4/in/patient-bundle.json',
            '-o', 'omop', '--ohdsi-db' ] ],
    [ 'accepts Dataset-JSON to OMOP output', 'datasetjson2omop',
        [ '-i', 'dataset-json', @datasetjson_files,
            '-o', 'omop', '--ohdsi-db' ] ],
    [ 'accepts Dataset-XML to OMOP output', 'datasetxml2omop',
        [ '-i', 'dataset-xml', @datasetxml_files,
            '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml',
            '-o', 'omop', '--ohdsi-db' ] ],
    [ 'accepts REDCap tabular input', 'redcap2bff',
        [ '-i', 'redcap', 't/fixtures/redcap/in/redcap_data.csv',
            '-o', 'bff', 'individuals.json',
            '--redcap-dictionary', 't/fixtures/redcap/in/redcap_dictionary.csv',
            '--mapping-file', 't/fixtures/redcap/in/redcap_mapping.yaml' ] ],
    [ 'accepts CDISC-ODM tabular input', 'cdiscodm2bff',
        [ '-i', 'cdisc-odm', 't/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml',
            '-o', 'bff', 'individuals.json',
            '--mapping-file', 't/fixtures/redcap/in/redcap_mapping.yaml' ] ],
    [ 'accepts CSV tabular input', 'csv2bff',
        [ '-i', 'csv', 't/fixtures/csv/in/csv_data.csv',
            '-o', 'bff', 'individuals.json',
            '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml' ] ],
);

for my $case (@generic_route_cases) {
    my ( $description, $method, $argv ) = @{$case};
    is( parse_cli_request( @{$argv} )->{data}{method}, $method,
        "generic CLI syntax $description" );
}

for my $output_type (qw(csv jsonf jsonld)) {
    my $parsed = parse_cli_request(
        '-i', 'pxf', 't/fixtures/pxf/2.0.0/in/pxf.json',
        '-o', $output_type, "output.$output_type",
    );
    is(
        $parsed->{data}{method},
        "pxf2$output_type",
        "generic CLI syntax accepts $output_type output",
    );
}

subtest 'one package can be one directory or several files' => sub {
    for my $case (
        ['pcornet', 'pcornet/7.0/in'], ['sentinel', 'sentinel/in'], ['i2b2', 'i2b2/in'],
    ) {
        my ($type, $relative) = @$case;
        my $directory = "t/fixtures/$relative";
        my @files = sort glob "$directory/*.csv";
        for my $package ([$directory], \@files) {
            my $default = parse_cli_request('-i', $type, @$package);
            is($default->{data}{method}, $type . '2bff', "omitting -o selects BFF for $type");
            like($default->{data}{out_file}, qr/individuals\.json\z/, 'default file is individuals.json');
            my $pxf = parse_cli_request('-i', $type, @$package, '-o', 'pxf', 'results.json');
            is($pxf->{data}{method}, $type . '2pxf', "explicit PXF output for $type");
            my $omop = parse_cli_request('-i', $type, @$package, '-o', 'omop', '--ohdsi-db');
            is($omop->{data}{method}, $type . '2omop', "OMOP needs no positional filename for $type");
        }
        for my $bad ('missing.csv', 't/fixtures/csv/in/csv_mapping.yaml') {
            like(parse_cli_error('-i', $type, $directory, $bad), qr/clinical CDM table files/,
                "$type validates every member of an input package");
        }
    }
};

subtest 'mixed or incomplete file sets fail at the command line' => sub {
    my $bad = 't/fixtures/csv/in/csv_mapping.yaml';
    for my $case (
        ['omop', $sql, qr/OMOP-CDM table files/],
        ['dataset-json', 't/fixtures/dataset-json/1.1/in/dm.json', qr/Dataset-JSON/],
        ['dataset-xml', $datasetxml_files[0], qr/Dataset-XML/],
        ['fhir', 't/fixtures/fhir/r4/in/patient-bundle.json', qr/FHIR R4/],
    ) {
        my ($type, $source, $error) = @$case;
        for my $extra ($bad, 'not-present.json') {
            like(parse_cli_error('-i', $type, $source, $extra), $error, "$type rejects $extra");
        }
    }
};

my $packet = 't/fixtures/pxf/2.0.0/in/pxf.json';
my @entities = ('-ipxf', $packet, '-obff', '--entities', 'individuals', 'biosamples');
my $folder = File::Spec->catdir(tempdir(CLEANUP => 1), 'folder.json');
mkdir $folder or die "Cannot make temporary directory: $!";
my @cli_error_cases = (
    [ 'an override cannot overwrite another requested entity', qr/separate filename/,
        @entities, '--out-name', 'individuals=./biosamples.json', '-O' ],
    [ 'OMOP aliases cannot overwrite a default table', qr/separate filename/,
        '-ipxf', $packet, '-oomop', '--ohdsi-db', '--out-name', 'person=MEASUREMENT.csv' ],
    [ 'duplicated entities would open the same output twice', qr/duplicate entity/i,
        @entities, 'individuals' ],
    [ 'two explicit table names must differ', qr/separate filename/,
        '-ipxf', $packet, '-oomop', '--ohdsi-db', '--out-name', 'person=bundle.csv',
        '--out-name', 'observation=./bundle.csv' ],
    [ 'a log must not replace the primary output', qr/separate filename/,
        '-ipxf', $packet, '-obff', 'one.json', '--log', 'one.json' ],
    [ 'a report is a file, not a directory', qr/existing directory/,
        @entities, '--conversion-report', $folder ],
    [ 'the terminology audit cannot replace a table', qr/separate filename for --term-audit/,
        '-ipxf', $packet, '-oomop', '--ohdsi-db', '--out-name', 'person=review.tsv', '--term-audit', 'review.tsv' ],
    [ 'explicit output selection is necessary with a positional target', qr/also select BFF/,
        '-ipxf', $packet, '--entities', 'biosamples', '--out-dir', $tmpdir, $tmpdir ],
    [ 'extra path after entity outputs', qr/Unexpected extra positional/,
        @entities, '--out-dir', $tmpdir, 'extra.json' ],
    [ 'a directory alone does not select an output type', qr/Unexpected extra positional/,
        '-ipxf', $packet, '--entities', 'biosamples', '--out-dir', $tmpdir, 'extra.json' ],
    [ 'requires explicit entity names instead of silently dropping ALL', qr/Unsupported entity <ALL>/,
        '-ipxf', $packet, '-obff', '--entities', 'ALL' ],
    [ 'empty entity list never silently selects individuals', qr/--entities/, '-ipxf', $packet, '-obff', '--entities', '  ' ],
    [ 'entities require BFF output selection', qr/please select BFF output/, '-ipxf', $packet, '--entities', 'individuals' ],
    [ 'entities use a directory rather than a single output file', qr/please omit the file/,
        '-ipxf', $packet, '-obff', 'one.json', '--entities', 'individuals' ],
    [ 'entities cannot be combined with OMOP output', qr/only valid with BFF output/,
        '-ipxf', $packet, '-oomop', '--ohdsi-db', '--entities', 'individuals' ],
    [ 'single-file outputs do not accept names of other files', qr/requires either entity-aware/,
        '-ipxf', $packet, '-obff', 'one.json', '--out-name', 'individuals=other.json' ],
    [ 'cannot use the same path for a log and a conversion report', qr/separate filename/,
        @entities, '--log', 'log.json', '--conversion-report', 'log.json' ],
    [ 'OMOP cannot be converted into itself', qr/Unsupported conversion|cannot|only compatible|not supported/,
        '-i', 'omop', $sql, '-o', 'omop', '--ohdsi-db' ],
    [ 'cohorts cannot be appended to a streamed output', qr/not supported with <--stream>/,
        '-iomop', $sql, '-obff', '--entities', 'individuals', 'cohorts', '--stream' ],
    [ 'explicit Define-XML path must exist', qr/accompanying Define-XML/,
        '-idataset-xml', @datasetxml_files, '--define-xml', 'missing.xml', '-obff', 'out.json' ],
    [ 'requires an OMOP input', qr/provide omop input file/i, '-i', 'omop' ],
    [ 'requires a single document', qr/provide an input file/i, '-i', 'pxf' ],
    [ 'requires the selected output filename for tables', qr/followed by one output path/,
        '-i', 'omop', $sql, '-o', 'bff' ],
    [ 'requires the selected output filename for documents', qr/provide an output file/i,
        '-i', 'pxf', $packet, '-o', 'bff' ],
    [ 'rejects extra arguments', qr/Unexpected extra positional/, '-i', 'pxf', $packet, 'extra.json' ],
    [ 'rejects mixed output styles', qr/either the generic/, '-i', 'pxf', $packet, '-o', 'bff', '-obff', 'a.json' ],
    [ 'checks the OMOP BFF output extension', qr/only supports output files/, '-iomop', $sql, '-obff', 'output.csv' ],
    [ 'checks the OMOP PXF output extension', qr/only supports output files/, '-iomop', $sql, '-opxf', 'output.csv' ],
    [ 'does not stream derived datasets', qr/not supported with <--stream>/,
        '-iomop', $sql, '-obff', '--entities', 'datasets', '--stream' ],
    [ 'does not combine a PXF output with datasetId', qr/only supported for BFF output/,
        '-iomop', $sql, '-opxf', 'out.json', '--include-dataset-id' ],
    [ 'rejects biosamples for Sentinel', qr/not supported by conversion/,
        '-isentinel', 't/fixtures/sentinel/in', '-obff', '--entities', 'biosamples' ],
    [ 'rejects whitespace as a filename', qr/provide a filename/, @entities, '--out-name', 'individuals= ' ],
    [ 'rejects a name for an unknown entity', qr/Unsupported entity/, @entities, '--out-name', 'unknown=out.json' ],
    [ 'rejects a name for an unknown table', qr/Unsupported OMOP table/,
        '-ipxf', $packet, '-oomop', '--ohdsi-db', '--out-name', 'unknown=out.csv' ],
    [ 'report cannot be written in a missing directory', qr/existing directory/,
        @entities, '--conversion-report', 'missing/report.json' ],
    [ 'report cannot replace a default entity output', qr/separate filename/,
        @entities, '--conversion-report', 'biosamples.json' ],
    [ 'report cannot replace a renamed entity', qr/separate filename/,
        @entities, '--out-name', 'individuals=people.json', '--conversion-report', 'people.json' ],
    [ 'rejects --default-vital-status without PXF output',
        qr/--default-vital-status> is only valid with PXF output/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', 'individuals.json',
        '--default-vital-status', 'DECEASED' ],
    [ 'reports the removed -oomop PREFIX form', qr/no longer accepts a prefix/,
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-oomop', 'old-prefix',
        '--out-dir', $tmpdir, '--ohdsi-db' ],
    [ 'rejects unsupported same-format routes', qr/Unsupported conversion <bff2bff>/,
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-obff', 'individuals.json' ],
    [ 'reports the cBioPortal package requirement',
        qr/valid cBioPortal study directory or ZIP file/,
        '-icbioportal', 'missing-study.zip', '-opxf', 'phenopackets.json' ],
    [ 'requires Define-XML with Dataset-XML input',
        qr/accompanying Define-XML file with --define-xml/,
        '-idataset-xml', @datasetxml_files, '-obff', 'individuals.json' ],
    [ 'rejects an unsupported generic input type', qr/Unsupported input type <unknown>/,
        '-i', 'unknown', 'input.json', '-o', 'bff', 'output.json' ],
    [ 'rejects an unsupported generic output type', qr/Unsupported output type <unknown>/,
        '-i', 'pxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-o', 'unknown', 'output.json' ],
    [ 'rejects mixed generic and compact input syntax',
        qr/either the generic <-i\/-o> syntax or the compact/,
        '-i', 'pxf', '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json',
        '-o', 'bff', 't/fixtures/pxf/2.0.0/in/pxf.json', 'output.json' ],
    [ 'rejects generic output without generic input', qr/<-o> requires <-i>/,
        '-o', 'pxf', 'output.json' ],
    [ 'rejects comma-separated entities', qr/space-separated list/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff',
        '--entities', 'individuals,biosamples' ],
    [ 'rejects unknown BFF entities', qr/Unsupported entity <unknown>/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', '--entities', 'unknown' ],
    [ 'rejects entity selection for non-BFF output',
        qr/<--entities> is only valid with BFF output/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-opxf', 'output.json',
        '--entities', 'individuals' ],
    [ 'rejects streaming for non-OMOP input',
        qr/<--stream> is only valid with <-iomop> and <-obff>/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', 'output.json', '--stream' ],
    (map { [ "rejects unsupported openEHR to $_ output",
        qr/<--o$_>.*only compatible with <--ibff> or <--ipxf>/,
        '-i', 'openehr', 't/fixtures/openehr/in/gecco_personendaten_patient.json',
        '-o', $_, "unsupported.$_" ] } qw(csv jsonf jsonld)),
    [ 'rejects reporting on a route with no field checks',
        qr/does not support --conversion-report/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-ocsv', 'output.csv', '--conversion-report', 'stats.json' ],
    [ 'rejects invalid report formats', qr/--conversion-report with a .json/,
        '-iopenehr', 't/fixtures/openehr/in/gecco_personendaten_patient.json',
        '-obff', 'output.json', '--conversion-report', 'report.tsv' ],
    [ 'report cannot overwrite the conversion output', qr/separate filename/,
        '-iopenehr', 't/fixtures/openehr/in/gecco_personendaten_patient.json',
        '-obff', 'output.json', '--conversion-report', './output.json', '-O' ],
    [ 'rejects invalid default vital status values', qr/Unsupported value <MISSING>/,
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-opxf', 'output.json',
        '--default-vital-status', 'MISSING' ],
    [ 'rejects malformed output-name overrides', qr/Invalid <--out-name> value/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', '--entities', 'individuals',
        '--out-name', 'individuals.json' ],
    [ 'requires an output-name entity to be requested',
        qr/entity <biosamples> must also be requested/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', '--entities', 'individuals',
        '--out-name', 'biosamples=samples.json' ],
    [ 'rejects unsupported terminology audit extensions',
        qr/\.tsv, \.tsv\.gz, or \.xlsx/,
        '-icsv', 't/fixtures/csv/in/csv_data.csv',
        '--mapping-file', 't/fixtures/csv/in/csv_mapping.yaml',
        '-obff', 'output.json', '--term-audit', 'audit.csv' ],
    [ 'rejects Define-XML outside Dataset input', qr/<--define-xml> is only valid/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', 'output.json',
        '--define-xml', 't/fixtures/dataset-xml/1.0/in/define.xml' ],
    [ 'requires an OHDSI database for OMOP output', qr/Please use --ohdsi-db/,
        '-ibff', 't/fixtures/bff/2.0.0/in/individuals.json', '-oomop' ],
    [ 'requires the REDCap dictionary', qr/valid REDCap data dictionary/,
        '-iredcap', 't/fixtures/redcap/in/redcap_data.csv',
        '--mapping-file', 't/fixtures/redcap/in/redcap_mapping.yaml',
        '-obff', 'output.json' ],
    [ 'requires a mapping file for CSV input', qr/valid mapping file/,
        '-icsv', 't/fixtures/csv/in/csv_data.csv', '-obff', 'output.json' ],
    [ 'rejects OMOP table selection for other inputs',
        qr/<--omop-tables> is only valid with <-iomop>/,
        '-ipxf', 't/fixtures/pxf/2.0.0/in/pxf.json', '-obff', 'output.json',
        '--omop-tables', 'PERSON' ],
);

for my $case (@cli_error_cases) {
    my ( $description, $match, @argv ) = @{$case};
    like( parse_cli_error(@argv), $match, "CLI parser $description" );
}

my $cli = cli_script_path();

subtest 'mixed OMOP inputs cannot produce a partial export' => sub {
    my $out = File::Spec->catfile($tmpdir, 'mixed-omop.json');
    my ($exit, undef, $error) = run_command_capture(command => [
        $^X, '-Ilib', $cli, '-iomop', $sql, 't/fixtures/omop/5.4/in/PERSON.csv', '-obff', $out,
    ]);
    isnt($exit, 0, 'conversion fails');
    like($error, qr/^Error: An OMOP SQL dump must be the only input/m, 'one focused CLI error');
    ok(!-e $out, 'no partial output');
};
plan skip_all => "convert-pheno CLI not found at $cli" unless -f $cli;

my $help = qx{$^X $cli --help 2>&1};
is( $? >> 8, 0, 'CLI help exits successfully' );
my @help_contract = (
    [ like => qr/--search <type>/, 'CLI help documents --search' ],
    [ like => qr/--min-text-similarity-score <s>/, 'CLI help documents --min-text-similarity-score' ],
    [ like => qr/--text-similarity-method <m>/, 'CLI help documents --text-similarity-method' ],
    [ like => qr/--levenshtein-weight <w>/, 'CLI help documents --levenshtein-weight' ],
    [ like => qr/--term-audit <file>/, 'CLI help documents --term-audit' ],
    [ like => qr/--conversion-report <file>/, 'CLI help documents --conversion-report' ],
    [ like => qr/--input-version\|-iv <version>/, 'CLI help documents -iv' ],
    [ like => qr/--output-version\|-ov <version>/, 'CLI help documents -ov' ],
    [ like => qr/\.tsv\|\.tsv\.gz\|\.xlsx/, 'CLI help documents terminology audit formats' ],
    [ unlike => qr/--term-audit-tsv/, 'CLI help omits the superseded --term-audit-tsv option' ],
    [ unlike => qr/--search-audit-tsv/, 'CLI help omits the replaced --search-audit-tsv option' ],
    [ unlike => qr/--print-hidden-labels/, 'CLI help omits the removed hidden-label option' ],
    [ like => qr/--username\|-u <name>/, 'CLI help documents the restored username alias' ],
    [ like => qr/--default-vital-status <s>/, 'CLI help documents --default-vital-status' ],
    [ like => qr/--source-info\|--no-source-info/, 'CLI help documents --no-source-info' ],
    [ like => qr/--stream\|--no-stream/, 'CLI help documents --no-stream' ],
    [ like => qr/--log \[file\]/, 'CLI help documents --log' ],
    [ like => qr/--color\|--no-color/, 'CLI help documents --no-color' ],
    [ like => qr/-icdisc-odm <file>/, 'CLI help names CDISC-ODM explicitly' ],
    [ like => qr/-icbioportal <path>/, 'CLI help documents cBioPortal study input' ],
    [ unlike => qr/-icdisc(?:\s|\x20)<file>/, 'CLI help does not advertise the removed -icdisc flag' ],
    [ like => qr/-idataset-json <files\.\.\.>/, 'CLI help documents Dataset-JSON input' ],
    [ like => qr/-idataset-xml <files\.\.\.>/, 'CLI help documents Dataset-XML input' ],
    [ like => qr/--define-xml <file>/, 'CLI help documents the required Define-XML metadata' ],
    [ like => qr/-ifhir <files\.\.\.>/, 'CLI help documents FHIR Bundle input' ],
    [ like => qr/FHIR R4 JSON Bundles, including mCODE/, 'CLI help documents mCODE as a FHIR profile' ],
    [ like => qr/-ii2b2 <paths\.\.\.>/, 'CLI help documents i2b2 table input' ],
    [ like => qr/-ipcornet <paths\.\.\.>/, 'CLI help documents PCORnet CDM table input' ],
    [ like => qr/-isentinel <paths\.\.\.>/, 'CLI help documents Sentinel CDM table input' ],
    [ like => qr/OMOP-CDM CSV\/TSV files, one directory or ZIP package/s, 'CLI help documents OMOP table packages' ],
    [ like => qr/exported tables rather than live databases/, 'CLI help states the clinical CDM input boundary' ],
    [ like => qr/\[ALIVE\|DECEASED\|UNKNOWN_STATUS\]/, 'CLI help documents supported vitalStatus fallback values' ],
    [ like => qr/Supported:\s+individuals,\s+biosamples,\s+datasets,\s+cohorts/s, 'CLI help documents the supported BFF entities' ],
    [ like => qr/biosamples are emitted from -ipxf, cBioPortal samples,\s+FHIR Specimen, OMOP SPECIMEN, or mapping rules/s, 'CLI help documents all first-class biosample sources' ],
    [ like => qr/Mapping V2 YAML or JSON file targeting\s+Beacon 2\.3\.0 or 2\.0\.0/s, 'CLI help documents the mapping and Beacon schema contract' ],
    [ like => qr/datasets and\s+cohorts are synthesized from individuals/s, 'CLI help documents synthesized dataset and cohort entities' ],
    [ like => qr/Use with -obff and --out-dir/s, 'CLI help documents that entity mode keeps -obff explicit' ],
    [ like => qr/-obff FILE keeps the individuals-only BFF behavior\./s, 'CLI help documents the individuals-only BFF behavior' ],
    [ like => qr/-obff --entities \.\.\. --out-dir DIR writes one file per requested BFF entity\./s, 'CLI help documents the explicit entity-aware BFF form' ],
    [ like => qr/-oomop --out-dir DIR writes one file per emitted OMOP table\./s, 'CLI help documents the out-dir based OMOP table output mode' ],
    [ like => qr/-oomop\s+OMOP-CDM CSV table output \(use with --out-dir\)/s, 'CLI help documents OMOP output as out-dir based multi-file output' ],
    [ like => qr/--out-name k=file\s+Override one multi-file output name/s, 'CLI help documents the shared multi-file rename flag' ],
);

for my $check (@help_contract) {
    my ( $kind, $pattern, $description ) = @{$check};
    if ( $kind eq 'like' ) {
        like( $help, $pattern, $description );
    }
    else {
        unlike( $help, $pattern, $description );
    }
}

my $usage_error_output =
  qx{$^X $cli -ipxf t/fixtures/pxf/2.0.0/in/pxf.json --entities biosamples --out-dir $tmpdir 2>&1};
is( $? >> 8, 1, 'CLI validation error exits with status 1' );
like(
    $usage_error_output,
    qr/Error: .*select BFF output with <-obff>/s,
    'CLI validation error keeps the focused message'
);
like(
    $usage_error_output,
    qr/Run `convert-pheno --help` for full usage/,
    'CLI validation error points users to --help for the full reference'
);
unlike(
    $usage_error_output,
    qr/Common input flags:/,
    'CLI validation error no longer dumps the full help text'
);

done_testing();
