package Convert::Pheno::HTTP::Jobs;

use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use File::Copy qw(copy);
use File::Find qw(find);
use File::Path qw(make_path remove_tree);
use File::Spec;
use File::Temp ();
use Fcntl qw(LOCK_EX LOCK_SH LOCK_NB);
use IPC::Open3 qw(open3);
use JSON::XS;
use Mojo::IOLoop;
use Mojo::Util qw(sha1_sum);
use Path::Tiny qw(path);
use POSIX qw(WNOHANG);
use Symbol qw(gensym);
use Convert::Pheno::HTTP::Service qw(execute execute_files catalog);
use Convert::Pheno::HTTP::Preview qw(file_preview mapping_preview);
use Convert::Pheno::IO::Atomic qw(write_atomically);
use Convert::Pheno::Mapping::Compiler qw(compile_mapping);

my $JSON = JSON::XS->new->utf8->canonical->pretty;
my $MAX_CONCURRENT_JOBS = 16;

sub _validate_job_limit {
    my ($value, $maximum) = @_;
    $maximum //= $MAX_CONCURRENT_JOBS;
    die "Maximum concurrent jobs must be an integer from 1 to $maximum\n"
      unless defined($value) && !ref($value) && "$value" =~ /\A[1-9][0-9]*\z/
      && $value <= $maximum;
    return 0 + $value;
}

sub _metadata_lock {
    my ($file, $mode) = @_;
    # Lock a stable sibling, not the JSON inode replaced by atomic writes.
    # Windows readers must not overlap replacement (including its backup gap).
    # Keep this file in place: unlinking it could create two independent locks.
    my $lockfile = path($file)->parent->child('.metadata.lock');
    open my $lock, '>>', $lockfile
      or die "Cannot open job metadata lock <$lockfile>: $!\n";
    flock($lock, $mode)
      or die "Cannot lock job metadata <$lockfile>: $!\n";
    return $lock;
}

sub _write {
    my ($file, $data) = @_;
    my $lock = _metadata_lock($file, LOCK_EX);
    write_atomically($file, sub { path($_[0])->spew_raw($JSON->encode($data)) });
}
sub _read {
    my ($file) = @_;
    my $lock = _metadata_lock($file, LOCK_SH);
    return $JSON->decode(path($file)->slurp_raw);
}
sub _id { sha1_sum(join ':', $$, rand(), time(), {}) }
sub _path_key {
    my ($value) = @_;
    # Resolving the stored path again would hide a redirected parent directory.
    my $key = File::Spec->canonpath("$value");
    if ($^O eq 'MSWin32') {
        $key =~ tr{\\}{/};
        $key = lc $key;
    }
    return $key;
}
sub _same_path {
    my ($left, $right) = @_;
    return defined($left) && defined($right) && _path_key($left) eq _path_key($right);
}
sub _physical_path {
    my ($file) = @_;
    my $resolved = abs_path("$file") or return;
    return $resolved unless $^O eq 'MSWin32';

    # Windows abs_path can leave links in parent directories. Pin the physical
    # location at selection time, then compare against that saved path on use.
    my ($volume, $dirs) = File::Spec->splitpath($resolved, 1);
    my $physical = path($volume . '/');
    for my $part (File::Spec->splitdir($dirs)) {
        next unless length $part;
        $physical = $physical->child($part);
        next unless -l $physical;
        $physical = eval { $physical->realpath } or return;
    }
    return "$physical";
}
sub _same_selection {
    my ($file, $directory) = @_;
    return 0 unless ($directory ? -d $file : -f $file) && !-l $file;
    my $resolved = _physical_path($file);
    return _same_path($resolved, $file);
}
sub _worker_lock {
    my ($dir) = @_;
    open my $fh, '>>', path($dir, '.worker.lock') or die "Cannot lock run folder\n";
    flock($fh, LOCK_EX | LOCK_NB) or die "A previous conversion is still finishing; wait before reopening this workspace\n";
    return $fh;
}

