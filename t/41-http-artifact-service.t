use strict;
use warnings;

use lib qw(./lib ../lib t/lib);

use File::Find qw(find);
use File::Temp qw(tempdir);
use IO::Compress::Zip qw($ZipError);
use JSON::XS qw(decode_json);
use Path::Tiny qw(path);
use Test::More;
use Text::CSV_XS;

use Convert::Pheno::HTTP::Service qw(catalog execute execute_files is_service_error);
use Convert::Pheno::Operations qw(public_conversions);
use Test::ConvertPheno qw(test_ohdsi_db_dir write_json_file write_zip_from_files);

sub load_json {
    return decode_json( path(shift)->slurp_raw );
}

my $catalog = catalog();
my %catalog_by_id = map { $_->{id} => $_ } @{ $catalog->{data} };
for my $route (qw(pxf2bff bff2pxf omop2bff csv2bff redcap2bff cdiscodm2bff)) {
    ok( !exists $catalog_by_id{$route}{maturity}, "$route has no blanket experimental designation" );
}
for my $route (qw(fhir2bff openehr2bff datasetjson2bff datasetxml2bff i2b22bff pcornet2bff sentinel2bff cbioportal2bff)) {
    is( $catalog_by_id{$route}{maturity}, 'experimental', "$route retains its documented experimental source profile" );
}
is( $catalog->{meta}{count}, 45, 'catalog exposes every public route' );
is( $catalog_by_id{openehr2omop}{maturity}, 'experimental', 'openEHR to OMOP retains its experimental designation' );
is_deeply( $catalog_by_id{openehr2omop}{resources}, ['ohdsi'], 'openEHR to OMOP requires OHDSI' );
is_deeply(
    [ sort map { $_->{id} } @{ $catalog->{data} } ],
    public_conversions(),
    'catalog route list comes from the public registry'
);
my ($i2b2_omop_route) = grep { $_->{id} eq 'i2b22omop' } @{ $catalog->{data} };
ok(
    scalar( grep { $_->{name} eq 'term_audit' } @{ $i2b2_omop_route->{options} } ),
    'OMOP-target table routes expose terminology audit output',
);
my ($omop_bff_route) = grep { $_->{id} eq 'omop2bff' } @{ $catalog->{data} };
my ($omop_separator) = grep { $_->{name} eq 'separator' } @{$omop_bff_route->{options}};
my %omop_options = map { $_->{name} => $_ } @{$omop_bff_route->{options}};
ok($omop_options{ohdsi_db}, 'OMOP input offers optional installed vocabulary lookup');
ok(scalar(grep { $_ eq 'SPECIMEN' } @{$omop_options{omop_tables}{values}}), 'OMOP table choices come from core definitions');
ok($omop_options{source_info}{description}, 'Source provenance has a user-facing explanation');
ok(scalar(grep { $_->{name} eq 'exposures' && !$_->{required} } @{$omop_bff_route->{input}{files}}), 'Custom exposure list is an optional managed file');
ok(!scalar(grep { $_->{name} eq 'omop_tables' } @{$catalog_by_id{pxf2bff}{options}}), 'OMOP-only settings are not offered for PXF input');
for my $invalid (['NOT_A_TABLE'], 'PERSON', [undef]) {
    eval { execute('omop2bff', {input => {data => {}}, options => {omop_tables => $invalid}}) };
    my $error = $@;
    ok(is_service_error($error) && $error->status == 422, 'Invalid OMOP table selection is rejected');
}
eval { execute('omop2bff', {input => {data => {}}, options => {stream => 'yes'}}) };
my $stream_error = $@;
ok(is_service_error($stream_error) && $stream_error->status == 422, 'Streaming requires a JSON boolean');
ok($omop_separator, 'OMOP file routes advertise a separator override');
ok(!exists $omop_separator->{default}, 'OMOP keeps extension-based separator defaults');
ok(
    scalar( grep { $_->{name} eq 'mapping' && !$_->{required} }
          @{ $omop_bff_route->{input}{files} } ),
    'OMOP-to-BFF advertises an optional metadata mapping',
);
my ($omop_pxf_route) = grep { $_->{id} eq 'omop2pxf' } @{ $catalog->{data} };
ok(
    !scalar( grep { $_->{name} eq 'mapping' }
          @{ $omop_pxf_route->{input}{files} } ),
    'OMOP-to-PXF does not advertise BFF entity metadata',
);
my ($pxf_bff_route) = grep { $_->{id} eq 'pxf2bff' } @{ $catalog->{data} };
ok(
    scalar( grep { $_ eq 'multipart' } @{ $pxf_bff_route->{input}{transports} }),
    'PXF-to-BFF offers file upload when a metadata mapping is needed',
);

