#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use MIME::Base64 qw(decode_base64);
use Mojo::JSON qw(decode_json true);
use Path::Tiny qw(path);
use Test::Mojo;
use Test::More;
use Text::CSV_XS qw(csv);

local $ENV{CONVERT_PHENO_API_TOKEN} = 'test-api-token-' x 3;
local $ENV{CONVERT_PHENO_STATE_DIR} = tempdir(CLEANUP => 1);
local $ENV{CONVERT_PHENO_JOB_LIMIT} = 4;
require "$Bin/../main.pl";
my $t = Test::Mojo->new(main::app());
my $auth = {Authorization => 'Bearer ' . $ENV{CONVERT_PHENO_API_TOKEN}};

{
    local $ENV{CONVERT_PHENO_API_ORIGINS} = 'http://127.0.0.1:1430';
    my $origin = 'http://127.0.0.1:1430';
    for my $route ('/api/jobs', '/api/jobs/example', '/api/jobs/example/files') {
        $t->options_ok($route => {
            Origin => $origin,
            'Access-Control-Request-Method' => 'DELETE',
            'Access-Control-Request-Headers' => 'authorization',
        })->status_is(204)
          ->header_is('Access-Control-Allow-Origin', $origin)
          ->header_like('Access-Control-Allow-Methods', qr/\bDELETE\b/)
          ->header_like('Access-Control-Allow-Headers', qr/\bAuthorization\b/);
    }
    $t->delete_ok('/api/jobs/example' => {Origin => $origin})->status_is(401);
    $t->options_ok('/api/jobs' => {
        Origin => 'https://untrusted.example',
        'Access-Control-Request-Method' => 'DELETE',
    })->status_is(403);
}

$t->get_ok('/api/jobs/settings')->status_is(401);
$t->get_ok('/api/jobs/settings' => $auth)->status_is(200)
  ->json_is('/data/maxConcurrentJobs', 1);
$t->post_ok('/api/jobs/settings' => $auth => json => {maxConcurrentJobs => 4})
  ->status_is(200)->json_is('/data/maxConcurrentJobs', 4);
$t->post_ok('/api/jobs/settings' => $auth => json => {maxConcurrentJobs => 0})
  ->status_is(422);
$t->get_ok('/api/jobs/settings' => $auth)->status_is(200)
  ->json_is('/data/maxConcurrentJobs', 4);
$t->post_ok('/api/jobs/settings' => $auth => json => {maxConcurrentJobs => 1})
  ->status_is(200);

$t->get_ok('/api/health')->status_is(401);
$t->get_ok('/api/health' => $auth)->status_is(200)->json_is('/ok', true);
$t->get_ok('/api/conversions' => $auth)->status_is(200);
ok(grep($_->{id} eq 'pxf2bff', @{$t->tx->res->json->{data}}), 'catalog includes fixture route');