sub _recover_publication {
    my ($dir, $status) = @_;
    my $journal = path($dir, 'publication.json');
    return $status unless -f $journal;
    my $publication = _read($journal);
    my $final = $status->{outputDirectory};
    my $default = path($dir, 'outputs');
    my $is_default = _same_path($final, $default);
    die "Invalid publication record\n" unless defined($final)
      && _same_path($publication->{final}, $final)
      && (path($final)->basename eq 'convert-pheno-'.$status->{id} || $is_default);
    my $staging = $is_default ? path($dir,'staging')
      : path($final)->parent->child('.convert-pheno-'.$status->{id});
    die "Invalid export staging record\n" unless _same_path($publication->{staging}, $staging);
    # Ownership markers prevent cleanup from following a replaced directory.
    # A final folder is published atomically only after every output was copied.
    for my $folder ($final, "$staging") {
        next unless -e $folder || -l $folder;
        my $marker = path($folder, '.convert-pheno-owner');
        die "Export folder changed; automatic recovery was not performed\n"
          unless _same_selection($folder, 1);
        next if _same_path($folder, $final) && !-e $marker && !-l $marker && $status->{status} eq 'completed'
          && _same_path($status->{directory}, $final);
        die "Export folder changed; automatic recovery was not performed\n"
          if !-f $marker || -l $marker || $marker->slurp_raw ne $publication->{owner};
    }
    if (-d $final) {
        $status = $publication->{completed};
        _write(path($dir,'status.json'), $status);
        my $marker = path($final,'.convert-pheno-owner');
        unlink $marker or die "Cannot clear publication marker\n" if -e $marker;
    }
    if (-d $staging) {
        remove_tree("$staging", {error => \my $errors});
        die "Cannot clean incomplete export\n" if @$errors;
    }
    unlink $journal or die "Cannot clear publication record\n";
    return $status;
}