sub uploaded_file {
    my ( $path, $filename ) = @_;
    return { path => $path, filename => $filename || path($path)->basename };
}

sub rejects_request {
    my ( $call, $message, $description ) = @_;
    eval { $call->() };
    my $error = $@;
    ok( is_service_error($error) && $error->status == 422 && $error->message =~ $message,
        $description ) or diag( $error || 'Request unexpectedly succeeded' );
}

subtest 'invalid requests identify the field to correct' => sub {
    for my $case (
        ['non-object body',   [],                                       qr/JSON object/],
        ['unknown field',     {inputs => {}},                           qr/'inputs'/],
        ['options type',      {options => []},                          qr/'options'/],
        ['missing input',     {},                                       qr/'input'/],
        ['missing data',      {input => {}},                            qr/input.data/],
        ['extra input key',   {input => {data => [], path => 'x'}},      qr/'path'/],
        ['scalar data',       {input => {data => 'not a document'}},     qr/object or array/],
        ['output type',       {output => []},                           qr/'output'/],
        ['unknown output',    {output => {directory => 'x'}},            qr/'directory'/],
        ['entities type',     {output => {entities => 'individuals'}},  qr/'entities'/],
        ['empty selection',   {output => {entities => []}},             qr/at least one/i],
        ['null entity',       {output => {entities => [undef]}},        qr/Unsupported BFF entity/],
        ['structured entity', {output => {entities => [{}]}},           qr/Unsupported BFF entity/],
        ['unsupported entity',{output => {entities => ['variants']}},   qr/variants/],
        ['metadata type',     {output => {derived_entity_overrides => []}}, qr/derived_entity_overrides/],
    ) {
        my ($name, $request, $message) = @$case;
        rejects_request( sub { execute('pxf2bff', $request) }, $message, $name );
    }
    for my $case (
        [search => 'automatic'], [search => []], [search => undef], [separator => []], [separator => undef],
        [min_text_similarity_score => -0.01], [levenshtein_weight => []], [levenshtein_weight => undef],
        [min_text_similarity_score => 1.01], [levenshtein_weight => 'high'],
        [levenshtein_weight => 'NaN'], [test => 'false'], [test => undef],
    ) {
        my ($name, $value) = @$case;
        rejects_request( sub { execute_files('csv2bff', {options => {$name => $value}}, {}) },
            qr/\Q$name\E/, "invalid $name rejected before reading files" );
    }
    for my $value ([], undef, -1, 0.5, '9' x 400) {
        rejects_request( sub { execute('omop2bff', {options => {max_lines_sql => $value}}) },
            qr/max_lines_sql/, 'participant limit must be a non-negative integer' );
    }
    for my $value ([undef], [[]]) {
        rejects_request( sub { execute('omop2bff', {options => {omop_tables => $value}}) },
            qr/OMOP input tables/, 'table names must be defined scalars' );
    }
    eval { execute('unknown', {}) };
    my $error = $@;
    ok( is_service_error($error) && $error->status == 404, 'unknown routes return 404, not a conversion error' );
};

