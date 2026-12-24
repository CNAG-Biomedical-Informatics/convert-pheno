use strict;
use warnings;
use lib 'lib';
use Test::More;
use File::Temp qw(tempdir);
use IO::Compress::Gzip qw(gzip);
use JSON::XS qw(encode_json decode_json);
use Convert::Pheno::Audit::Conversion;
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
subtest 'unreadable previews do not invent records' => sub {
    is( preview('notes.txt', 'free text')->{text}, 'free text', 'unrecognized extension falls back to text' );
    eval { preview('table.csv.gz', 'plain text') };
    like( $@, qr/compressed preview/, 'invalid gzip is not opened as plain text' );
    ok( !exists preview('broken.json', '{"a":')->{data}, 'no data for malformed JSON' );
    ok( !exists preview('large.json', '{"id":"' . ('x' x 262144) . '"}')->{data}, 'no partial JSON record' );
    my $many = preview('many.json', qq|{"id":1}\n| x 101);
    is( scalar @{ $many->{data} }, 100, 'limit parsed records independently from raw bytes' );
    my $file = path($root,'bad.csv');
    for my $bad (
        [ '', qr/input header/ ], [ "a;b\n", qr/No complete input rows/ ],
        [ "a;b\n1;2;3\n", qr/number of columns/ ],
        [ "a;b\n1;\"unterminated\n" . ('x' x 262144), qr/No complete input rows/ ],
    ) {
        $file->spew_raw($bad->[0]);
        eval { Convert::Pheno::HTTP::Preview::_sample($file, ';') };
        like( $@, $bad->[1], 'no usable tabular sample' );
    }
    $file->spew_raw("a;b\n1;" . ('x' x (262144 - 7)) . "\n2;next\n");
    my ($bytes, $rows) = Convert::Pheno::HTTP::Preview::_sample($file, ';');
    is( length $bytes, 262144, 'a whole record at the exact byte limit is included' );
    is( $rows, 1, 'no partial second row' );
};

subtest 'worker preview and errors use the on-disk exchange without creating a run' => sub {
    my $run = sub {
        my ($sample) = @_;
        my $dir = Path::Tiny->tempdir;
        $dir->child('request.json')->spew_raw(encode_json({mappingPreview => $sample}));
        $jobs->perform("$dir");
        return decode_json($dir->child('reply.json')->slurp_raw);
    };
    my $source = path(qw(t fixtures csv in csv_data.csv))->absolute->stringify;
    my %request = (profile => 'csv', text => $mapping, source => $source, options => {separator => ','});
    for my $separator (undef, [';'], ';;') {
        my $response = $run->({ %request, options => {separator => $separator} });
        like( $response->{error}, qr/single separator/, 'invalid separator explained' );
    }
    like( $run->({%request, source => "$root/absent.csv"})->{error}, qr/source file has changed/, 'source disappeared' );
    my %redcap = (%request, profile => 'redcap', dictionary => "$root/absent.csv");
    like( $run->(\%redcap)->{error}, qr/dictionary again/, 'dictionary disappeared' );
    my $dict = path($root, 'dictionary.csv.gz');
    my $large = 'x' x (8*1024*1024+1);
    gzip \$large => "$dict" or die 'Cannot gzip sample dictionary';
    like( $run->({%redcap, dictionary => "$dict"})->{error}, qr/8 MiB/, 'limit applies after decompression' );
    my $in = path(qw(t fixtures redcap in));
    my $response = $run->({
        profile => 'redcap', text => $in->child('redcap_mapping.yaml')->slurp_utf8,
        source => $in->child('redcap_data.csv')->stringify,
        dictionary => $in->child('redcap_dictionary.csv')->stringify, reportExamples => JSON::XS::true,
    });
    is( scalar @{ $response->{data}{rowPreviews} }, 5, 'one row preview per sampled record' );
    is_deeply( $jobs->list, [], 'no run history for samples' );
};

subtest 'preview truncation is independent for checks and omissions' => sub {
    my @rows;
    for my $counts ([201, 0], [1, 201], [200, 200]) {
        my ($checks, $skips) = @$counts;
        my $report = Convert::Pheno::Audit::Conversion->new('csv2bff');
        $report->copied("field$_", 'id', 'x', 'x') for 1 .. $checks;
        $report->records("rule$_", 'diseases', 1, 0, excluded => 1) for 1 .. $skips;
        push @rows, { report => $report, examples => {}, written => 1, row => 1 + @rows };
    }
    my $samples = Convert::Pheno::HTTP::Preview::_row_previews(\@rows);
    is_deeply( [map { [scalar @{$_->{checks}}, scalar @{$_->{omissions}}, $_->{truncated} ? 1 : 0] } @$samples],
        [[200,0,1], [1,200,1], [200,200,0]], 'only mark truncation when there are more results' );
};

done_testing;
