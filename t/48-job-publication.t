use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use Path::Tiny qw(path);
use JSON::XS qw(encode_json decode_json);
use Fcntl qw(LOCK_EX LOCK_NB);
use Convert::Pheno::HTTP::Jobs;

sub interrupted_export {
    my ($default, $root, $external) = @_;
    $root //= path(abs_path(tempdir(CLEANUP=>1)));
    $external //= path(abs_path(tempdir(CLEANUP=>1)));
    my $id = 'a' x 40;
    my $dir = $root->child($id); $dir->mkpath;
    my $staging = $default ? $dir->child('staging') : $external->child(".convert-pheno-$id"); $staging->mkpath;
    my $final = $default ? $dir->child('outputs') : $external->child("convert-pheno-$id");
    my $status = {id=>$id, status=>'running', created=>1, outputDirectory=>"$final"};
    my $completed = {%$status,status=>'completed',directory=>"$final",result=>{artifacts=>[{id=>'individuals',filename=>'individuals.json',bytes=>2,kind=>'json'}]}};
    $dir->child('status.json')->spew_raw(encode_json($status));
    $dir->child('request.json')->spew_raw('{}');
    $dir->child('publication.json')->spew_raw(encode_json({final=>"$final",staging=>"$staging",owner=>'synthetic-owner',completed=>$completed}));
    $staging->child('.convert-pheno-owner')->spew_raw('synthetic-owner');
    $staging->child('individuals.json')->spew_raw('[]');
    return ($root,$dir,$staging,$final,$completed);
}
{
    my ($root,$dir,$staging,$final) = interrupted_export();
    my $jobs=Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');
    is($jobs->status('a' x 40)->{status},'interrupted','incomplete export is interrupted');
    ok(!-e $staging && !-e $final,'owned partial export removed without publishing');
    ok(!-e $dir->child('publication.json'),'recovered journal removed');
    $jobs->shutdown;
}
{
    my ($root,$dir,$staging,$final) = interrupted_export();
    rename $staging,$final or die $!;
    my $jobs=Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');
    is($jobs->status('a' x 40)->{status},'completed','rename completed before crash is recovered as success');
    is($final->child('individuals.json')->slurp_raw,'[]','published output retained');
    ok(!-e $final->child('.convert-pheno-owner'),'marker cleared after completion');
    $jobs->shutdown;
}
{
    my ($root,$dir,$staging,$final,$completed) = interrupted_export();
    rename $staging,$final or die $!;
    $dir->child('status.json')->spew_raw(encode_json($completed));
    unlink $final->child('.convert-pheno-owner');
    my $jobs=Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');
    is($jobs->status('a' x 40)->{status},'completed','recovery tolerates crash after marker cleanup');
    $jobs->shutdown;
}
{
    my ($root,$dir,$staging) = interrupted_export();
    $staging->child('.convert-pheno-owner')->spew_raw('another-owner');
    ok(!eval {Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');1},'changed ownership refuses automatic cleanup');
    ok(-f $staging->child('individuals.json'),'unowned output is preserved');
}
{
    my ($root,$dir,$staging) = interrupted_export();
    open my $lock,'>>',$dir->child('.worker.lock') or die $!;
    flock($lock,LOCK_EX|LOCK_NB) or die $!;
    ok(!eval {Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');1},'live worker lock blocks startup recovery');
    ok(-f $dir->child('request.json') && -d $staging,'live worker files left alone');
    close $lock;
}
{
    my ($root,$dir,$staging,$final) = interrupted_export(1);
    rename $staging,$final or die $!;
    my $jobs=Convert::Pheno::HTTP::Jobs->new(root=>"$root",worker=>'api/perl/worker.pl');
    is($jobs->status('a' x 40)->{status},'completed','default output rename is recovered as success');
    is($final->child('individuals.json')->slurp_raw,'[]','default published output retained');
    $jobs->shutdown;
}
subtest 'unrecognized publication paths prevent automatic cleanup' => sub {
    my ($root, $dir, $staging) = interrupted_export();
    my $record = $dir->child('publication.json');
    my $journal = decode_json($record->slurp_raw);
    $staging->child('.convert-pheno-owner')->remove;
    for my $bad (
        [{final => "$root"}, qr/Invalid publication record/],
        [{staging => "$root"}, qr/Invalid export staging record/],
        [{}, qr/Export folder changed/],
    ) {
        $record->spew_raw(encode_json({%$journal, %{$bad->[0]}}));
        eval { Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl') };
        like($@, $bad->[1], 'mismatched paths or missing ownership prevent recovery');
        ok(-f $staging->child('individuals.json') && -f $record, 'files and journal are preserved');
    }
};

subtest 'unmarked exports must already belong to this completed run' => sub {
    my ($root, $dir, $staging, $final, $completed) = interrupted_export();
    rename $staging, $final or die $!;
    $final->child('.convert-pheno-owner')->remove;
    for my $change ({status => 'running'}, {directory => "$root"}) {
        $dir->child('status.json')->spew_raw(encode_json({%$completed, %$change}));
        eval { Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl') };
        like($@, qr/Export folder changed/, 'cannot assume that the unmarked directory was published');
        ok(-f $final->child('individuals.json') && -f $dir->child('publication.json'), 'preserves the export and the recovery record');
    }
};

subtest 'links cannot provide proof of export ownership' => sub {
    my ($root, $dir, $staging, $final) = interrupted_export();
    my $marker = $staging->child('.convert-pheno-owner');
    my $copy = $root->child('other-owner');
    rename $marker, $copy or die $!;
    plan skip_all => 'symlinks unavailable' unless eval { symlink "$copy", "$marker" };
    eval { Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl') };
    like($@, qr/Export folder changed/, 'a linked marker is not a valid ownership marker');
    unlink $marker or die $!;
    symlink "$root/missing", "$final" or die $!;
    eval { Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl') };
    like($@, qr/Export folder changed/, 'a dangling link is not an empty destination');
    ok(-f $staging->child('individuals.json') && -l $final, 'no automatic cleanup after a link substitution');
};

subtest 'a redirected export parent blocks recovery even with a matching marker' => sub {
    my $root = path(abs_path(tempdir(CLEANUP=>1)));
    my $parent = $root->child('export');
    my $moved = $root->child('moved');
    my (undef, $dir, $staging) = interrupted_export(0, $root, $parent);
    rename $parent, $moved or die $!;
    plan skip_all => 'directory symlinks unavailable' unless eval { symlink "$moved", "$parent" };
    eval { Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl') };
    like($@, qr/Export folder changed/, 'a matching ownership marker cannot authorize a different location');
    unlink $parent or die $!;
    ok(-f $moved->child($staging->basename, 'individuals.json') && -f $dir->child('publication.json'),
        'staging files and recovery record are retained');
};

subtest 'the supervisor can recover the last publication step before a restart' => sub {
    for my $published (0, 1) {
        my $root = path(abs_path(tempdir(CLEANUP=>1)));
        my $jobs = Convert::Pheno::HTTP::Jobs->new(
            root => "$root", worker => abs_path('t/lib/concurrent-conversion-worker.pl'));
        # Leave exactly the files present when a worker dies at publication.
        my (undef, $dir, $staging, $final, $completed) = interrupted_export(1, $root);
        my $journal = $dir->child('publication.json');
        $staging->child('.convert-pheno-owner')->remove;
        if ($published) {
            rename $staging, $final or die $!;
            $dir->child('status.json')->spew_raw(encode_json($completed));
        }
        $dir->child($_)->touch for qw(fail release);
        my $id = $completed->{id};
        $jobs->_start_worker($id, $dir) or die 'Cannot start controlled worker';
        $jobs->poll(wait => 1);
        if ($published) {
            is($jobs->status($id)->{status}, 'completed', 'removing the marker was the last step');
            ok(-f $final->child('individuals.json') && !-e $journal, 'published output is intact');
        } else {
            like($jobs->status($id)->{message}, qr/manual review/, 'unowned folder needs review');
            ok(-f $staging->child('individuals.json') && -f $journal, 'retains both staging files and journal');
        }
        $jobs->shutdown;
    }
};

done_testing;