subtest 'CSV uploads require one source file and its mapping' => sub {
    my $source = uploaded_file('t/fixtures/csv/in/csv_data.csv');
    my $mapping = uploaded_file('t/fixtures/csv/in/csv_mapping.yaml');
    for my $case (
        ['ungrouped files', [$source], qr/grouped by role/],
        ['missing mapping', {source => [$source]}, qr/'mapping'.*missing/],
        ['missing source', {mapping => [$mapping]}, qr/'source'.*missing/],
        ['duplicate source', {source => [$source, $source]}, qr/'source'.*at most 1/],
        ['wrong file type', {source => [$mapping]}, qr/not accepted.*source/],
        ['unknown role', {unknown => [$source]}, qr/role 'unknown'/],
        ['file list required', {source => $source}, qr/'source'.*array/],
        ['invalid file', {source => [{}]}, qr/'source'.*invalid file/],
        ['not a file descriptor', {source => ['file']}, qr/'source'.*invalid file/],
        ['missing filename', {source => [{path => $source->{path}}]}, qr/'source'.*invalid file/],
        ['invalid filename', {source => [{%$source, filename => []}]}, qr/'source'.*invalid file/],
        ['directory upload', {source => [uploaded_file('t/fixtures/csv/in')]}, qr/'source'.*invalid file/],
    ) {
        my ($name, $files, $message) = @$case;
        rejects_request( sub { execute_files('csv2bff', {}, $files) }, $message, $name );
    }
    my $files = {source => [$source], mapping => [$mapping]};
    for my $workspace (undef, $source->{path}) {
        eval { execute_files('csv2bff', {options => {term_audit => 'tsv'}}, $files, {workspace => $workspace}) };
        my $error = $@;
        ok(is_service_error($error) && $error->status == 500 && $error->message =~ /workspace/,
            'a missing audit workspace is a server error, not a problem with the CSV');
    }
    my $result = execute_files('csv2bff', {options => {separator => ',', term_audit => 'none'}}, $files);
    ok(!exists $result->{meta}{terminologyAudit}, 'disabling the audit needs no workspace');
};

sub zip_directory {
    my ( $directory, $destination ) = @_;
    my @files;
    find( { no_chdir => 1, wanted => sub { push @files, $File::Find::name if -f $File::Find::name } }, $directory );
    my $zip;
    for my $file ( sort @files ) {
        my $name = $file;
        $name =~ s{^\Q$directory\E[\\/]*}{};
        if ($zip) {
            $zip->newStream( Name => $name ) or die $ZipError;
        }
        else {
            $zip = IO::Compress::Zip->new( $destination, Name => $name ) or die $ZipError;
        }
        $zip->print( path($file)->slurp_raw );
    }
    $zip->close;
}

{
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = '/missing/convert-pheno-resource';
    my ($route) = grep { $_->{id} eq 'bff2omop' } @{ catalog()->{data} };
    ok( !$route->{available}, 'OHDSI-dependent conversion remains visible when unavailable' );
    like( $route->{unavailableReason}, qr/ohdsi\.db/i, 'catalog explains the missing resource' );

    my $error;
    eval { execute( 'bff2omop', { input => { data => {} } } ); 1 }
      or $error = $@;
    ok( is_service_error($error), 'unavailable conversion returns a service error' );
    is( $error->status, 503, 'unavailable resource uses 503' );
    eval { execute('omop2bff', {input => {data => {}}, options => {ohdsi_db => JSON::XS::true}}) };
    $error = $@;
    ok(is_service_error($error) && $error->status == 503, 'Optional OHDSI lookup checks the installed resource before conversion');
}

local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = test_ohdsi_db_dir();

my $upload_workspace = tempdir( CLEANUP => 1 );
my $cbio_zip = path($upload_workspace)->child('acyc_mgh_2016.zip')->stringify;
zip_directory( 't/fixtures/cbioportal/in/acyc_mgh_2016', $cbio_zip );
my $omop_zip = path($upload_workspace)->child('omop-tables.zip')->stringify;
write_zip_from_files(
    $omop_zip,
    [ map {
        +{
            file => "t/fixtures/omop/5.4/in/$_.csv",
            name => "tables/$_.csv",
        }
    } qw(CONCEPT DRUG_EXPOSURE PERSON) ],
);
my $omop_metadata_file =
  path($upload_workspace)->child('omop-metadata.json')->stringify;
{
    no warnings 'redefine';
    my $captured;
    local *Convert::Pheno::HTTP::Service::_execute_arguments = sub { $captured = $_[3]; return {} };
    execute_files('omop2bff', {options => {
        source_info => JSON::XS::false, omop_tables => ['DRUG_EXPOSURE'],
        ohdsi_db => JSON::XS::true, max_lines_sql => 0,
    }}, {
        source => [uploaded_file($omop_zip)],
        exposures => [uploaded_file('share/db/concepts_candidates_2_exposure.csv')],
    }, {workspace => $upload_workspace});
    is_deeply($captured->{omop_tables}, ['DRUG_EXPOSURE'], 'Selected tables reach conversion arguments unchanged');
    ok(!$captured->{source_info}, 'Disabled source provenance reaches conversion arguments');
    ok($captured->{ohdsi_db}, 'Optional vocabulary lookup reaches conversion arguments');
    is($captured->{max_lines_sql}, 0, 'An unlimited processing value is preserved');
    is($captured->{exposures_file}, 'share/db/concepts_candidates_2_exposure.csv', 'Managed exposure input reaches the core file argument');
}
write_json_file(
    $omop_metadata_file,
    {
        mappingVersion => 2,
        source         => { profile => 'omop' },
        target         => { model => 'beacon', schemaVersion => '2.0.0' },
        project        => { id => 'http-omop-study', version => '1' },
        beacon         => {
            datasets => { defaults => { name => 'HTTP OMOP dataset' } },
            cohorts  => { defaults => { name => 'HTTP OMOP cohort' } },
        },
    },
);
my @dataset_json = map { uploaded_file($_) }
  sort glob 't/fixtures/dataset-json/1.1/in/*.json';
