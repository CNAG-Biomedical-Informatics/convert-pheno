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
    my %files;
    for my $item (@{$example->{files}}) {
        $t->post_ok('/api/inputs' => $auth => form => {
            file => {filename => $item->{filename}, content => decode_base64($item->{content})},
        })->status_is(201)->json_is('/data/0/filename', $item->{filename});
        push @{$files{$item->{role}}}, $t->tx->res->json->{data}[0]{id};
    }
    my ($id, $job) = complete_job({
        conversion => 'omop2bff', input => {files => \%files},
        options => {%{$example->{options}}, test => true},
        output => {entities => [qw(individuals biosamples datasets cohorts)]},
    });
    is_deeply([sort map {$_->{id}} @{$job->{result}{artifacts}}],
        [qw(biosamples cohorts datasets individuals)], 'all four outputs are present');
    for my $entity (qw(individuals biosamples)) {
        my $fixture = $entity eq 'individuals' ? 'individuals_csv.json' : 'biosamples.json';
        $t->get_ok("/api/jobs/$id/outputs/$entity/download" => $auth)->status_is(200);
        is_deeply(decode_json($t->tx->res->body),
            decode_json(path("$Bin/../../../t/fixtures/omop/5.4/out/bff/2.3.0/$fixture")->slurp_raw),
            "uploaded OMOP tables reproduce the $entity regression fixture");
    }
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
      ->json_has('/data/audit/rows/0/lookup_query')->json_hasnt('/data/artifacts');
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

done_testing;
