use strict;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use JSON::XS qw(decode_json);
use List::Util qw(sum);
use Test::ConvertPheno qw(slurp_zip_member);
use Convert::Pheno::HTTP::Jobs;
my $root=tempdir(CLEANUP=>1);
my $jobs=Convert::Pheno::HTTP::Jobs->new(root=>$root,worker=>path('api/perl/worker.pl')->absolute->stringify);
END {$jobs->shutdown if $jobs}
my $source=$jobs->register_file('t/fixtures/csv/in/csv_data.csv');
my $mapping=$jobs->register_file('t/fixtures/csv/in/csv_mapping.yaml');
my $original=path('t/fixtures/csv/in/csv_mapping.yaml')->slurp_utf8;
my $copy=$jobs->save_mapping($original."\n# Reviewed copy\n");
is(path('t/fixtures/csv/in/csv_mapping.yaml')->slurp_utf8,$original,'validation never modifies source mapping');
sub complete {
    my ($request) = @_;
    my $job = $jobs->submit($request);
    my $deadline = time() + 60;
    while ($jobs->status($job->{id})->{status} =~ /queued|running/) {
        die 'Audit worker timed out' if time() > $deadline;
        $jobs->poll;
        select undef, undef, undef, .05;
    }
    return $jobs->status($job->{id});
}

my @outputs;
for my $format (qw(tsv xlsx)) {
    my $status=complete({conversion=>'csv2bff',input=>{files=>{source=>[$source->{id}],mapping=>[($format eq 'tsv' ? $mapping : $copy)->{id}]}},
        output=>{entities=>['individuals']},options=>{separator=>',',term_audit=>$format,test=>JSON::XS::true}});
    is($status->{status},'completed',"native mapping conversion with $format audit completes") or diag explain $status;
    my $review=$status->{result}{meta}{terminologyAudit};
    ok($review->{totalDecisions}>0,'review metadata contains real lookup decisions');
    is(sum(values %{$review->{counts}}),$review->{totalDecisions},'action counts cover all decisions');
    my ($file)=$jobs->artifact($status->{id},$review->{reportArtifactId});
    ok(-s $file,'downloadable full audit exists');
    if ($format eq 'xlsx') {
        like(slurp_zip_member("$file",'xl/workbook.xml'),qr/Terminology Audit/,'XLSX contains the expected worksheet');
    } else { like(path($file)->slurp_utf8,qr/review_action/,'TSV includes recommendation column') }
    my ($output)=$jobs->artifact($status->{id},'individuals');
    $outputs[$format eq 'tsv' ? 0 : 1] = decode_json(path($output)->slurp_raw);
}
is_deeply($outputs[1],$outputs[0],'reviewed mapping copy and different audit format preserve conversion results');
ok(!eval {$jobs->save_mapping("mappingVersion: [\n");1},'invalid YAML cannot become the active validated copy');

subtest 'review a value and rerun against the original input' => sub {
    # Two participants use a local code at baseline and inherit it at follow-up.
    # Put one beyond the first 100 successful lookups, and include another
    # participant with the same diagnosis in a different column.
    my $csv = path($root, 'csv_data.csv');
    my $rows = join '', (path('t/fixtures/csv/in/csv_data.csv')->lines_raw)[0..2,5..10,3..4];
    $rows =~ s/,Asthma,Hypertension,Diabetes,/,LOCAL-A,Hypertension,Diabetes,/g;
    $csv->spew_raw($rows);
    my $handle = $jobs->register_file("$csv");
    my $reference = complete({
        conversion => 'csv2bff', input => {files => {source => [$handle->{id}], mapping => [$mapping->{id}]}},
        output => {entities => ['individuals']}, options => {separator => ',', term_audit => 'xlsx', test => JSON::XS::true},
    });
    is($reference->{status}, 'completed', 'original conversion completes') or diag $reference->{message};
    is($reference->{result}{meta}{terminologyAudit}{counts}{resolve_or_accept_fallback}, 4,
       'four occurrences need review');
    my $edited = $original;
    # Override only Disease_1, not the shared diseaseCode defaults.
    $edited =~ s/sourceField: Disease_1,/sourceField: Disease_1, diseaseCode: {terms: {LOCAL-A: {id: 'NCIT:C28397', label: Asthma}}},/;
    my $revised = $jobs->save_mapping($edited);
    my $request = {
        reviewOf => $reference->{id}, conversion => 'csv2bff',
        input => {files => {source => [$handle->{id}], mapping => [$revised->{id}]}},
        output => $reference->{output}, options => $reference->{options},
    };
    my $after = complete($request);
    is($after->{status}, 'completed', 'reviewed run completes') or diag $after->{message};
    isnt($after->{id}, $reference->{id}, 'new run');
    is($after->{reviewOf}, $reference->{id}, 'keeps the reference for comparison');
    isnt($after->{directory}, $reference->{directory}, 'separate output directory');
    my $audit = $after->{result}{meta}{terminologyAudit};
    is($audit->{counts}{resolve_or_accept_fallback}, 0, 'all occurrences resolved');
    ok($audit->{truncated}, 'full audit exceeds the preview');
    is($audit->{previewRows}, $audit->{previewLimitPerAction}, 'successful preview stays bounded');
    my $decisions = $audit->{rows};
    is((scalar grep { $_->{source_field} eq 'Disease_1' && $_->{lookup_resolution} eq 'direct_term'
        && $_->{converted_term_id} eq 'NCIT:C28397' } @$decisions), 4, 'one saved term applies to four occurrences');
    ok((grep { $_->{source_field} eq 'Disease_3' && $_->{lookup_resolution} eq 'exact'
        && $_->{converted_term_id} eq 'NCIT:C28397' } @$decisions), 'another column still looks up the same value');
    ok((grep { $_->{source_field} eq 'Disease_1' && $_->{lookup_resolution} eq 'exact'
        && $_->{converted_term_id} eq 'NCIT:C2985' } @$decisions), 'other values still inherit the alias');
    my ($original_file) = $jobs->artifact($reference->{id},'individuals');
    my ($revised_file) = $jobs->artifact($after->{id},'individuals');
    is(decode_json(path($original_file)->slurp_raw)->[0]{diseases}[0]{diseaseCode}{id},
       'NCIT:NA0000', 'original output still contains the fallback');
    is_deeply(decode_json(path($revised_file)->slurp_raw)->[0]{diseases}[0]{diseaseCode},
       {id=>'NCIT:C28397',label=>'Asthma'}, 'new output contains the reviewed term');
    is_deeply($jobs->status($reference->{id}), $reference, 'original run is unchanged');
    ok(!eval { $jobs->submit({%$request, options => {}}); 1 }, 'reject changed settings');
    ok(!eval { $jobs->submit({%$request, output => {entities => ['cohorts']}}); 1 }, 'reject changed entities');
    ok(!eval { $jobs->submit({%$request, input => {data => []}}); 1 }, 'cannot bypass file checks with JSON');
    ok(!eval { $jobs->submit({%$request, reviewOf => '../other'}); 1 }, 'reference is a run ID only');
    $csv->append_raw("\n");
    my $changed = complete($request);
    is($changed->{status}, 'failed', 'same filename with changed contents does not convert');
    like($changed->{message}, qr/input changed/, 'explains the input change');
    ok(!-e $changed->{outputDirectory}, 'no files published for a changed input');
};
$jobs->shutdown;
done_testing;