my @dataset_xml = map { uploaded_file("t/fixtures/dataset-xml/1.0/in/$_.xml") }
  qw(dm mh lb ts);

my @file_cases = (
    {
        route => 'omop2bff',
        files => {source => [map {uploaded_file("t/fixtures/omop/5.4/in/gz/$_.csv.gz")} qw(PERSON CONCEPT)]},
        options => {separator => "\t"},
    },
    {
        route => 'csv2bff',
        files => {
            source  => [ uploaded_file('t/fixtures/csv/in/csv_data.csv') ],
            mapping => [ uploaded_file('t/fixtures/csv/in/csv_mapping.yaml') ],
        },
        options => { separator => ',', term_audit => 'tsv' },
    },
    {
        route => 'redcap2bff',
        files => {
            source     => [ uploaded_file('t/fixtures/redcap/in/redcap_data.csv') ],
            dictionary => [ uploaded_file('t/fixtures/redcap/in/redcap_dictionary.csv') ],
            mapping    => [ uploaded_file('t/fixtures/redcap/in/redcap_mapping.yaml') ],
        },
    },
    {
        route => 'cdiscodm2bff',
        files => {
            source     => [ uploaded_file('t/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml') ],
            dictionary => [ uploaded_file('t/fixtures/redcap/in/redcap_dictionary.csv') ],
            mapping    => [ uploaded_file('t/fixtures/redcap/in/redcap_mapping.yaml') ],
        },
    },
    {
        route => 'datasetjson2bff',
        files => { source => \@dataset_json },
    },
    {
        route => 'datasetxml2bff',
        files => {
            source => \@dataset_xml,
            define => [ uploaded_file('t/fixtures/dataset-xml/1.0/in/define.xml') ],
        },
    },
    {
        route => 'cbioportal2bff',
        files => { source => [ uploaded_file( $cbio_zip, 'acyc_mgh_2016.zip' ) ] },
    },
    {
        route => 'i2b22bff',
        files => { source => [ uploaded_file('t/fixtures/i2b2/in/PATIENT_DIMENSION.csv'), uploaded_file('t/fixtures/i2b2/in/OBSERVATION_FACT.csv') ] },
    },
    {
        route => 'pcornet2bff',
        files => { source => [ uploaded_file('t/fixtures/pcornet/7.0/in/DEMOGRAPHIC.csv'), uploaded_file('t/fixtures/pcornet/7.0/in/DIAGNOSIS.csv') ] },
    },
    {
        route => 'sentinel2bff',
        files => { source => [ uploaded_file('t/fixtures/sentinel/in/DEMOGRAPHIC.csv'), uploaded_file('t/fixtures/sentinel/in/DIAGNOSIS.csv') ] },
    },
    {
        route => 'omop2bff',
        files => {
            source => [ uploaded_file( $omop_zip, 'omop-tables.zip' ) ],
        },
    },
);

