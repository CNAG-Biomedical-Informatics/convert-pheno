use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use Path::Tiny qw(path);
use JSON::XS qw(encode_json);
use Convert::Pheno::HTTP::Jobs;

my $root = abs_path(tempdir(CLEANUP => 1));
my $external = path(abs_path(tempdir(CLEANUP => 1)));
my $jobs = Convert::Pheno::HTTP::Jobs->new(root => $root, worker => 'api/perl/worker.pl');
sub fixture {
    my ($digit, $custom, $state) = @_;
    my $id = $digit x 40;
    my $dir = path($root, $id); $dir->mkpath;
    my $out = $custom ? $external->child("convert-pheno-$id") : $dir->child('outputs');
    $out->mkpath;
    $out->child('individuals.json')->spew_raw('[]');
    my $status = {id => $id, created => 1, status => $state || 'completed', directory => "$out", outputDirectory => "$out",
        result => {artifacts => [{filename => 'individuals.json'}]}};
    $dir->child('status.json')->spew_raw(encode_json($status));
    return ($id, $dir, $out, $status);
}
my ($id, $dir, $out) = fixture('a');
$jobs->delete_files($id);
ok(!-e $dir, 'disk deletion removes internal run folder and default outputs');
is(scalar @{$jobs->list}, 0, 'disk deletion also removes history');
($id, $dir, $out) = fixture('b', 1);
$external->child('source.csv')->spew_raw('preserve');
$jobs->delete_files($id);
ok(!-e $out && !-e $dir, 'custom output subfolder and internal state are removed');
is($external->child('source.csv')->slurp_raw, 'preserve', 'custom output parent and unrelated source are retained');
($id, $dir, $out) = fixture('c');
$out->child('my-notes.txt')->spew_raw('preserve');
ok(!eval { $jobs->delete_files($id); 1 }, 'unexpected output files block deletion');
ok(-f $out->child('individuals.json'), 'preflight failure preserves original output');
($id, $dir, $out) = fixture('d', 0, 'running');
ok(!eval { $jobs->delete_files($id); 1 }, 'running jobs cannot be deleted');
ok(-d $out, 'active output folder remains');
my ($other, $otherdir, undef, $status) = fixture('e');
$status->{directory} = "$external"; $status->{outputDirectory} = "$external";
$otherdir->child('status.json')->spew_raw(encode_json($status));
ok(!eval { $jobs->delete_files($other); 1 }, 'arbitrary output parent cannot be deleted');
($id, $dir, $out) = fixture('f');
path($root, 'd' x 40, 'request.json')->spew_raw(encode_json({files => {source => [{path => "@{[$out->child('individuals.json')]}"}]}}));
ok(!eval { $jobs->delete_files($id); 1 }, 'active consumer blocks deletion of its input');
like($@, qr/Another active run/, 'dependency refusal explains why');
ok(-f $out->child('individuals.json'), 'dependent source is intact');
path($root, 'd' x 40, 'request.json')->spew_raw(encode_json({files => {source => [{path => "$out"}]}}));
eval { $jobs->delete_files($id) };
like($@, qr/Another active run/, 'a folder selected as a table package also blocks deletion');
my ($visible) = fixture('1');
my ($hidden, $hiddendir) = fixture('2');
$jobs->delete_history($hidden);
my $bulk = $jobs->delete_all(1);
is_deeply([sort @{$bulk->{deleted}}], [sort($visible,$hidden)], 'bulk disk deletion includes previously hidden runs');
ok(!-e $hiddendir, 'hidden run files are removed');
is_deeply($bulk->{skipped}, ['d' x 40], 'bulk deletion skips active run');
is(scalar @{$bulk->{failed}}, 3, 'bulk deletion reports unsafe folders and dependent inputs');
ok(-f $out->child('individuals.json'), 'bulk deletion preserves active input');
$bulk = $jobs->delete_all(0);
is(scalar @{$bulk->{deleted}}, 3, 'bulk history deletion hides remaining finished runs');
is(scalar @{$jobs->list}, 1, 'active run remains visible');
subtest 'preflight the entire deletion before removing any file' => sub {
    my ($run, $folder, $output, $state) = fixture('3');
    my $target = $output->child('individuals.json');
    my $manifest = $folder->child('status.json');
    for my $bad ( undef, '.', '..', 'a/b', 'a\b' ) {
        $state->{result}{artifacts}[0]{filename} = $bad;
        $manifest->spew_raw(encode_json($state));
        eval { $jobs->delete_files($run) };
        like( $@, qr/Invalid output filename/, 'invalid recorded filename stops deletion' );
    }
    $state->{result}{artifacts}[0]{filename} = 'individuals.json';
    $state->{outputDirectory} = "$external";
    $manifest->spew_raw(encode_json($state));
    eval { $jobs->delete_files($run) };
    like( $@, qr/not owned/, 'planned and published directories disagree' );
    $state->{outputDirectory} = "$output";
    $manifest->spew_raw(encode_json($state));
    $folder->child('notes.txt')->spew_raw('not a run file');
    eval { $jobs->delete_files($run) };
    like( $@, qr/Run folder contains unrecognized/, 'unexpected file in the run folder' );
    ok( -f $target, 'all failures leave the original output intact' );
    $folder->child('notes.txt')->remove;
    $target->remove;
    $target->mkpath;
    eval { $jobs->delete_files($run) };
    like( $@, qr/unrecognized files/, 'a directory replaced an output file' );
    $target->remove_tree;
    delete $state->{directory};
    $state->{status} = 'interrupted';
    $manifest->spew_raw(encode_json($state));
    eval { $jobs->delete_files($run) };
    like( $@, qr/unpublished outputs/, 'do not recursively delete uncertain outputs after an interruption' );
    $output->remove_tree;
    ok( $jobs->delete_files($run), 'a run with no outputs can be removed' );
};

