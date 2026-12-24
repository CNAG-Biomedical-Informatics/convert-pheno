use strict;
use warnings;
use lib qw(./lib ../lib t/lib);

use File::Spec::Functions qw(catfile);
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Test::Exception;
use Test::More;
use Test::ConvertPheno qw(run_command_capture);

use Convert::Pheno::IO::Atomic qw(
  commit_staged_path
  create_staged_path
  discard_staged_path
  write_atomically
);
use Convert::Pheno::Emit::OMOP qw(
  omop_stream_targets_open omop_stream_targets_write omop_stream_targets_finalize
  omop_stream_person_written
);

my $tmpdir = tempdir( CLEANUP => 1 );
my $target = catfile( $tmpdir, 'individuals.json' );
path($target)->spew_raw("old output\n");

throws_ok(
    sub { create_staged_path() },
    qr/Atomic output target is required/,
    'staging requires an output target',
);
throws_ok(
    sub { write_atomically( $target, 'not-a-writer' ) },
    qr/Atomic output writer must be a code reference/,
    'atomic writes require a writer callback',
);
throws_ok(
    sub { commit_staged_path( catfile( $tmpdir, 'missing.json' ), $target ) },
    qr/Staged output file is missing/,
    'committing requires an existing staged file',
);
ok( discard_staged_path(), 'discarding an absent staged path is harmless' );
throws_ok { create_staged_path('') } qr/target is required/, 'an empty destination is not a file';
throws_ok { commit_staged_path(undef, $target) } qr/Staged output file is missing/, 'no stage to publish';
ok(discard_staged_path(catfile($tmpdir, 'absent')), 'cleanup is idempotent');
throws_ok { discard_staged_path($tmpdir) } qr/Could not remove staged output/, 'refuses a directory';
ok(-d $tmpdir, 'existing directory survives failed cleanup');

throws_ok(
    sub {
        write_atomically(
            $target,
            sub {
                my ($staged) = @_;
                path($staged)->spew_raw("partial output\n");
                die "conversion failed\n";
            }
        );
    },
    qr/conversion failed/,
    'atomic writer preserves conversion failures'
);
is( path($target)->slurp_raw, "old output\n", 'failed writes preserve existing output' );

chmod 0640, $target or die "Could not set test output permissions: $!";
write_atomically(
    $target,
    sub {
        my ($staged) = @_;
        path($staged)->spew_raw("new output\n");
    }
);
is( path($target)->slurp_raw, "new output\n", 'successful writes replace existing output' );
SKIP: {
    skip 'Windows does not expose POSIX permission bits consistently', 1
      if $^O eq 'MSWin32';
    is( ( stat $target )[2] & 07777, 0640, 'successful replacement preserves existing permissions' );
}

my $staged = create_staged_path( catfile( $tmpdir, 'blocked.json' ) );
path($staged)->spew_raw("staged output\n");
throws_ok(
    sub { commit_staged_path( $staged, $tmpdir ) },
    qr/Could not replace output/,
    'a failed portable rename reports the target error',
);
ok( -f $staged, 'a failed direct commit leaves the staged file recoverable' );
ok( discard_staged_path($staged), 'the caller can discard a failed staged commit' );

throws_ok(
    sub {
        write_atomically(
            $tmpdir,
            sub {
                my ($temporary) = @_;
                path($temporary)->spew_raw("cannot replace a directory\n");
            }
        );
    },
    qr/Could not replace output/,
    'write_atomically propagates commit failures',
);

subtest 'portable rollback when a destination must be moved aside' => sub {
    my $dir = path(tempdir(CLEANUP => 1));
    my $out = $dir->child('result.csv');
    my $new = $dir->child('staged.csv');
    $out->spew_raw("original\n");
    throws_ok { Convert::Pheno::IO::Atomic::_replace_with_backup("$new", "$out") }
        qr/Could not replace output/, 'staged file disappeared during replacement';
    is($out->slurp_raw, "original\n", 'the previous file was put back');
    $new->spew_raw("updated\n");
    Convert::Pheno::IO::Atomic::_replace_with_backup("$new", "$out");
    is($out->slurp_raw, "updated\n", 'retry succeeded');
    is_deeply([map {$_->basename} $dir->children], ['result.csv'], 'no backup files remain');
};

subtest 'stream setup and finalization failures leave no partial files' => sub {
    my $dir = path(tempdir(CLEANUP => 1));
    my $old = $dir->child('individuals.json');
    $old->spew_raw("existing\n");
    my $job = {entities => [qw(individuals biosamples)], out_dir => "$dir"};
    my $open = \&Convert::Pheno::open_filehandle;
    {
        no warnings 'redefine';
        my $opened = 0;
        local *Convert::Pheno::open_filehandle = sub {
            die "cannot open second file\n" if $opened++;
            return $open->(@_);
        };
        throws_ok { omop_stream_targets_open($job) } qr/cannot open second file/;
    }
    is_deeply([map {$_->basename} $dir->children], ['individuals.json'], 'both staging files removed');

    $dir->child('biosamples.json')->mkpath;
    omop_stream_targets_write($job, {id => 'example'});
    ok(omop_stream_person_written($job, 'example'), 'person registered for this stream');
    throws_ok { omop_stream_targets_finalize($job) } qr/Could not replace output/;
    ok(!omop_stream_person_written($job, 'example'), 'failed job releases person state');
    is($old->slurp_raw, "existing\n", 'earlier output remains intact');
    is_deeply([sort map {$_->basename} $dir->children], [qw(biosamples.json individuals.json)],
        'failed and pending stages removed');

    my $retry = {out_dir => "$dir", out_file => ''};
    omop_stream_targets_write($retry, {id => 'example'});
    omop_stream_targets_write($retry, {id => 'example'});
    omop_stream_targets_finalize($retry);
    is($old->slurp_raw, "{\"id\":\"example\"}\n", 'retry writes the individual once');
};

my $invalid_input = catfile( $tmpdir, 'invalid-pxf.json' );
path($invalid_input)->spew_raw("{\n");
path($target)->spew_raw("existing CLI output\n");
my ( $exit, undef, undef ) = run_command_capture(
    command => [
        $^X,
        catfile( 'bin', 'convert-pheno' ),
        '-ipxf',
        $invalid_input,
        '-obff',
        $target,
        '-O',
    ],
);

isnt( $exit, 0, 'CLI reports a failed conversion' );
is(
    path($target)->slurp_raw,
    "existing CLI output\n",
    'CLI conversion failures preserve an existing output file'
);

opendir( my $dir, $tmpdir );
my @staged = grep { /^\.convert-pheno-/ } readdir $dir;
closedir($dir);
is_deeply( \@staged, [], 'atomic writes leave no staged files behind' );

done_testing;