my %file_response;
for my $case (@file_cases) {
    my $response = execute_files(
        $case->{route},
        {
            output  => { entities => ['individuals'] },
            options => { %{ $case->{options} || {} }, test => JSON::XS::true },
        },
        $case->{files},
        { workspace => $upload_workspace },
    );
    $file_response{ $case->{route} } = $response;
    ok( $response->{ok}, "$case->{route} succeeds through the file service" );
    is( $response->{artifacts}[0]{filename}, 'individuals.json',
        "$case->{route} returns the requested BFF entity" );
}
ok(
    scalar( grep { $_->{filename} eq 'term-audit.tsv' }
          @{ $file_response{csv2bff}{artifacts} } ),
    'file service returns the requested terminology audit artifact',
);
my $audit_review = $file_response{csv2bff}{meta}{terminologyAudit};
my $procedure_review = execute_files(
    'bff2omop',
    { options => { term_audit => 'xlsx', test => JSON::XS::true } },
    { source => [ uploaded_file('t/fixtures/bff/2.0.0/in/individuals.json') ] },
    { workspace => $upload_workspace },
)->{meta}{terminologyAudit};
my ($inactive) = grep { $_->{source_value} eq 'OPCS4:L46.3' } @{ $procedure_review->{rows} };
is( $procedure_review->{counts}{review_mapping}, 1, 'Desktop receives a separate mapping review count' );
is( $inactive->{converted_term_id}, 'OHDSI:NA0000', 'Desktop sees the fallback, not an inactive concept' );
is( $inactive->{best_candidate_id}, 'OHDSI:4101470', 'Desktop can inspect the suggestion separately' );
like( $inactive->{mapping_path}, qr/Maps to: SNOMED:25381003/, 'Desktop receives the relationship evidence' );

my $compound_audit = execute_files(
    'csv2omop',
    { options => { separator => ',', term_audit => 'tsv', test => JSON::XS::true } },
    {
        source => [ uploaded_file('t/fixtures/csv/in/csv_data.csv') ],
        mapping => [ uploaded_file('t/fixtures/csv/in/csv_mapping.yaml') ],
    },
    { workspace => $upload_workspace },
);
my $compound_review = $compound_audit->{meta}{terminologyAudit};
ok( $compound_review, 'compound conversion exposes terminology review to Desktop' );
my ($compound_report) = grep { $_->{filename} eq 'term-audit.tsv' }
  @{ $compound_audit->{artifacts} };
my @compound_lines = grep { length } split /\n/, $compound_report->{content};
is( $compound_review->{totalDecisions}, scalar(@compound_lines) - 1,
    'compound review describes the final audit report rather than an intermediate stage' );
ok( $compound_review && !grep({ $_->{ontology} ne 'ohdsi' } @{ $compound_review->{rows} || [] }),
    'CSV-to-OMOP review exposes the final OMOP vocabulary decisions' );
ok( $audit_review, 'file service returns structured terminology review metadata' );
is( $audit_review->{reportArtifactId}, 'term-audit',
    'terminology review identifies its complete downloadable report' );
is( $audit_review->{previewRows}, scalar @{ $audit_review->{rows} },
    'terminology review reports the number of retained preview rows' );
my $audit_count = 0;
$audit_count += $_ for values %{ $audit_review->{counts} };
is( $audit_count, $audit_review->{totalDecisions},
    'terminology review counts cover every audit decision' );
ok(
    !grep(
        { $_->{review_action} !~ /\A(?:keep|review_similarity|resolve_or_accept_fallback|review_source_fallback)\z/ }
          @{ $audit_review->{rows} }
    ),
    'terminology review rows use the authoritative review actions',
);

my $omop_metadata_response = execute_files(
    'omop2bff',
    {
        output  => { entities => [qw(datasets cohorts)] },
        options => { test => JSON::XS::true },
    },
    {
        source  => [ uploaded_file( $omop_zip, 'omop-tables.zip' ) ],
        mapping => [ uploaded_file( $omop_metadata_file, 'omop-metadata.json' ) ],
    },
    { workspace => $upload_workspace },
);
is(
    decode_json( $omop_metadata_response->{artifacts}[0]{content} )->[0]{id},
    'http-omop-study',
    'multipart OMOP metadata mapping overrides the dataset id',
);
is(
    decode_json( $omop_metadata_response->{artifacts}[1]{content} )->[0]{name},
    'HTTP OMOP cohort',
    'multipart OMOP metadata mapping overrides cohort metadata',
);