subtest 'custom exports cannot claim a second output directory' => sub {
    my ($run, $folder, $output) = fixture('4', 1);
    my $other = $folder->child('outputs');
    $other->mkpath;
    my $note = $other->child('notes.txt');
    $note->spew_raw('preserve');
    eval { $jobs->delete_files($run) };
    like($@, qr/unpublished outputs/, 'only one directory belongs to a run');
    ok(-f $note && -f $output->child('individuals.json'), 'no files removed on refusal');
    $other->remove_tree;
    $output->remove_tree;
    ok($jobs->delete_files($run), 'history can be removed after the output was moved');
};

subtest 'unknown or incomplete runs have no files to open' => sub {
    my $incomplete = '6' x 40;
    path($root, $incomplete)->mkpath;
    for my $missing (undef, {}, 'none', '5' x 40, $incomplete) {
        eval { $jobs->status($missing) };
        like($@, qr/Unknown run/, 'requires a valid ID and a complete manifest');
    }
};

subtest 'unpublished and changed outputs cannot be mistaken for completed results' => sub {
    my ($id, $dir, $out, $state) = fixture('5', 1);
    my $target = $out->child('individuals.json');
    $state->{result}{artifacts} = [{id => 'people', filename => 'individuals.json', bytes => 2, kind => 'json'}];
    my $manifest = $dir->child('status.json');
    $manifest->spew_raw(encode_json($state));
    my $journal = $dir->child('publication.json');
    $journal->touch;
    eval { $jobs->delete_history($id) };
    like($@, qr/wait for it to stop/, 'publication is still in progress');
    eval { $jobs->artifact($id, 'people') };
    like($@, qr/no completed outputs/, 'unpublished output is unavailable');
    $journal->remove;
    eval { $jobs->artifact($id, 'missing') };
    like($@, qr/Unknown output file/);
    $target->spew_raw('[{}]');
    eval { $jobs->artifact($id, 'people') };
    like($@, qr/missing or changed/);
    $target->remove;
    eval { $jobs->artifact($id, 'people') };
    like($@, qr/missing or changed/);
    $out->remove_tree;
    $out->spew_raw('a file replaced the folder');
    eval { $jobs->delete_files($id) };
    like($@, qr/not owned/);
    $out->remove;
    delete @$state{qw(directory result)};
    $state->{status} = 'failed';
    $manifest->spew_raw(encode_json($state));
    ok($jobs->delete_history($id), 'failed run has no result metadata to clear');
};

subtest 'linked files and folders are not owned by the run' => sub {
    my ($id, $dir, $out, $state) = fixture('7', 1);
    my $unrelated = $external->child('source.csv');
    my $target = $out->child('individuals.json');
    $target->remove;
    plan skip_all => 'creating symlinks is not available'
        unless eval { symlink "$unrelated", "$target" };
    eval { $jobs->delete_files($id) };
    like($@, qr/unrecognized files/, 'output name replaced with a link');
    unlink $target or die $!;
    my $request = $dir->child('request.json');
    symlink "$unrelated", "$request" or die $!;
    eval { $jobs->delete_files($id) };
    like($@, qr/Run folder contains unrecognized/, 'unexpected request link');
    unlink $request or die $!;
    my $status = $dir->child('status.json');
    my $copy = $external->child('state.json');
    rename $status, $copy or die $!;
    symlink "$copy", "$status" or die $!;
    eval { $jobs->delete_history($id) };
    like($@, qr/Unknown run/, 'linked status is not a run');
    ok(!grep({ $_->{id} eq $id } @{$jobs->list}), 'linked status omitted from run list');
    unlink $status or die $!;
    rename $copy, $status or die $!;
    my $alias = '8' x 40;
    my $alias_dir = path($root, $alias);
    if (eval { symlink "$dir", "$alias_dir" }) {
        eval { $jobs->delete_files($alias) };
        like($@, qr/Unknown run/, 'a linked run cannot delete the original');
        is(scalar(grep { $_->{id} eq $id } @{$jobs->list}), 1, 'linked folder does not duplicate a run');
        unlink $alias_dir or die $!;
    }
    is($unrelated->slurp_raw, 'preserve', 'target untouched');
};

subtest 'a redirected export location does not belong to the run' => sub {
    my ($id, $dir, $out, $state) = fixture('9', 1);
    my $parent = path($root, 'export');
    plan skip_all => 'directory symlinks unavailable' unless eval { symlink "$external", "$parent" };
    my $original = $parent->child($out->basename);
    $state->{directory} = $state->{outputDirectory} = "$original";
    $dir->child('status.json')->spew_raw(encode_json($state));
    eval { $jobs->delete_files($id) };
    like($@, qr/not owned/, 'a link in the path is not a published location');
    ok(-f $out->child('individuals.json'), 'the other directory is untouched');
    unlink $parent or die $!;
};

$jobs->shutdown;
done_testing;
