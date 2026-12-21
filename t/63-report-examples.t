use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use JSON::XS qw(decode_json);
use Path::Tiny qw(path);
use Test::ConvertPheno qw(load_json_file test_ohdsi_db_dir);
use Convert::Pheno::HTTP::Jobs;
use Convert::Pheno::HTTP::Service qw(execute);

local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = test_ohdsi_db_dir();
my $dir = tempdir(CLEANUP => 1);
my $jobs = Convert::Pheno::HTTP::Jobs->new(
    root => $dir, worker => path('api/perl/worker.pl')->absolute->stringify );
END { $jobs->shutdown if $jobs }

sub completed_run {
    my $job = $jobs->submit(shift);
    my $deadline = time + 60;
    while (time < $deadline) {
        $jobs->poll;
        my $status = $jobs->status($job->{id});
        return $status if $status->{status} eq 'completed';
        die $status->{message} if $status->{status} eq 'failed';
        select undef, undef, undef, .05;
    }
    die 'Report worker timed out';
}

my $data = {
    patient => { id => 'synthetic-01' },
    compositions => [ map { load_json_file("t/fixtures/openehr/in/$_.json") }
        qw(gecco_personendaten ips_canonical laboratory_report compo_corona) ],
};
my $request = { conversion => 'openehr2omop', input => {data => $data},
    options => { test => JSON::XS::true, conversion_report => JSON::XS::true, term_audit => 'tsv' } };
ok(!eval { $jobs->submit({%$request, reportExamples => 'false'}); 1 }, 'a string cannot grant permission');
my $plain = completed_run($request);
my $run = completed_run({%$request, reportExamples => JSON::XS::true});
my $meta = $run->{result}{meta};
my $baseline = $plain->{result}{meta};
ok(!exists $baseline->{reportExamples}, 'field examples require opt-in');
is_deeply($meta->{reportDetails}, $baseline->{reportDetails}, 'the audit can be reviewed without field examples');
is_deeply($meta->{conversionReport}, $baseline->{conversionReport}, 'same counts with and without examples');
my %checks;
for my $stage (@{$meta->{conversionReport}{stages}}) {
    for my $i (0 .. $#{$stage->{checks}}) {
        my $check = $stage->{checks}[$i];
        $checks{$stage->{stage}}{$check->{source}} = $i;
    }
}
my $first = $meta->{reportExamples}{openehr2bff};
my $second = $meta->{reportExamples}{bff2omop};
is($first->{$checks{openehr2bff}{'Symptom presence'}}{output}, 'false', 'false is a value');
is_deeply($second->{$checks{bff2omop}{'measurements.timeObserved.timestamp'}},
    {input => '2014-02-05T12:54:54', output => '2014-02-05'}, 'real timestamp and transformed value');
is_deeply($second->{$checks{bff2omop}{'diseases.ageOfOnset'}},
    {input => undef, output => '1900-01-01'}, 'distinguishes absent input from a defaulted date');
is_deeply([keys %{$meta->{reportDetails}}], ['bff2omop'], 'only the step that wrote the audit has links');
my $links = $meta->{reportDetails}{bff2omop};
my $disease = $links->{$checks{bff2omop}{'diseases.diseaseCode'}};
is($disease->{conceptId}, 0, 'unresolved concept displays the actual zero');
is(scalar @{$disease->{decisions}}, 3, 'all three occurrences in the audit preview are linked');
my $gender = $links->{$checks{bff2omop}{sex}};
is($gender->{conceptId}, 8507, 'numeric OMOP ID, not the vocabulary code');
is($meta->{terminologyAudit}{rows}[$gender->{decisions}[0]]{source_value}, 'NCIT:C20197',
    'correct decision after sorting the audit by action');

my ($report) = $jobs->artifact($run->{id}, 'conversion-report');
is_deeply(decode_json(path($report)->slurp_raw), $meta->{conversionReport}, 'only the aggregate report is exported');
for my $file (@{$run->{result}{artifacts}}) {
    my $name = $file->{filename};
    is(path($run->{directory}, $name)->slurp_raw, path($plain->{directory}, $name)->slurp_raw,
        "$name unchanged by preview");
}
my ($listed) = grep { $_->{id} eq $run->{id} } @{$jobs->list};
ok($listed->{result}{meta}{hasReportExamples} && !exists $listed->{result}{meta}{reportExamples},
    'polling returns availability, not examples');
$jobs->delete_history($run->{id});
ok(!exists $jobs->status($run->{id})->{result}{meta}{reportExamples}, 'removing history also removes examples');

subtest 'unmatched people are not blank person IDs' => sub {
    my $tables = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
    $tables->{DRUG_EXPOSURE} = [
        map { +{drug_exposure_id => $_, person_id => $_ == 3 ? '' : '00099'} } 1 .. 3
    ];
    my $output = tempdir(CLEANUP => 1);
    my $result = execute('omop2bff', {
        input => {data => $tables}, output => {entities => ['individuals']},
        options => {test => JSON::XS::true, stream => JSON::XS::false, conversion_report => JSON::XS::true},
    }, {native => 1, directory => $output, report_examples => 1});
    my $checks = $result->{meta}{conversionReport}{stages}[0]{checks};
    my %index = map { $checks->[$_]{reason} => $_ }
        grep { $checks->[$_]{source} eq 'DRUG_EXPOSURE.person_id' } 0 .. $#$checks;
    my $missing = $index{'No matching PERSON row'};
    my $blank = $index{'Missing or empty person ID'};
    is($checks->[$missing]{count}, 2, 'two drug exposures without a corresponding PERSON');
    is($checks->[$blank]{count}, 1, 'one drug exposure with no ID');
    is_deeply($result->{meta}{reportExamples}{omop2bff}{$missing},
        {input => '00099', output => undef}, 'shows the unmatched ID without coercing it to a number');
    unlike(path($output, 'conversion-report.json')->slurp_raw, qr/00099/, 'no ID in the saved report');
};

done_testing;