my $bff      = load_json('t/fixtures/bff/2.0.0/in/roundtrip/individuals.json');
my $pxf      = load_json('t/fixtures/pxf/2.0.0/in/pxf.json');
my $fhir     = load_json('t/fixtures/fhir/r4/in/patient-bundle.json');
my $openehr  = load_json('t/fixtures/openehr/in/gecco_personendaten_patient.json');
my $omop_req = load_json('t/fixtures/http-omop-request.json');
my $omop     = $omop_req->{input}{data};

subtest 'JSON-LD file delivery matches the in-memory conversion' => sub {
    my $dir = Path::Tiny->tempdir;
    $dir->child('notes.txt')->spew_utf8('not an output');
    $dir->child('staging')->mkpath;
    my $request = {input => {data => [$bff->[0]]}};
    my $response = execute('bff2jsonld', $request, { directory => "$dir" });
    is(scalar @{$response->{artifacts}}, 1, 'unrelated files and directories are not delivered');
    my $file = $response->{artifacts}[0];
    is($file->{filename}, 'result.jsonld', 'JSON-LD file has the expected extension');
    is($file->{mediaType}, 'application/ld+json', 'JSON-LD media type is preserved');
    my $bytes = $dir->child($file->{filename})->slurp_raw;
    is($file->{bytes}, length $bytes, 'metadata reports the number of bytes written');
    my $inline = execute('bff2jsonld', $request);
    is_deeply(decode_json($bytes), decode_json($inline->{artifacts}[0]{content}), 'both transports return the same document');
};

subtest 'a conversion report is an optional result, not a path supplied by the client' => sub {
    for my $route (qw(omop2bff openehr2bff openehr2omop csv2omop bff2omop bff2pxf omop2pxf
        pxf2bff datasetjson2bff datasetxml2bff fhir2bff cbioportal2bff i2b22bff pcornet2bff sentinel2bff)) {
        my ($flag) = grep { $_->{name} eq 'conversion_report' } @{ $catalog_by_id{$route}{options} };
        ok( $flag && $flag->{kind} eq 'boolean' && !$flag->{default}, "$route advertises the report" );
    }
    rejects_request( sub { execute( 'omop2bff', { input => { data => $omop },
          options => { conversion_report => '/tmp/client.json' } } ) },
        qr/conversion_report/, 'a path cannot be passed as a report option' );
    rejects_request( sub { execute( 'pxf2csv', { input => { data => $pxf },
          options => { conversion_report => JSON::XS::true } } ) },
        qr/conversion_report/, 'no report for a route without checks' );
    my $response = execute( 'openehr2omop', { input => { data => $openehr },
        options => { conversion_report => JSON::XS::true, test => JSON::XS::true } } );
    my $report = $response->{meta}{conversionReport};
    is_deeply( [map { $_->{stage} } @{ $report->{stages} }],
        [qw(openehr2bff bff2omop)], 'both stages returned by the JSON service' );
    my ($file) = grep { $_->{filename} eq 'conversion-report.json' } @{ $response->{artifacts} };
    is_deeply( decode_json($file->{content}), $report, 'the download and response metadata agree' );
    my $without = execute( 'omop2bff', { input => { data => $omop },
        options => { conversion_report => JSON::XS::false, test => JSON::XS::true } } );
    ok( !exists $without->{meta}{conversionReport} && @{ $without->{artifacts} } == 1,
        'opting out does not add a file or metadata' );
};

# Use a PXF generated by the Perl serializer from an OMOP-compatible BFF
# fixture for the pxf2omop route.
my $pxf_omop_artifacts = execute(
    'bff2pxf',
    { input => { data => $bff }, options => { test => JSON::XS::true } }
)->{artifacts};
my $pxf_for_omop = decode_json( $pxf_omop_artifacts->[0]{content} );

my %input_for = (
    bff      => $bff,
    fhir     => $fhir,
    omop     => $omop,
    openehr  => $openehr,
    pxf      => $pxf,
);

my $i2b2_json = execute(
    'i2b22bff',
    {
        input => {
            data => {
                PATIENT_DIMENSION => [ { PATIENT_NUM => 'HTTP-I2B2-1', SEX_CD => 'F' } ],
                OBSERVATION_FACT  => [],
            },
        },
        output  => { entities => ['individuals'] },
        options => { test => JSON::XS::true },
    }
);
ok( $i2b2_json->{ok}, 'i2b2 succeeds through the JSON artifact service' );
is(
    decode_json( $i2b2_json->{artifacts}[0]{content} )->[0]{id},
    'HTTP-I2B2-1',
    'i2b2 JSON service input retains the patient identifier',
);