subtest 'read-only terminology inspection' => sub {
    my $url = '/api/ontology/search';
    my $request = {database => 'ncit', column => 'label', query => 'asthma'};
    $t->post_ok($url => json => $request)->status_is(401);
    $t->post_ok($url => $auth => json => $request)->status_is(200)
      ->json_is('/data/rows/0/label', 'Asthma')->json_is('/data/rows/0/id', 'C28397');
    $t->post_ok($url => $auth => json => {database => 'hpo', column => 'id', query => '0001250'})
      ->status_is(200)->json_is('/data/rows/0/id', '0001250')->json_is('/data/rows/0/label', 'Seizure');
    $t->post_ok($url => $auth => json => {%$request, query => 'A'})->status_is(200)
      ->json_is('/data/truncated', true);
    is(scalar @{$t->tx->res->json->{data}{rows}}, 25, 'search results are bounded');
    for my $literal ('A%sthma', 'A_thma', q{a' OR 1 = 1}) {
        $t->post_ok($url => $auth => json => {%$request, query => $literal})
          ->status_is(200)->json_is('/data/rows', []);
    }
    for my $invalid ({database=>'../other'}, {column=>'concept_id'}, {column=>'x'}, {query=>[]}, {query=>' '}, {query=>'x' x 257}) {
        $t->post_ok($url => $auth => json => {%$request, %$invalid})->status_is(422);
    }
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = tempdir(CLEANUP => 1);
    $t->post_ok($url => $auth => json => {database=>'ohdsi',column=>'concept_id',query=>'no'})->status_is(422);
    $t->post_ok($url => $auth => json => {database=>'ohdsi',column=>'concept_id',query=>'123'})->status_is(503);
};

sub complete_job {
    my ($request) = @_;
    $t->post_ok('/api/jobs' => $auth => json => $request)->status_is(202);
    my $id = $t->tx->res->json->{data}{id};
    BAIL_OUT('Submission did not return a job ID') unless $id;
    my $deadline = time + 30;
    my $job;
    while (time < $deadline) {
        my $response = $t->ua->get("/api/jobs/$id" => $auth)->result;
        $job = $response->json->{data};
        last if $job && $job->{status} !~ /\A(?:queued|running)\z/;
        select undef, undef, undef, .05;
    }
    is($job->{status}, 'completed', 'HTTP job completes a real fixture conversion')
      or diag explain $job;
    return ($id, $job);
}

my $pxf = decode_json(path("$Bin/../../../t/fixtures/pxf/2.0.0/in/pxf.json")->slurp_raw);
my ($id, $job) = complete_job({
    conversion => 'pxf2bff', input => {data => $pxf},
    output => {entities => ['individuals', 'biosamples']}, options => {test => true},
});
is_deeply([sort map {$_->{filename}} @{$job->{result}{artifacts}}],
    ['biosamples.json', 'individuals.json'], 'both entity outputs are retained');
$t->get_ok("/api/jobs/$id/outputs/individuals/preview" => $auth)->status_is(200)
  ->json_has('/data/data');
$t->get_ok("/api/jobs/$id/outputs/individuals/download" => $auth)->status_is(200);
my $download = decode_json($t->tx->res->body);
ok(ref($download) eq 'ARRAY' && @$download, 'download contains converted individuals');

subtest 'Desktop OMOP example converts all four Beacon entities' => sub {
    $t->get_ok('/examples/omop?transport=auto' => $auth)->status_is(200)
      ->json_is('/data/transport', 'multipart');
    my $example = $t->tx->res->json->{data};
    my (%files, %expected);
    for my $item (@{$example->{files}}) {
        my $content = decode_base64($item->{content});
        if ($item->{filename} eq 'DRUG_EXPOSURE.csv') {
            my $rows = csv(in => \$content, headers => 'auto', sep_char => $example->{options}{separator});
            %expected = map { $_->{drug_exposure_id} => [@{$_}{qw(person_id visit_occurrence_id)}] } @$rows;
        }
        $t->post_ok('/api/inputs' => $auth => form => {
            file => {filename => $item->{filename}, content => $content},
        })->status_is(201)->json_is('/data/0/filename', $item->{filename});
        push @{$files{$item->{role}}}, $t->tx->res->json->{data}[0]{id};
    }
    my ($id, $job) = complete_job({
        conversion => 'omop2bff', input => {files => \%files},
        options => {%{$example->{options}}, test => true, conversion_report => true},
        output => {entities => [qw(individuals biosamples datasets cohorts)]},
    });
    is_deeply([sort map {$_->{id}} @{$job->{result}{artifacts}}],
        [qw(biosamples cohorts conversion-report datasets individuals)], 'all four outputs and report are present');
    $t->get_ok("/api/jobs/$id/outputs/biosamples/download" => $auth)->status_is(200);
    is_deeply(decode_json($t->tx->res->body),
        decode_json(path("$Bin/../../../t/fixtures/omop/5.4/out/bff/2.3.0/biosamples.json")->slurp_raw),
        'both specimens still reproduce the biosample fixture');

    $t->get_ok("/api/jobs/$id/outputs/individuals/download" => $auth)->status_is(200);
    my $people = decode_json($t->tx->res->body);
    is(scalar @$people, 151, '150 people with visits and one with specimens');
    my (%actual, %visits);
    for my $person (@$people) {
        for my $treatment (@{$person->{treatments} || []}) {
            my $drug = $treatment->{_info}{DRUG_EXPOSURE}{OMOP_columns};
            my $visit = $treatment->{_visit}{occurrence_id};
            $actual{$drug->{drug_exposure_id}} = [$person->{id}, $visit];
            $visits{$visit}++ if defined $visit;
        }
    }
    is(scalar keys %visits, 150, 'shared visits keep the same ID');
    is_deeply(\%actual, \%expected, 'each treatment retains its original person and visit');
    my $checks = $job->{result}{meta}{conversionReport}{stages}[0]{checks};
    is_deeply([map { [$_->{status}, $_->{count}] }
        grep { $_->{source} eq 'DRUG_EXPOSURE.visit_occurrence_id' } @$checks],
        [['linked', 165]], 'the report has no missing visit references');
};

$t->post_ok('/api/inputs' => $auth => form => {
    source => {file => "$Bin/../../../t/fixtures/csv/in/csv_data.csv"},
    mapping => {file => "$Bin/../../../t/fixtures/csv/in/csv_mapping.yaml"},
})->status_is(201);
my %handles = map {$_->{filename} => $_->{id}} @{$t->tx->res->json->{data}};
my ($source) = map {$handles{$_}} grep {/csv_data\.csv\z/} keys %handles;
my ($mapping) = map {$handles{$_}} grep {/csv_mapping\.yaml\z/} keys %handles;
ok($source && $mapping, 'uploads return handles for both input roles');
subtest 'test a draft with uploaded source data only' => sub {
    my $url = '/api/mappings/preview';
    my $draft = {profile=>'csv', source=>$source, options=>{separator=>','},
        text=>path("$Bin/../../../t/fixtures/csv/in/csv_mapping.yaml")->slurp_utf8};
    $t->post_ok($url => json => $draft)->status_is(401);
    $t->post_ok($url => $auth => json => {%$draft, source=>'/tmp/table.csv'})->status_is(422);
    $t->post_ok($url => $auth => json => {%$draft, destination=>'ignored'})->status_is(422);
    $t->post_ok($url => $auth => json => $draft)->status_is(200);
    diag $t->tx->res->json->{error}{message} if $t->tx->res->code != 200;
    $t->json_is('/data/inputRows', 5)->json_has('/data/individuals/0/id')
      ->json_has('/data/audit/rows/0/lookup_query')->json_hasnt('/data/artifacts')->json_hasnt('/data/rowPreviews');
    my $people = $t->tx->res->json->{data}{individuals};
    $t->post_ok($url => $auth => json => {%$draft, reportExamples=>'yes'})->status_is(422);
    $t->post_ok($url => $auth => json => {%$draft, reportExamples=>true})->status_is(200)
      ->json_is('/data/rowPreviews/0/row',1)->json_is('/data/rowPreviews/4/individualIndex',4)
      ->json_has('/data/rowPreviews/0/checks/0/example');
    my $traced = $t->tx->res->json->{data}{individuals};
    # Each invocation generates its own run ID.
    delete $_->{info}{convertPheno}{id} for (@$people, @$traced);
    is_deeply($traced, $people, 'field previews do not change output');
    $t->post_ok($url => $auth => json => {%$draft, text=>'mappingVersion: ['})
      ->status_is(422)->json_is('/error/code','sample_error');
};
my ($csv_id, $csv_job) = complete_job({
    conversion => 'csv2bff', input => {files => {source => [$source], mapping => [$mapping]}},
    output => {entities => ['individuals']},
    options => {separator => ',', term_audit => 'xlsx', test => true},
});
ok($csv_job->{result}{meta}{terminologyAudit}, 'audit summary accompanies completed job');
$t->get_ok("/api/jobs/$csv_id/outputs/term-audit/download" => $auth)->status_is(200);
is(substr($t->tx->res->body, 0, 2), 'PK', 'Excel audit downloads as a binary workbook');

$t->post_ok('/api/jobs' => $auth => json => {conversion => 'not-a-route', input => {data => {}}})
  ->status_is(422)->json_is('/error/code', 'invalid_request');
$t->post_ok('/api/jobs' => $auth => json => {conversion => 'pxf2bff', input => {files => {source => ['/tmp/input.json']}}})
  ->status_is(422)->json_is('/error/code', 'invalid_request');
$t->post_ok('/api/inputs/local' => $auth => json => {paths => ['/tmp/input.json']})
  ->status_is(403);

{
    local $ENV{CONVERT_PHENO_LOCAL_TOKEN} = 'test-local-token';
    my $local = {%$auth, 'X-Convert-Pheno-Local' => $ENV{CONVERT_PHENO_LOCAL_TOKEN}};
    $t->post_ok('/api/shutdown?ifIdle=1' => $auth)->status_is(403);
    {
        no warnings qw(once redefine);
        local *Convert::Pheno::HTTP::Jobs::shutdown_if_idle = sub { 0 };
        $t->post_ok('/api/shutdown?ifIdle=1' => $local)
          ->status_is(409)->json_is('/error/code', 'engine_busy');
    }
    $t->get_ok('/api/health' => $auth)->status_is(200);
    # A worker may have published the CSV result just before its final poll.
    my $deadline = time + 10;
    my $response;
    do {
        $response = $t->ua->post('/api/shutdown?ifIdle=1' => $local)->result;
        last if $response->code != 409;
        select undef, undef, undef, .05;
    } while (time < $deadline);
    is($response->code, 200, 'the local updater can stop an idle engine');
}

done_testing;