sub new {
    my ($class, %args) = @_;
    die "Job storage and worker executable are required\n" unless $args{root} && $args{worker};
    make_path($args{root}, { mode => 0700 });
    my $root = _physical_path($args{root}) or die "Cannot resolve job storage\n";
    my $self = bless { %args, root => $root, queue => [], grants => {}, active => {} }, $class;
    # Recovery may rewrite run state, so only one supervisor may own this store.
    # Keep the handle open for its lifetime; do not unlink the lock file.
    open my $lock, '>>', path($self->{root}, '.supervisor.lock') or die "Cannot lock job storage\n";
    flock($lock, LOCK_EX | LOCK_NB) or die "This job storage is already in use by another Convert-Pheno service\n";
    $self->{storage_lock} = $lock;
    # Desktop supplies its platform-detected CPU limit. Standalone services
    # default to one worker unless the operator explicitly configures a limit.
    $self->{max_allowed_jobs} = _validate_job_limit($ENV{CONVERT_PHENO_JOB_LIMIT} // 1);
    my $settings_file = path($self->{root}, 'scheduler-settings.json');
    my $settings = -f $settings_file ? _read($settings_file) : {maxConcurrentJobs => 1};
    $self->{max_concurrent_jobs} = _validate_job_limit($settings->{maxConcurrentJobs});
    $self->{max_concurrent_jobs} = $self->{max_allowed_jobs}
      if $self->{max_concurrent_jobs} > $self->{max_allowed_jobs};
    my %worker_locks;
    # Preflight all runs before changing any state. A surviving child still owns
    # its run even if its former supervisor's store lock has been released.
    for my $dir (path($self->{root})->children) {
        next unless $dir->basename =~ /\A[a-f0-9]{40}\z/ && !-l $dir
          && -f "$dir/status.json" && !-l "$dir/status.json";
        $worker_locks{"$dir"} = _worker_lock($dir);
    }
    for my $dir (keys %worker_locks) {
        my $status = eval { _read("$dir/status.json") } or next;
        $status = _recover_publication($dir, $status);
        if ($status->{status} =~ /\A(?:queued|running|cancelling)\z/) {
            $status->{status} = 'interrupted';
            $status->{message} = 'The service stopped before this run completed';
            $status->{finished} = time();
            _write("$dir/status.json", $status);
            remove_tree("$dir/staging");
        }
        unlink "$dir/request.json";
    }
    return $self;
}

sub settings {
    my ($self) = @_;
    return {maxConcurrentJobs => $self->{max_concurrent_jobs}, maxAllowedConcurrentJobs => $self->{max_allowed_jobs}};
}

sub update_settings {
    my ($self, $settings) = @_;
    die "The job service has stopped\n" if $self->{stopped};
    die "Provide only maxConcurrentJobs\n" unless ref($settings) eq 'HASH'
      && keys(%$settings) == 1 && exists $settings->{maxConcurrentJobs};
    my $limit = _validate_job_limit($settings->{maxConcurrentJobs}, $self->{max_allowed_jobs});
    _write(path($self->{root}, 'scheduler-settings.json'), {maxConcurrentJobs => $limit});
    $self->{max_concurrent_jobs} = $limit;
    $self->_next;
    return $self->settings;
}

sub register_file {
    my ($self, $file) = @_;
    die "Select an existing file or directory\n" if !defined($file) || ref($file) || !length($file) || -l $file;
    my $resolved = _physical_path($file);
    die "Selected location is unavailable\n" unless $resolved && (-f $resolved || -d $resolved);
    my $id = _id();
    my $directory = -d $resolved ? JSON::XS::true : JSON::XS::false;
    $self->{grants}{$id} = {path => $resolved, directory => $directory};
    return { id => $id, filename => path($resolved)->basename,
        directory => $directory, bytes => $directory ? 0 : -s $resolved };
}

sub resolve_grant {
    my ($self, $id) = @_;
    die "Unknown or expired file selection; select the file again\n"
      unless defined($id) && !ref($id) && exists $self->{grants}{$id};
    my $grant = $self->{grants}{$id};
    die "Selected location changed or is no longer available\n"
      unless _same_selection($grant->{path}, $grant->{directory});
    return $grant->{path};
}

sub _review_inputs {
    my ($self, $request, $files) = @_;
    my $prior = $self->status($request->{reviewOf});
    die "Select a completed run with a terminology audit to review\n"
      unless $prior->{status} eq 'completed' && !$prior->{deletedFromHistory}
        && $prior->{result}{meta}{terminologyAudit};
    die "The conversion or settings changed. Run a new conversion before reviewing terms\n"
      unless $request->{conversion} eq $prior->{conversion}
        && $JSON->encode($request->{options} || {}) eq $JSON->encode($prior->{options})
        && $JSON->encode($request->{output} || {}) eq $JSON->encode($prior->{output});

    # Accept only newly supplied grants, never paths from a historical run.
    # The worker checks file contents after queueing, as part of normal hashing.
    my %expected;
    for my $item (@{$prior->{fingerprints} || []}) {
        push @{$expected{$item->{role}}}, $item->{sha256};
    }
    die "This run needs a mapping and individual input files to rerun\n"
      unless $expected{source} && @{$expected{mapping} || []} == 1
        && @{$prior->{fingerprints}} == @{$prior->{sources}};
    my %roles = (%expected, %$files);
    for my $role (keys %roles) {
        die "Select the same inputs as the reviewed run\n"
          unless @{$files->{$role} || []} == @{$expected{$role} || []}
            && !grep { !-f $_->{path} } @{$files->{$role} || []};
    }
    delete $expected{mapping};
    # A corrected lookup may move into a full "keep" preview. Carry only the
    # locations of earlier review items, not the participant IDs or values.
    my %focus;
    for my $item (@{$prior->{result}{meta}{terminologyAudit}{rows}}) {
        next if $item->{review_action} eq 'keep' || $item->{review_action} eq 'preserve_source';
        next unless defined $item->{row} && defined $item->{source_field} && defined $item->{ontology};
        $focus{$item->{row}}{$item->{source_field}}{$item->{ontology}} = 1;
    }
    return {expectedInputs => \%expected, reviewFocus => \%focus};
}

sub submit {
    my ($self, $request) = @_;
    die "The job service has stopped\n" if $self->{stopped};
    die "Request must be an object\n" unless ref($request) eq 'HASH';
    my %allowed = map { $_ => 1 } qw(conversion input output options destination reportExamples reviewOf);
    die "Unknown job field\n" if grep { !$allowed{$_} } keys %$request;
    die "reportExamples must be a boolean\n"
      if exists $request->{reportExamples} && !JSON::XS::is_bool($request->{reportExamples});
    die "Enable the conversion report to collect field examples\n"
      if $request->{reportExamples} && !(ref($request->{options}) eq 'HASH' && $request->{options}{conversion_report});
    die "The conversion queue is full\n" if @{$self->{queue}} >= 16;
    my $conversion = $request->{conversion};
    my ($route) = grep { defined($conversion) && !ref($conversion) && $_->{id} eq $conversion } @{catalog()->{data}};
    die "Unknown conversion\n" unless $route;
    die "$route->{unavailableReason}\n" unless $route->{available};
    my $input = $request->{input};
    die "Provide JSON data or selected input files\n" unless ref($input) eq 'HASH'
      && keys(%$input) == 1 && (exists $input->{data} || ref($input->{files}) eq 'HASH');
    my %files;
    for my $role (keys %{$input->{files} || {}}) {
        die "Selected files must be an array\n" unless ref($input->{files}{$role}) eq 'ARRAY';
        $files{$role} = [map {
            my $file = $self->resolve_grant($_);
            +{%{$self->{grants}{$_}}, filename => path($file)->basename};
        } @{$input->{files}{$role}}];
    }
    my $review = exists $request->{reviewOf} ? $self->_review_inputs($request, \%files) : undef;
    my $destination = exists $request->{destination} ? $self->resolve_grant($request->{destination}) : undef;
    die "Output destination must be a directory\n" if defined($destination) && !-d $destination;
    my $id = _id();
    my $dir = path($self->{root}, $id);
    $dir->mkpath({mode => 0700});
    my $status = { id => $id, conversion => $conversion, status => 'queued', created => time(),
        ($review ? (reviewOf => $request->{reviewOf}) : ()),
        outputDirectory => $destination ? File::Spec->catdir($destination, 'convert-pheno-'.$id)
          : File::Spec->catdir("$dir", 'outputs'),
        options => $request->{options} || {}, output => $request->{output} || {},
        sources => [map { map { $_->{filename} } @$_ } values %files] };
    _write($dir->child('request.json'), { conversion => $conversion, files => \%files,
        ($review ? %$review : ()),
        request => { (exists($input->{data}) ? (input => {data => $input->{data}}) : ()),
            options => $request->{options} || {}, output => $request->{output} || {} },
        reportExamples => $request->{reportExamples}, destination => $destination });
    _write($dir->child('status.json'), $status);
    push @{$self->{queue}}, $id;
    $self->_next;
    return $status;
}

sub _directory {
    my ($self, $id) = @_;
    die "Unknown run\n" unless defined($id) && !ref($id) && $id =~ /\A[a-f0-9]{40}\z/;
    my $dir = path($self->{root}, $id);
    die "Unknown run\n" unless -d $dir && !-l $dir;
    my $lock = _metadata_lock($dir->child('status.json'), LOCK_SH);
    die "Unknown run\n" unless -f $dir->child('status.json') && !-l $dir->child('status.json');
    return $dir;
}
sub status {
    my ($self,$id)=@_;
    my $dir = $self->_directory($id);
    my $status = _read($dir->child('status.json'));
    # A worker records completed state before clearing its crash-recovery
    # journal. Do not expose that transient state as a finished run.
    $status = {%$status, status => 'running'}
      if $status->{status} eq 'completed' && -f $dir->child('publication.json');
    return $status;
}
sub delete_history {
    my ($self, $id) = @_;
    my $status = $self->status($id);
    die "Cancel this run and wait for it to stop before deleting it from history\n"
      unless $status->{status} =~ /\A(?:completed|failed|cancelled|interrupted)\z/;
    # Hide the entry, not its directory: default output files live beside status.json.
    # Never follow an outputDirectory or source path when removing a history entry.
    $status->{deletedFromHistory} = JSON::XS::true;
    delete $status->{result}{meta}{reportExamples} if $status->{result};
    _write($self->_directory($id)->child('status.json'), $status);
    return {id => $id, deletedFromHistory => JSON::XS::true};
}
sub delete_files {
    my ($self, $id) = @_;
    die "This run is still finishing; wait before deleting its files\n"
      if $self->{active}{$id};
    my $dir = $self->_directory($id);
    my $status = $self->status($id);
    die "Cancel this run and wait for it to stop before deleting files\n"
      unless $status->{status} =~ /\A(?:completed|failed|cancelled|interrupted)\z/;
    # outputDirectory is only a plan. A failed export may have collided
    # with a folder owned by the user, even when that folder is empty.
    my $output = $status->{directory};
    my $default = $dir->child('outputs');
    die "Run folder contains unpublished outputs; deletion was not performed\n"
      if -l $default || (-e $default && !_same_path($output, $default));
    if (defined $output && (-e $output || -l $output)) {
        # Only the published run subfolder is eligible, never its selected parent.
        die "Output folder has moved or is not owned by this run\n"
          if !_same_selection($output, 1)
          || (!_same_path($output, $default) && path($output)->basename ne "convert-pheno-$id")
          || !_same_path($output, $status->{outputDirectory});
        my %expected;
        for my $entry (@{$status->{result}{artifacts} || []}) {
            my $name = $entry->{filename};
            die "Invalid output filename\n" unless defined($name) && $name !~ m{[/\\]} && $name ne '.' && $name ne '..';
            $expected{$name} = 1;
        }
        for my $file (path($output)->children) {
            die "Output folder contains unrecognized files; remove them manually before deleting this run\n"
              unless $expected{$file->basename} && -f $file && !-l $file;
        }
    }
    for my $file ($dir->children) {
        die "Run folder contains unrecognized files; deletion was not performed\n"
          if -l $file || ($file->basename !~ /\A(?:status\.json|request\.json|\.worker\.lock|\.metadata\.lock|mapping-.+|outputs|staging)\z/);
    }
    # A previous output can be an input to another queued/running conversion.
    for my $other (@{$self->list}) {
        next unless $other->{status} =~ /\A(?:queued|running|cancelling)\z/;
        my $request = _read($self->_directory($other->{id})->child('request.json'));
        for my $files (values %{$request->{files} || {}}) {
            for my $entry (@$files) {
                for my $candidate ("$dir", defined($output) ? $output : ()) {
                    my $entry_key = _path_key($entry->{path});
                    my $candidate_key = _path_key($candidate);
                    die "Another active run uses these files; wait for it to finish\n"
                      if $entry_key eq $candidate_key || index($entry_key, "$candidate_key/") == 0;
                }
            }
        }
    }
    if (defined $output && -d $output) {
        for my $file (path($output)->children) { unlink $file or die "Could not delete an output file\n" }
        rmdir $output or die "Could not remove the output folder\n";
    }
    remove_tree("$dir", {error => \my $errors});
    die "Could not completely remove the run folder\n" if @$errors;
    return {id => $id, deletedFromDisk => JSON::XS::true};
}
sub list {
    my ($self, %args)=@_;
    my $runs = [sort { $b->{created} <=> $a->{created} } map { $self->status($_->basename) }
        grep {
            if ($_->basename =~ /\A[a-f0-9]{40}\z/ && -d $_ && !-l $_) {
                my $lock = _metadata_lock($_->child('status.json'), LOCK_SH);
                -f $_->child('status.json') && !-l $_->child('status.json');
            }
            else { 0 }
        } path($self->{root})->children];
    $runs = [grep { !$_->{deletedFromHistory} } @$runs] unless $args{include_deleted};
    # Polling the whole run list does not need copies of participant values.
    # Only an explicit request for the individual run retrieves its examples.
    for my $run (@$runs) {
        next unless $run->{result};
        my $meta = $run->{result}{meta};
        $meta->{hasReportExamples} = JSON::XS::true if $meta && delete $meta->{reportExamples};
    }
    my %positions;
    my $position = 0;
    $positions{$_} = ++$position for @{$self->{queue}};
    $_->{queuePosition} = $positions{$_->{id}} for grep { exists $positions{$_->{id}} } @$runs;
    return $runs;
}
sub delete_all {
    my ($self, $files) = @_;
    my (@deleted, @skipped, @failed);
    for my $run (@{$self->list(include_deleted => $files)}) {
        if ($run->{status} !~ /\A(?:completed|failed|cancelled|interrupted)\z/) {
            push @skipped, $run->{id}; next;
        }
        my $ok = eval { $files ? $self->delete_files($run->{id}) : $self->delete_history($run->{id}); 1 };
        if ($ok) { push @deleted, $run->{id} }
        else { my $message = "$@"; chomp $message; push @failed, {id=>$run->{id}, message=>$message} }
    }
    return {deleted=>\@deleted, skipped=>\@skipped, failed=>\@failed};
}

sub _start_worker {
    my ($self, $id, $dir, %extra) = @_;
    my ($stdin, $stdout, $stderr) = (gensym(), gensym(), gensym());
    my $pid = eval { open3($stdin, $stdout, $stderr, $^X, $self->{worker}, "$dir") };
    return unless $pid;
    close $stdin;
    $self->{active}{$id} = { id => $id, pid => $pid, stdout => $stdout, stderr => $stderr, %extra };
    $self->{timer} = Mojo::IOLoop->recurring(0.2 => sub { $self->poll }) unless defined $self->{timer};
    return 1;
}

# A sample uses a normal worker slot, but no run ID is published and there
# is no destination. The supervisor owns the scratch folder, even on failure.
sub preview_mapping {
    my ($self, $request, $callback) = @_;
    die "The job service has stopped\n" if $self->{stopped};
    die "Provide a tabular mapping and selected input\n"
      unless ref($request) eq 'HASH' && defined($request->{profile}) && !ref($request->{profile})
      && $request->{profile} =~ /\A(?:csv|redcap)\z/
      && defined($request->{text}) && !ref($request->{text}) && length($request->{text}) && length($request->{text}) <= 1048576
      && (!exists $request->{options} || ref($request->{options}) eq 'HASH');
    my %allowed = map { $_ => 1 } qw(profile source dictionary text options reportExamples);
    die "Unknown sample field\n" if grep { !$allowed{$_} } keys %$request;
    die "reportExamples must be a boolean\n"
      if exists $request->{reportExamples} && !JSON::XS::is_bool($request->{reportExamples});
    my %sample = %$request;
    die "Select a REDCap dictionary before testing this mapping\n"
      if $sample{profile} eq 'redcap' && !$sample{dictionary};
    die "A CSV sample does not need a REDCap dictionary\n"
      if $sample{profile} eq 'csv' && exists $sample{dictionary};
    for my $role ($sample{profile} eq 'redcap' ? qw(source dictionary) : qw(source)) {
        my $file = $self->resolve_grant($sample{$role});
        die "Select a CSV or TSV file for $role\n" unless -f $file && $file =~ /\.(?:csv|tsv|txt)(?:\.gz)?\z/i;
        $sample{$role} = $file;
    }
    # A worker can publish its completed status just before the next timer tick.
    $self->poll if keys %{$self->{active}};
    die "Wait for a conversion to finish before testing a sample\n"
      if keys(%{$self->{active}}) >= $self->{max_concurrent_jobs} || @{$self->{queue}};
    my $temp = File::Temp->newdir('sample-XXXXXXXX', DIR => $self->{root});
    _write(path("$temp", 'request.json'), {mappingPreview => \%sample});
    $self->_start_worker(_id(), "$temp", temp => $temp, preview => $callback, deadline => time() + 45)
      or die "Unable to start the sample conversion\n";
    return 1;
}

sub _next {
    my ($self)=@_;
    return if $self->{stopped};
    # Each independent conversion owns one process and a separate run folder.
    # Lowering the limit never interrupts existing workers.
    while (@{$self->{queue}} && keys(%{$self->{active}}) < $self->{max_concurrent_jobs}) {
        my $id = shift @{$self->{queue}};
        my $dir = $self->_directory($id);
        my $status = $self->status($id);
        $status->{status} = 'running';
        _write($dir->child('status.json'), $status);
        unless ($self->_start_worker($id, $dir)) {
            $status->{status} = 'failed'; $status->{message} = 'Could not start the conversion worker';
            $status->{finished} = time();
            _write($dir->child('status.json'), $status);
            unlink $dir->child('request.json');
        }
    }
}

sub poll {
    my ($self, %options)=@_;
    # waitpid updates $?, which is also the caller's exit status in an END block.
    local $?;
    my $flags = $options{wait} ? 0 : WNOHANG;
    for my $id (keys %{$self->{active}}) {
        my $active = $self->{active}{$id};
        my $pid;
        do { $pid = waitpid($active->{pid}, $flags) } while $pid == -1 && $!{EINTR};
        if ($pid == 0) {
            if ($active->{preview} && time() > $active->{deadline}) {
                kill 'KILL', $active->{pid};
                $active->{timed_out} = 1;
            }
            next;
        }
        close $active->{stdout}; close $active->{stderr};
        if (my $done = $active->{preview}) {
            my $reply = eval { _read(path("$active->{temp}", 'reply.json')) };
            delete $self->{active}{$id};
            delete $active->{temp};
            $done->($reply || {error => $active->{timed_out} ? 'The sample took too long. Try exact search.' :
                'The sample worker stopped before returning a result.'}) unless $self->{stopped};
            next;
        }
        my $dir = $self->_directory($active->{id});
        # Recovery needs the on-disk state, not the temporary 'running'
        # status exposed to clients while a publication is being finalized.
        my $status = _read($dir->child('status.json'));
        my $recovered = eval { _recover_publication($dir, $status) };
        if ($recovered) { $status = $recovered }
        else {
            $status->{status} = 'failed';
            $status->{message} = 'Export recovery could not safely clean the output folder. Files were retained for manual review.';
            $status->{finished} = time();
            _write($dir->child('status.json'), $status);
        }
        if ($status->{status} =~ /\A(?:running|cancelling)\z/) {
            $status->{status} = $active->{cancelled} ? 'cancelled' : 'failed';
            $status->{message} = $active->{cancelled} ? 'Conversion cancelled' : 'Conversion worker stopped unexpectedly';
            $status->{finished} = time();
            _write($dir->child('status.json'), $status);
        }
        remove_tree($dir->child('staging')) if $recovered && $status->{status} ne 'completed';
        unlink $dir->child('request.json');
        delete $self->{active}{$id};
    }
    Mojo::IOLoop->remove(delete $self->{timer})
      if !keys(%{$self->{active}}) && defined($self->{timer});
    $self->_next;
}

sub cancel {
    my ($self,$id)=@_;
    $self->poll;
    my $status = $self->status($id);
    if ($status->{status} eq 'queued') {
        @{$self->{queue}} = grep { $_ ne $id } @{$self->{queue}};
        $status->{status} = 'cancelled';
        $status->{finished} = time();
        unlink $self->_directory($id)->child('request.json');
    } elsif ($status->{status} eq 'running') {
        die "This run does not belong to the active worker\n"
          unless $self->{active}{$id};
        $status->{status} = 'cancelling';
        $self->{active}{$id}{cancelled} = 1;
        kill 'KILL', $self->{active}{$id}{pid};
    }
    _write($self->_directory($id)->child('status.json'),$status);
    return $status;
}

sub cancel_pending {
    my ($self)=@_;
    # Detach the pending queue before polling, so none of these jobs can start
    # while the bulk cancellation is being processed.
    my @pending = @{$self->{queue}};
    $self->{queue} = [];
    return [map { $self->cancel($_) } @pending];
}

# Check and stop in the same event-loop turn. An update must never cancel a
# conversion submitted after Desktop last polled the run list, or a preview.
sub shutdown_if_idle {
    my ($self) = @_;
    return 0 if @{$self->{queue}} || keys %{$self->{active}};
    $self->shutdown;
    return 1;
}

sub shutdown {
    my ($self)=@_;
    return if $self->{stopped};
    # Prevent polling/cancellation from starting queued work during shutdown.
    $self->{stopped} = 1;
    $self->cancel_pending;
    for my $id (keys %{$self->{active}}) {
        my $active = $self->{active}{$id} or next; # cancel() can reap other workers
        if ($active->{preview}) { kill 'KILL', $active->{pid} }
        else { $self->cancel($id) }
    }
    $self->poll(wait => 1);
    close(delete $self->{storage_lock}) if $self->{storage_lock};
}

sub artifact {
    my ($self,$id,$artifact)=@_;
    my $status = $self->status($id);
    die "Run has no completed outputs\n" unless $status->{status} eq 'completed';
    my ($entry) = grep { $_->{id} eq $artifact } @{$status->{result}{artifacts} || []};
    die "Unknown output file\n" unless $entry;
    my $file = path($status->{directory},$entry->{filename});
    die "Output file is missing or changed\n" unless _same_selection($file, 0) && -s $file == $entry->{bytes};
    return ($file, $entry);
}

sub preview {
    my ($self,$id,$artifact)=@_;
    my ($file,$entry)=$self->artifact($id,$artifact);
    return {kind => 'xlsx', text => 'Open the spreadsheet to inspect the complete report', truncated => JSON::XS::true}
      if $entry->{kind} eq 'xlsx';
    return file_preview($file, $entry->{kind});
}

sub input_preview {
    my ($self,$handle)=@_;
    my $file=$self->resolve_grant($handle);
    if (-d $file) {
        opendir my $dh, $file or die "Cannot read selected directory\n";
        my (@names, $bytes, $truncated);
        while (defined(my $name = readdir $dh)) {
            next if $name eq '.' || $name eq '..';
            if (@names >= 1000 || ($bytes || 0) + length($name) + 1 > 262144) { $truncated = 1; last }
            push @names, $name;
            $bytes += length($name) + 1;
        }
        closedir $dh;
        return {text=>join("\n",sort @names),truncated=>$truncated ? JSON::XS::true : JSON::XS::false,
            previewNote=>'Directory listing: up to 1,000 entries and 256 KiB.'};
    }
    return {kind=>'zip', text=>'ZIP package selected. Choose individual tables to inspect their columns.',
        truncated=>JSON::XS::false} if $file =~ /\.zip\z/i;
    my ($kind) = $file =~ /\.(json|csv|tsv|yaml|xml)(?:\.gz)?\z/i;
    return file_preview($file, defined($kind) ? lc($kind) : undef);
}

sub save_mapping {
    my ($self,$text,$profile,$headers)=@_;
    die "Mapping text is missing or too large\n" if !defined($text) || ref($text) || length($text)>1048576;
    if (defined $profile || defined $headers) {
        die "Provide a CSV or REDCap profile and a list of source column names\n"
          unless defined($profile) && !ref($profile) && $profile =~ /\A(?:csv|redcap)\z/
          && ref($headers) eq 'ARRAY' && @$headers && @$headers <= 65536
          && !grep { !defined || ref || !length } @$headers;
    }
    my $directory=path($self->{root},'mappings'); $directory->mkpath({mode=>0700});
    my $file=$directory->child(_id().'.yaml');
    $file->spew_utf8($text);
    my $ok=eval {
        require Convert::Pheno::IO::CSVHandler;
        my $mapping = Convert::Pheno::IO::CSVHandler::read_mapping_file({mapping_file=>"$file",
            schema_file=>File::Spec->catfile($Convert::Pheno::share_dir,'schema','mapping-v2.json')});
        compile_mapping($mapping, source_profile => $profile, headers => $headers) if $headers;
        1;
    };
    if (!$ok) {my $error=$@; unlink $file; die $error}
    return $self->register_file("$file");
}

# Worker entry point: request and outputs stay on disk, outside the HTTP event
# loop. The request is private operational state, never an application log.
sub perform {
    my ($class,$directory)=@_;
    my $dir=path($directory);
    my $lock = _worker_lock($dir);
    my $job=_read($dir->child('request.json'));
    if ($job->{mappingPreview}) {
        my $data = eval { mapping_preview($job->{mappingPreview}, $dir) };
        my $error = "$@";
        $error =~ s/\s+at \S+ line \d+.*//s;
        $error =~ s/\Q$directory\E/[sample]/g;
        _write($dir->child('reply.json'), $data ? {data=>$data} : {error=>$error || 'Sample could not be converted'});
        return $data ? 1 : 0;
    }
    my $status=_read($dir->child('status.json'));
    die "This run is no longer active\n" unless $status->{status} eq 'running';
    my $staging=$dir->child('staging'); $staging->mkpath({mode=>0700});
    my $ok=eval {
        my @fingerprints;
        for my $role (keys %{$job->{files}}) {
            my $index = 0;
            for my $entry (@{$job->{files}{$role}}) {
                my $file=$entry->{path};
                die "Selected input is no longer available\n" unless _same_selection($file, $entry->{directory});
                die "An input changed since the reviewed run. Start a new conversion\n"
                  if $job->{expectedInputs} && !-f $file;
                if (-d $file) {
                    find({no_chdir=>1,wanted=>sub { die "Directory packages must not contain symbolic links\n" if -l $File::Find::name }},$file);
                }
                if (-f $file) {
                    open my $fh,'<:raw',$file or die "Cannot read selected input\n";
                    my $sha=Digest::SHA->new(256)->addfile($fh)->hexdigest; close $fh;
                    if ($job->{expectedInputs} && $role ne 'mapping') {
                        die "An input changed since the reviewed run. Start a new conversion\n"
                          unless $sha eq $job->{expectedInputs}{$role}[$index++];
                    }
                    push @fingerprints,{filename=>$entry->{filename},role=>$role,sha256=>$sha};
                    if ($role eq 'mapping') {
                        my $snapshot=$dir->child('mapping-'.$entry->{filename});
                        copy($file,$snapshot) or die "Cannot snapshot mapping\n";
                        $entry->{path}="$snapshot";
                    }
                }
            }
        }
        my $delivery={directory=>"$staging",workspace=>"$staging",native=>1,report_examples=>$job->{reportExamples}};
        $delivery->{review_focus} = $job->{reviewFocus} if $job->{reviewFocus};
        my $result=exists($job->{request}{input})
          ? execute($job->{conversion},$job->{request},$delivery)
          : execute_files($job->{conversion},$job->{request},$job->{files},$delivery);
        my $final = $job->{destination}
          ? path($job->{destination},'convert-pheno-'.$status->{id}) : $dir->child('outputs');
        die "Output destination changed or is no longer available\n"
          if $job->{destination} && !_same_selection($job->{destination}, 1);
        die "Output destination already exists\n" if -e $final || -l $final;
        if ($job->{destination}) {
            # Copy to a private sibling before the final rename so cross-volume
            # exports cannot expose a half-written run directory.
            my $sibling=path($job->{destination},'.convert-pheno-'.$status->{id});
            die "Output staging directory already exists\n" if -e $sibling || -l $sibling;
            my $owner = _id();
            my $completed = {%$status, status=>'completed', result=>$result, directory=>"$final",
                fingerprints=>\@fingerprints, engineVersion=>$Convert::Pheno::VERSION, finished=>time()};
            # Journal ownership before copying large outputs. Recovery publishes
            # completed state if rename succeeded, otherwise removes only our copy.
            mkdir "$sibling",0700 or die "Cannot create export staging folder\n";
            $sibling->child('.convert-pheno-owner')->spew_raw($owner);
            _write($dir->child('publication.json'), {owner=>$owner,staging=>"$sibling",final=>"$final",completed=>$completed});
            eval { for my $file ($staging->children) { copy($file,$sibling->child($file->basename)) or die "Could not export output\n" } 1 }
              or do { my $err=$@; remove_tree($sibling); die $err };
            rename $sibling,$final or die "Could not publish output directory\n";
            remove_tree($staging);
        } else {
            my $owner = _id();
            my $completed = {%$status, status=>'completed', result=>$result, directory=>"$final",
                fingerprints=>\@fingerprints, engineVersion=>$Convert::Pheno::VERSION, finished=>time()};
            $staging->child('.convert-pheno-owner')->spew_raw($owner);
            _write($dir->child('publication.json'), {owner=>$owner,staging=>"$staging",final=>"$final",completed=>$completed});
            rename $staging,$final or die "Could not publish output directory\n";
        }
        $status->{status}='completed'; $status->{result}=$result; $status->{directory}="$final";
        $status->{fingerprints}=\@fingerprints; $status->{engineVersion}=$Convert::Pheno::VERSION;
        1;
    };
    if (!$ok) {
        $status->{status}='failed'; $status->{message}="$@";
        remove_tree($staging);
    }
    $status->{finished}=time();
    if ($ok) {
        unlink $dir->child('request.json');
        $status = _recover_publication($dir, $status);
    } else {
        _write($dir->child('status.json'),$status);
        unlink $dir->child('request.json');
    }
    return $ok;
}

1;