my @routes = qw(
  bff2csv bff2jsonf bff2jsonld bff2omop bff2pxf
  fhir2bff fhir2omop fhir2pxf omop2bff omop2pxf
  openehr2bff openehr2omop openehr2pxf pxf2bff pxf2csv pxf2jsonf
  pxf2jsonld pxf2omop
);

for my $route (@routes) {
    my ($source) = $route =~ /\A(bff|fhir|omop|openehr|pxf)2/;
    my $data = $route eq 'pxf2omop' ? $pxf_for_omop : $input_for{$source};
    my $output = $route =~ /2bff\z/ ? { entities => ['individuals'] } : {};
    my $response = execute(
        $route,
        {
            input   => { data => $data },
            output  => $output,
            options => { test => JSON::XS::true },
        }
    );
    ok( $response->{ok}, "$route succeeds through the artifact service" );
    ok( @{ $response->{artifacts} } > 0, "$route returns at least one artifact" );
    for my $artifact ( @{ $response->{artifacts} } ) {
        ok( defined $artifact->{content} && !ref $artifact->{content},
            "$route returns serialized artifact content" );
        like( $artifact->{filename}, qr/\.(?:json|jsonld|csv)\z/,
            "$route returns a download filename" );
        if ($route =~ /2jsonld\z/) {
            is( $catalog_by_id{$route}{maturity}, 'experimental', "$route flags the export" );
            is( $artifact->{mediaType}, 'application/ld+json', "$route declares the linked-data media type" );
            my $records = JSON::XS->new->decode($artifact->{content});
            is( $records->[0]{'@context'}{'@version'}, 1.1, "$route embeds the context in the download" );
        }
    }
}

my $fhir_multi = execute(
    'fhir2bff',
    {
        input  => { data => $fhir },
        output => { entities => [qw(individuals biosamples datasets cohorts)] },
        options => { test => JSON::XS::true },
    }
);
is_deeply(
    [ map { $_->{filename} } @{ $fhir_multi->{artifacts} } ],
    [qw(individuals.json biosamples.json datasets.json cohorts.json)],
    'FHIR emits one artifact for every requested BFF entity'
);
for my $artifact ( @{ $fhir_multi->{artifacts} } ) {
    my $expected = load_json( 't/fixtures/fhir/r4/out/bff/2.3.0/' . $artifact->{filename} );
    my $actual = decode_json( $artifact->{content} );
    # File and in-memory adapters intentionally identify their source
    # differently; the clinical and entity structures must otherwise match.
    for my $index ( 0 .. $#{$actual} ) {
        next unless exists $actual->[$index]{info}
          && exists $actual->[$index]{info}{fhir}
          && ref( $actual->[$index]{info}{fhir}{bundles} ) eq 'ARRAY';
        for my $bundle_index ( 0 .. $#{ $actual->[$index]{info}{fhir}{bundles} } ) {
            $expected->[$index]{info}{fhir}{bundles}[$bundle_index]{source} =
              $actual->[$index]{info}{fhir}{bundles}[$bundle_index]{source};
        }
    }
    is_deeply( $actual, $expected,
        "$artifact->{filename} matches the existing FHIR reference structurally" );
}

my $csv_response = execute(
    'bff2csv',
    { input => { data => load_json('t/fixtures/bff/2.0.0/in/individuals.json') }, options => { test => JSON::XS::true } }
);
my $csv = Text::CSV_XS->new( { binary => 1, sep_char => ';' } );
open my $csv_fh, '<', \$csv_response->{artifacts}[0]{content};
my $generated_rows = $csv->getline_all($csv_fh);
close $csv_fh;
my $reference_rows = Text::CSV_XS::csv(
    in => 't/fixtures/bff/2.0.0/out/csv/individuals.csv', sep_char => ';'
);
is_deeply( $generated_rows, $reference_rows,
    'CSV artifact matches the parsed CLI reference fixture' );

my $path_error;
eval {
    execute( 'pxf2bff', { input => { data => '/tmp/individuals.json' } } );
    1;
} or $path_error = $@;
is( $path_error->status, 422, 'filesystem-shaped scalar input is rejected' );

