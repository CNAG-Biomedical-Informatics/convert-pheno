use strict;
use warnings;
use lib 'lib';
use Test::More;
use File::Temp qw(tempdir);
use IO::Compress::Gzip qw(gzip);
use Path::Tiny qw(path);
use Convert::Pheno::HTTP::Jobs;

my $root = tempdir(CLEANUP => 1);
my $jobs = Convert::Pheno::HTTP::Jobs->new(root => $root, worker => path('api/perl/worker.pl')->absolute->stringify);
END { $jobs->shutdown if $jobs }
sub preview {
    my ($name, $content) = @_;
    my $file = path($root, $name);
    $file->spew_raw($content);
    return $jobs->input_preview($jobs->register_file("$file")->{id});
}

my $table = "identifier\tvalue\n" . ("001\t0\n" x 50000);
my $compressed;
gzip \$table => \$compressed or die 'Cannot gzip synthetic sample';
my $sample = preview('table.tsv.gz', $compressed);
is($sample->{kind}, 'tsv', 'compressed tables retain their format');
is(length($sample->{text}), 262144, 'byte limit applies to expanded data');
like($sample->{text}, qr/^identifier\tvalue\n001\t0\n/, 'leading zeroes retained');
ok($sample->{truncated}, 'incomplete sample marked');
is(preview('package.zip', 'binary')->{kind}, 'zip', 'archives are not displayed as text');
my $array = '[{"id":"one"}, {"id":"two"}, {"text":"' . ('z' x 300000) . '"}]';
is_deeply(preview('long.json', $array)->{data}, [{id=>'one'}, {id=>'two'}], 'long arrays expose only complete records');
my $stream = qq|{"id":1}\n{"id":2}\n|;
is_deeply(preview('stream.json', $stream)->{data}, [{id=>1}, {id=>2}], 'JSON stream can be previewed');
ok(!preview('small.json', '{}')->{truncated}, 'short preview is complete');

my $mapping = path(qw(t fixtures csv in csv_mapping.yaml))->slurp_utf8;
my ($header) = path(qw(t fixtures csv in csv_data.csv))->lines_utf8({chomp => 1});
my @headers = split /,/, $header;
ok($jobs->save_mapping($mapping)->{id}, 'schema-only validation still works before choosing a source');
ok($jobs->save_mapping($mapping, 'csv', \@headers)->{id}, 'valid CSV columns checked by the conversion compiler');
eval { $jobs->save_mapping($mapping, 'csv', [grep { $_ ne 'PatientId' } @headers]) };
like($@, qr/columns not present.*PatientId/, 'required source column identified');
eval { $jobs->save_mapping($mapping, 'redcap', \@headers) };
like($@, qr/profile mismatch/, 'incorrect profile rejected');
eval { $jobs->save_mapping($mapping, 'csv', [{}]) };
like($@, qr/source column names/, 'malformed header list rejected');

subtest 'count complete CSV records, not lines' => sub {
    my $file = path($root,'multiline.csv');
    my $csv = qq{id,note\r\n001,"one,\ntwo"\r\n} . ("002,0\r\n" x 4);
    $file->spew_raw($csv . "006,not included\n");
    my ($bytes,$rows) = Convert::Pheno::HTTP::Preview::_sample($file, ',');
    is($rows,5,'five complete rows');
    is($bytes,$csv,'quoted newlines, separators, line endings and zeroes preserved');
    $file->spew_raw("id,notes\n1,complete\n2," . ('x' x 300000));
    ($bytes,$rows) = Convert::Pheno::HTTP::Preview::_sample($file, ',');
    is($bytes, "id,notes\n1,complete\n", 'partial final record excluded');
    $file->spew_raw(qq{id,notes\n1,complete\n2,"missing closing quote});
    eval { Convert::Pheno::HTTP::Preview::_sample($file, ',') };
    like($@, qr/CSV quoting/, 'a malformed final row is not silently discarded');
    $file->spew_raw("id,notes\n1,complete");
    ($bytes,$rows) = Convert::Pheno::HTTP::Preview::_sample($file, ',');
    is($rows, 1, 'a complete last record does not need a trailing newline');
};

subtest 'temporary REDCap worker uses the dictionary and the real lookup' => sub {
    my $in = path(qw(t fixtures redcap in));
    my $request = {
        profile=>'redcap', options=>{separator=>';'},
        source=>$jobs->register_file($in->child('redcap_data.csv')->stringify)->{id},
        text=>$in->child('redcap_mapping.yaml')->slurp_utf8,
    };
    eval { $jobs->preview_mapping($request, sub {}) };
    like($@,qr/REDCap dictionary/, 'dictionary required even for a sample');
    $request->{dictionary} = $jobs->register_file($in->child('redcap_dictionary.csv')->stringify)->{id};
    my $reply;
    $jobs->preview_mapping($request, sub {$reply = shift});
    my $deadline = time + 35;
    while (!$reply && time < $deadline) {
        $jobs->poll;
        select undef, undef, undef, .05 unless $reply;
    }
    ok($reply && $reply->{data}, 'preview returned') or diag($reply->{error} || 'no reply');
    my $data = $reply->{data};
    is($data->{inputRows}, 5, 'five REDCap records tested');
    ok(!$data->{truncated}, 'the five REDCap snapshots fit in the preview');
    is(scalar @{$data->{individuals}}, 5, 'one snapshot per sampled REDCap row');
    my ($diagnosis) = grep { $_->{source_field} eq 'diagnosis' } @{$data->{audit}{rows}};
    is($diagnosis->{source_label}, "Crohn's Disease (CD)", 'dictionary label recorded');
    is($diagnosis->{lookup_query}, 'Crohn Disease', 'alias used as query');
    is($diagnosis->{converted_term_id}, 'NCIT:C2965', 'actual database match');
    is_deeply($jobs->list, [], 'sample never becomes a run');
    is(scalar(grep { /^sample-/ } map { $_->basename } path($root)->children), 0, 'sample workspace removed');
};
done_testing;