my $option_error;
eval {
    execute( 'pxf2csv', {
        input => { data => $pxf }, options => { default_vital_status => 'ALIVE' }
    } );
    1;
} or $option_error = $@;
is( $option_error->status, 422, 'route-inapplicable option is rejected' );

subtest 'desktop and external clients get actionable conversion errors' => sub {
    my $root = tempdir(CLEANUP => 1);
    my $empty = path($root,'private.csv');
    $empty->touch;
    my $parts = {
        source => [uploaded_file("$empty", 'study.csv')],
        mapping => [uploaded_file('t/fixtures/csv/in/csv_mapping.yaml')],
    };
    eval { execute_files('csv2bff', {options => {separator => ','}}, $parts) };
    my $error = $@;
    ok( is_service_error($error) && $error->status == 422 && $error->code eq 'conversion_error',
        'missing input header is a conversion error' );
    like( $error->message, qr/study\.csv/, 'the user sees their filename' );
    unlike( $error->message, qr/\Q$root\E/, 'no private upload location' );
    rejects_request( sub { execute_files('csv2bff', {}, { %$parts,
        mapping => [uploaded_file($root)] }, {native => 1}) },
        qr/invalid file/, 'a directory can never be a mapping' );
    rejects_request( sub { execute_files('csv2bff', {}, { %$parts,
        source => [uploaded_file($root)] }, {native => 1}) },
        qr/invalid file/, 'a directory cannot supply a CSV source' );
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = $root;
    for my $request ( ['bff2omop', {}], ['omop2bff', {ohdsi_db => JSON::XS::true}] ) {
        eval { execute($request->[0], { options => $request->[1], input => {data => {}} }) };
        my $missing = $@;
        ok( is_service_error($missing) && $missing->status == 503 && $missing->code eq 'resource_unavailable',
            'unavailable vocabulary is not treated as an invalid payload' );
    }
    my $result = execute('omop2bff', { input => { data => $omop } });
    is( $result->{artifacts}[0]{filename}, 'individuals.json', 'provided CONCEPT table does not need OHDSI' );
};

subtest 'delivery writes the selected report, not a second implicit copy' => sub {
    for my $audit (qw(tsv none)) {
        my $out = tempdir(CLEANUP => 1);
        my $response = execute('bff2omop', {
            input => { data => $bff }, options => { term_audit => $audit, conversion_report => JSON::XS::true },
        }, { native => 1, directory => $out, workspace => $out, report_examples => 1 });
        my @names = map { $_->{filename} } @{$response->{artifacts}};
        ok( scalar(grep { $_ eq 'PERSON.csv' } @names), 'OMOP tables delivered' );
        is_deeply( [sort grep { !/\.csv$/ } @names], [ 'conversion-report.json', ($audit eq 'tsv' ? 'term-audit.tsv' : ()) ],
            "in-memory OMOP delivery with audit=$audit" );
    }
};

subtest 'request metadata is applied only to the requested export' => sub {
    my $request = {
        input => {data => $pxf},
        output => {entities => ['datasets'],
            derived_entity_overrides => {datasets => {id => 'study-A', name => 'Study A'}}},
    };
    my $first = execute('pxf2bff', $request)->{artifacts};
    is_deeply([map {$_->{filename}} @$first], ['datasets.json'], 'only the requested collection is exposed');
    my $dataset = decode_json($first->[0]{content})->[0];
    is_deeply([@$dataset{qw(id name)}], ['study-A', 'Study A'], 'the request sets the identifier and name');
    delete $request->{output}{derived_entity_overrides};
    my $second = execute('pxf2bff', $request)->{artifacts};
    is(decode_json($second->[0]{content})->[0]{id}, 'dataset-1', 'no metadata leaks into the next request');
};

subtest 'an empty structured file is not a successful Desktop export' => sub {
    no warnings 'redefine';
    local *Convert::Pheno::HTTP::Service::execute_file_conversion = sub {
        my ($convert, $args) = @_;
        path($args->{out_file})->touch;
    };
    for my $route (qw(pxf2bff pxf2jsonld)) {
        my $out = tempdir(CLEANUP => 1);
        rejects_request(sub {
            execute($route, {input => {data => $pxf}}, {native => 1, directory => $out});
        }, qr/empty structured output file .*\.json(?:ld)?>/, "$route does not offer a zero-byte file");
    }
};

done_testing;
