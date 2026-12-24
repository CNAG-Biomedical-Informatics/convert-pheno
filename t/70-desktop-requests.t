use strict;
use warnings;
use Test::More;
use Path::Tiny qw(path);
use JSON::XS qw(encode_json decode_json);
use Convert::Pheno::HTTP::Jobs;
use Convert::Pheno::HTTP::Projects;

my $tmp = Path::Tiny->tempdir;
# Direct worker calls must use the supervisor's resolved path (e.g. /private/var on macOS).
my $root = $tmp->realpath->child('service');
my $jobs = Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl');
my $input = $tmp->child('observations.csv');
$input->spew_utf8("id,value\nA,0\n");
my $file_id = $jobs->register_file("$input")->{id};
my $settings = { conversion => 'csv2bff', options => {}, output => { entities => ['individuals'] } };

subtest 'invalid settings cannot replace a saved project' => sub {
    my $file = $tmp->child('review.cpheno');
    my $data = { settings => $settings, files => {source => [$file_id]}, runs => ['last-run'] };
    Convert::Pheno::HTTP::Projects::save($jobs, "$file", $data);
    my $before = $file->slurp_raw;
    for my $bad (
        [settings => undef], [files => []], [files => { source => $file_id }],
        [files => { 'invalid role' => [] }], [jsonInput => []], [mapping => {}],
        [runs => {}], [runs => [undef]], [runs => [{id => 'last-run'}]],
    ) {
        eval { Convert::Pheno::HTTP::Projects::save($jobs, "$file", { %$data, @$bad }) };
        like($@, qr/Invalid (?:project|input role)/, "rejects malformed $bad->[0]");
    }
    is($file->slurp_raw, $before, 'the previous project is intact');
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$input", $data) };
    like($@, qr/\.cpheno/, 'a project save cannot overwrite a CSV');
    for my $bad (
        {conversion => undef}, {conversion => []}, {options => []}, {output => []},
        map { +{output => {entities => $_}} } ('individuals', [undef], [{}])
    ) {
        eval { Convert::Pheno::HTTP::Projects::save($jobs, "$file", { settings => { %$settings, %$bad } }) };
        like($@, qr/Invalid project (?:settings|entities)/, 'invalid conversion settings rejected');
    }
};

subtest 'project manifests and directory references' => sub {
    my $file = $tmp->child('tables.cpheno');
    my $source = $tmp->child('tables'); $source->mkpath;
    my $output = $tmp->child('out'); $output->mkpath;
    Convert::Pheno::HTTP::Projects::save($jobs, "$file", {
        settings => {%$settings, conversion => 'omop2bff'},
        files => {source => [$jobs->register_file("$source")->{id}]},
        destination => $jobs->register_file("$output")->{id},
    });
    my $open = sub { Convert::Pheno::HTTP::Projects::open($jobs, "$file") };
    ok($open->()->{files}{source}[0]{directory}, 'table directory reopens as a directory');
    $output->remove_tree;
    $source->remove_tree;
    $source->spew_utf8("not a directory");
    is_deeply([map { $_->{role} } @{$open->()->{missing}}], [qw(source destination)],
        'file replacing a directory and missing destination both require reselection');
    $output->touch;
    ok(!$open->()->{destination}, 'a file replacing the destination cannot be reused as a directory');
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$file", {settings => $settings, destination => $file_id}) };
    like($@, qr/destination must be a directory/, 'a project cannot target an ordinary file');

    my $saved = decode_json($file->slurp_raw);
    for my $bad (
        { format => 'other' }, { version => 2 }, { settings => [] }, { sources => [] },
        { runs => [undef] }, { sources => { 'bad role' => [] } }, { sources => { source => 'file' } },
        map { +{ sources => { source => [$_] } } } ('file', {}, {path => []}, {path => "a\0b"})
    ) {
        $file->spew_raw(encode_json({%$saved, %$bad}));
        eval { $open->() };
        like($@, qr/Unsupported Convert-Pheno project|Invalid (?:project|path)/, 'cannot open invalid manifest');
    }
};

subtest 'unusable project paths do not result in partial saves' => sub {
    my $project = $tmp->child('missing', 'example.cpheno');
    for my $bad (undef, [], "$project") {
        eval { Convert::Pheno::HTTP::Projects::save($jobs, $bad, {settings => $settings}) };
        like($@, qr/project filename|location is unavailable/, 'invalid or missing destination');
    }
    eval { Convert::Pheno::HTTP::Projects::open($jobs, "$project") };
    like($@, qr/Select a project/, 'missing manifest');
    my $large = $tmp->child('large.cpheno');
    $large->spew_raw(' ' x (4194304 + 1));
    eval { Convert::Pheno::HTTP::Projects::open($jobs, "$large") };
    like($@, qr/4 MiB/, 'reject oversized manifest before decoding');
    my $folder = $jobs->register_file("$root")->{id};
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$tmp/folder.cpheno",
        {settings => $settings, files => {source => [$folder]}}) };
    like($@, qr/Managed input must be a file/, 'project does not copy an entire service directory');
};

subtest 'managed inputs keep the table name through save and Save As' => sub {
    my $project = $tmp->child('example.cpheno');
    my @tables = map { $root->child("$_.csv") } qw(PERSON MEASUREMENT);
    $_->spew_raw("person_id\n1\n") for @tables;
    my $data = {
        settings => {conversion => 'omop2bff', options => {}, output => {}},
        files => {source => [map { $jobs->register_file("$_")->{id} } @tables]},
    };
    for my $file ($project, $tmp->child('copy.cpheno')) {
        Convert::Pheno::HTTP::Projects::save($jobs, "$file", $data);
        my $opened = Convert::Pheno::HTTP::Projects::open($jobs, "$file");
        my $sources = $opened->{files}{source};
        is_deeply([map {$_->{filename}} @$sources], [qw(PERSON.csv MEASUREMENT.csv)],
            'the reader can still recognize the table names');
        $data->{files}{source} = [map {$_->{id}} @$sources];
    }
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$project", {%$data, destination => 'expired'}) };
    like($@, qr/expired file selection/, 'reject stale destination after preparing input copies');
    my @snapshots = path("$project.data")->children;
    is(scalar @snapshots, 1, 'a failed save leaves no extra copies of the data');
};

subtest 'the original mapping can be replaced by an edited snapshot' => sub {
    my $file = $tmp->child('edit.cpheno');
    my $data = {settings => $settings, files => {mapping => ['expired']}, mapping => "mappingVersion: 2\n"};
    Convert::Pheno::HTTP::Projects::save($jobs, "$file", $data);
    my $entry = Convert::Pheno::HTTP::Projects::open($jobs, "$file");
    is($entry->{mapping}, $data->{mapping}, 'editor text does not depend on the old file');
    delete $data->{mapping};
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$file", $data) };
    like($@, qr/expired file selection/, 'a mapping without editor text needs an active selection');
    my $mapping = path($jobs->resolve_grant($entry->{files}{mapping}[0]{id}));
    $mapping->remove;
    eval { Convert::Pheno::HTTP::Projects::open($jobs, "$file") };
    like($@, qr/Missing project data: .*mapping\.yaml/, 'a lost edit is not replaced with the original mapping');
};

subtest 'linked projects and mapping snapshots require a fresh selection' => sub {
    my $file = $tmp->child('original.cpheno');
    my $data = {settings => $settings, mapping => "mappingVersion: 2\n"};
    my $link = $tmp->child('link.cpheno');
    Convert::Pheno::HTTP::Projects::save($jobs, "$file", $data);
    plan skip_all => 'file symlinks unavailable' unless eval { symlink "$file", "$link" };
    eval { Convert::Pheno::HTTP::Projects::open($jobs, "$link") };
    like($@, qr/Select a project/, 'cannot reopen a link as the original manifest');
    eval { Convert::Pheno::HTTP::Projects::save($jobs, "$link", $data) };
    like($@, qr/location is unavailable/, 'saving through a linked manifest is rejected');
    my $saved = decode_json($file->slurp_raw);
    my $snapshot = $tmp->child($saved->{mapping});
    $snapshot->remove;
    symlink "$input", "$snapshot" or die $!;
    eval { Convert::Pheno::HTTP::Projects::open($jobs, "$file") };
    like($@, qr/Missing project data/, 'a link cannot replace the saved editor contents');
    my $other = $tmp->child('other.cpheno');
    SKIP: {
        skip 'directory symlinks unavailable', 1 unless eval { symlink "$file.data", "$other.data" };
        eval { Convert::Pheno::HTTP::Projects::save($jobs, "$other", $data) };
        like($@, qr/data folder must not be a symbolic link/, 'Save As never writes into another project through a link');
    }
};

subtest 'reject unusable jobs before queueing' => sub {
    my %request = (conversion => 'csv2bff', input => { files => {source => [$file_id]} });
    for my $case (
        [[], qr/Request must be an object/],
        [{%request, other => 1}, qr/Unknown job field/],
        [{%request, reportExamples => 1}, qr/must be a boolean/],
        [{%request, reportExamples => JSON::XS::true}, qr/Enable the conversion report/],
        [{%request, reportExamples => JSON::XS::true, options => {}}, qr/Enable the conversion report/],
        [{%request, destination => $file_id}, qr/must be a directory/],
        map { [{%request, conversion => $_}, qr/Unknown conversion/] } undef, [], 'invalid',
    ) {
        my ($data, $expected) = @$case;
        eval { $jobs->submit($data) };
        like($@, $expected, 'job rejected before starting a worker');
    }
    for my $input (undef, {files => []}, {data => [], files => {}}) {
        eval { $jobs->submit({%request, input => $input}) };
        like($@, qr/Provide JSON data or selected input files/, 'choose either data or files');
    }
    eval { $jobs->submit({%request, input => {files => {source => $file_id}}}) };
    like($@, qr/must be an array/, 'source file list is required');
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = "$tmp";
    eval { $jobs->submit({%request, conversion => 'csv2omop'}) };
    like($@, qr/ohdsi\.db/i, 'a mandatory missing resource prevents queueing');
    is_deeply($jobs->list, [], 'invalid requests create no history');
};

subtest 'mapping preview needs tabular input and a dictionary only for REDCap' => sub {
    my %sample = (profile => 'csv', text => 'mappingVersion: 2', source => $file_id);
    my $dir_id = $jobs->register_file("$tmp")->{id};
    for my $bad (undef, {profile => undef}, {profile => []}, {profile => 'fhir'}, {text => undef}, {text => {}},
        {text => ''}, {text => 'x' x 1048577}, {options => []}) {
        eval { $jobs->preview_mapping(defined $bad ? { %sample, %$bad } : undef) };
        like($@, qr/Provide a tabular mapping/, 'invalid preview request');
    }
    for my $case (
        [{unknown => 1}, qr/Unknown sample field/],
        [{reportExamples => 'true'}, qr/must be a boolean/],
        [{dictionary => $file_id}, qr/does not need a REDCap dictionary/],
        [{profile => 'redcap'}, qr/Select a REDCap dictionary/],
        [{profile => 'redcap', dictionary => $dir_id}, qr/CSV or TSV file for dictionary/],
        [{source => $dir_id}, qr/CSV or TSV file for source/],
    ) {
        eval { $jobs->preview_mapping({%sample, %{$case->[0]}}) };
        like($@, $case->[1], 'preview identifies the incorrect input');
    }
};

subtest 'saved mapping text and headers must be valid' => sub {
    for my $bad (undef, {}, 'x' x 1048577) {
        eval { $jobs->save_mapping($bad) };
        like($@, qr/Mapping text/, 'refuse missing, structured or oversized editor content');
    }
    for my $headers ([undef], ['id', {}], ['id', '']) {
        eval { $jobs->save_mapping('mappingVersion: 2', 'csv', $headers) };
        like($@, qr/column names/, 'invalid headers are rejected before creating a mapping file');
    }
    for my $bad ([undef, ['id']], [[], ['id']], ['omop', ['id']], ['csv', {}], ['redcap', []]) {
        eval { $jobs->save_mapping('mappingVersion: 2', @$bad) };
        like($@, qr/CSV or REDCap/, 'checking a mapping requires both a tabular profile and source columns');
    }
};

subtest 'an exported result can become input to another conversion' => sub {
    # Keep real file execution and publication, controlling only when a worker starts.
    no warnings 'redefine';
    my $defer;
    local *Convert::Pheno::HTTP::Jobs::_start_worker = sub {
        my ($service, $id, $dir) = @_;
        $service->perform("$dir") unless $defer;
        return 1;
    };
    my $destination = $tmp->child('exports');
    $destination->mkpath;
    my $source = $jobs->register_file('t/fixtures/csv/in/csv_data.csv');
    my $mapping = $jobs->register_file('t/fixtures/csv/in/csv_mapping.yaml');
    my %request = (
        conversion => 'csv2bff', input => {files => {source => [$source->{id}], mapping => [$mapping->{id}]}},
        options => {separator => ',', term_audit => 'xlsx'}, destination => $jobs->register_file("$destination")->{id},
    );
    my $id = $jobs->submit(\%request)->{id};
    my $result = $jobs->status($id);
    is($result->{status}, 'completed', 'worker published a CSV conversion') or diag $result->{message};
    my $journal = $root->child($id, 'publication.json');
    $journal->touch;
    is($jobs->status($id)->{status}, 'running', 'readers wait for the publication journal to be cleared');
    $journal->remove;
    my $output = path($result->{directory});
    my ($file) = $jobs->artifact($id, 'individuals');
    is($jobs->preview($id, 'term-audit')->{kind}, 'xlsx', 'audit workbook has a spreadsheet preview, not raw binary');
    my %review = (%request, reviewOf => $id);
    eval { $jobs->submit({%review, output => {entities => ['individuals']}}) };
    like($@, qr/settings changed/, 'a review cannot change the output selection');
    my $as_directory = {source => [$jobs->register_file("$output")->{id}], mapping => [$mapping->{id}]};
    eval { $jobs->submit({%review, input => { files => $as_directory }}) };
    like($@, qr/same inputs/, 'a directory is not interchangeable with the reviewed source');

    $defer = 1;
    my $reuse = $jobs->register_file("$file");
    my $next = $jobs->submit({conversion => 'bff2pxf', input => {files => {source => [$reuse->{id}]}}})->{id};
    eval { $jobs->artifact($next, 'pxf') };
    like($@, qr/no completed outputs/, 'a running conversion has no accessible output');
    eval { $jobs->delete_files($id) };
    like($@, qr/Another active run/, 'deletion waits for a conversion that reads a previous result');
    ok(-f $file, 'input remains available to the next worker');
    ok($jobs->perform("$root/$next"), 'the next worker can use the exported file');
    eval { $jobs->submit({%review, reviewOf => $next}) };
    like($@, qr/terminology audit/, 'a completed run without an audit cannot be reviewed');
    $file->spew_raw('[]');
    eval { $jobs->artifact($id, 'individuals') };
    like($@, qr/missing or changed/, 'a modified result cannot be downloaded as the original');
    $file->remove;
    eval { $jobs->artifact($id, 'individuals') };
    like($@, qr/missing or changed/, 'a removed result is reported');
    ok($jobs->delete_files($id)->{deletedFromDisk}, 'remaining owned results can be deleted');
    ok(!-d $output && -d $destination && -d $root->child($next), 'only the first run and its export were deleted');
    $jobs->delete_files($next);
};

subtest 'a worker startup failure removes the request, not the input' => sub {
    no warnings 'redefine';
    local *Convert::Pheno::HTTP::Jobs::_start_worker = sub { return };
    my $id = $jobs->submit({conversion => 'csv2bff', input => {files => {source => [$file_id]}}})->{id};
    is($jobs->status($id)->{status}, 'failed', 'a worker which did not start cannot leave a running job');
    ok(!-e $root->child($id, 'request.json') && -f $input, 'cleans up request only');
    eval { $jobs->preview_mapping({profile => 'csv', source => $file_id, text => 'mappingVersion: 2'}) };
    like($@, qr/Unable to start the sample conversion/, 'preview also reports a failed launch');
    $jobs->delete_files($id);
};

subtest 'workers read table packages without treating folders as ordinary files' => sub {
    no warnings 'redefine';
    local *Convert::Pheno::HTTP::Jobs::_start_worker = sub { 1 };
    my $dir = $jobs->register_file('t/fixtures/pcornet/7.0/in');
    my $preview = $jobs->input_preview($dir->{id});
    like($preview->{text}, qr/DEMOGRAPHIC\.csv/, 'the folder lists the selected tables');
    ok(!$preview->{truncated}, 'small directory preview is complete');
    my $request = { conversion => 'pcornet2bff', input => {files => {source => [$dir->{id}]}} };
    my $id = $jobs->submit($request)->{id};
    ok($jobs->perform("$root/$id"), 'a directory can be used as input') or diag $jobs->status($id)->{message};
    is_deeply($jobs->status($id)->{fingerprints}, [], 'no misleading single-file fingerprint');
    $jobs->delete_files($id);

    my $linked = $tmp->child('linked-tables'); $linked->mkpath;
    if (eval { symlink "$input", $linked->child('DEMOGRAPHIC.csv') }) {
        $request->{input}{files}{source} = [$jobs->register_file("$linked")->{id}];
        my $bad = $jobs->submit($request)->{id};
        ok(!$jobs->perform("$root/$bad"), 'linked table is rejected');
        like($jobs->status($bad)->{message}, qr/symbolic links/);
        $jobs->delete_files($bad);
    }
};

subtest 'running a review requires the same source, not the same mapping' => sub {
    no warnings 'redefine';
    local *Convert::Pheno::HTTP::Jobs::_start_worker = sub { 1 };
    my $copy = $tmp->child('input.csv');
    path('t/fixtures/csv/in/csv_data.csv')->copy($copy);
    my $mapping = path('t/fixtures/csv/in/csv_mapping.yaml');
    my $files = { source => [$jobs->register_file("$copy")->{id}], mapping => [$jobs->register_file("$mapping")->{id}] };
    my %request = ( conversion => 'csv2bff', input => { files => $files },
        options => { separator => ',', term_audit => 'tsv' } );
    my $id = $jobs->submit(\%request)->{id};
    eval { $jobs->submit({%request, reviewOf => $id}) };
    like( $@, qr/completed run/, 'cannot review a running conversion' );
    ok( $jobs->perform("$root/$id"), 'first conversion' );
    my %review = ( %request, reviewOf => $id );
    for my $change (
        [{conversion => 'csv2pxf'}, qr/settings changed/],
        [{options => {}}, qr/settings changed/],
        [{input => {files => {source => $files->{source}}}}, qr/same inputs/],
        [{input => {files => {%$files, dictionary => [$file_id]}}}, qr/same inputs/],
    ) {
        eval { $jobs->submit({%review, %{$change->[0]}}) };
        like($@, $change->[1], 'mismatched review rejected before starting a worker');
    }
    $files->{mapping} = [$jobs->save_mapping($mapping->slurp_utf8 . "\n# reviewed\n")->{id}];
    my $second = $jobs->submit(\%review)->{id};
    ok( $jobs->perform("$root/$second"), 'a reviewed mapping can replace the original' );
    is( $jobs->status($second)->{reviewOf}, $id, 'review keeps the link to the original' );
    {
        my $run = $jobs->submit(\%review)->{id};
        local *Convert::Pheno::HTTP::Jobs::copy = sub { return };
        ok(!$jobs->perform("$root/$run"), 'a missing mapping snapshot stops the conversion');
        like($jobs->status($run)->{message}, qr/Cannot snapshot mapping/);
        $jobs->delete_files($run);
    }

    for my $change ('modified', 'directory', 'removed') {
        my $run = $jobs->submit(\%review)->{id};
        if ( $change eq 'modified' ) { $copy->append_raw("\n") }
        else { $copy->remove; $copy->mkpath if $change eq 'directory' }
        ok( !$jobs->perform("$root/$run"), "reject a source $change after submission" );
        my $status = $jobs->status($run);
        like( $status->{message}, qr/changed since|no longer available/, 'user must reselect or start a new conversion' );
        ok( !-e $status->{outputDirectory} && !-e $root->child($run,'request.json'), 'no output or request retained' );
        $jobs->delete_files($run);
        $copy->remove_tree if -d $copy;
        path('t/fixtures/csv/in/csv_data.csv')->copy($copy);
    }
    $jobs->delete_history($id);
    eval { $jobs->submit(\%review) };
    like( $@, qr/terminology audit/, 'removed history is not available for review' );
    $jobs->delete_files($_) for $second, $id;
};

subtest 'a planned destination is not owned until the worker publishes there' => sub {
    no warnings 'redefine';
    local *Convert::Pheno::HTTP::Jobs::_start_worker = sub { 1 };
    my $folder = $tmp->child('deliveries'); $folder->mkpath;
    my %request = ( conversion => 'pxf2bff', input => { data => { id => 'example', subject => { id => 'A' } } },
        destination => $jobs->register_file("$folder")->{id} );
    my $queued = $jobs->submit(\%request)->{id};
    $folder->remove_tree;
    ok( !$jobs->perform("$root/$queued"), 'the selected destination disappeared before export' );
    like( $jobs->status($queued)->{message}, qr/Output destination changed/, 'reports the missing destination' );
    ok( !-e $folder && !-d $root->child($queued, 'staging'), 'no folder recreated and no partial results' );
    $jobs->delete_files($queued);
    $folder->mkpath;
    for my $prefix ( '', '.' ) {
        my $id = $jobs->submit(\%request)->{id};
        my $existing = $folder->child($prefix . 'convert-pheno-' . $id);
        $existing->mkpath;
        ok( !$jobs->perform("$root/$id"), 'cannot publish into a pre-existing directory' );
        like( $jobs->status($id)->{message}, qr/Output .*already exists/, 'reports the collision' );
        ok( !-e $root->child($id, 'staging'), 'failed worker removed temporary files' );
        $jobs->delete_files($id);
        ok( -d $existing, 'deleting a failed run leaves the pre-existing directory alone' );
    }
    my $id = $jobs->submit(\%request)->{id};
    {
        local *Convert::Pheno::HTTP::Jobs::copy = sub { return };
        ok( !$jobs->perform("$root/$id"), 'failed export copy' );
    }
    ok( !-e $folder->child(".convert-pheno-$id") && !-e $folder->child("convert-pheno-$id"),
        'copy failure leaves neither partial staging nor a final export' );
    # Normally poll() reaps the worker and processes this journal. Here
    # exercise the equivalent recovery after restarting the supervisor.
    $jobs->shutdown;
    $jobs = Convert::Pheno::HTTP::Jobs->new(root => "$root", worker => 'api/perl/worker.pl');
    ok( !-e $root->child($id, 'publication.json'), 'failed copy journal recovered' );
    is( $jobs->status($id)->{status}, 'failed', 'no output published on recovery' );
    $jobs->delete_files($id);
    eval { $jobs->resolve_grant($file_id) };
    like( $@, qr/expired file selection/, 'a selection cannot be reused after restart' );
    $file_id = $jobs->register_file("$input")->{id};
};

subtest 'a file selection does not authorize the containing folder or another location' => sub {
    my $selected = $tmp->child('selected');
    $selected->mkpath;
    my $file = $selected->child('input.csv');
    $file->spew_raw("id\nA\n");
    my $handle = $jobs->register_file("$file")->{id};
    $file->remove;
    $file->mkpath;
    eval { $jobs->resolve_grant($handle) };
    like($@, qr/selection|changed/, 'a directory cannot take the place of a selected file');
    $file->remove_tree;
    my $other = $tmp->child('elsewhere');
    $other->mkpath;
    $other->child('input.csv')->spew_raw("id\nB\n");
    $selected->remove_tree;
    SKIP: {
        skip 'directory symlinks unavailable', 1 unless eval { symlink "$other", "$selected" };
        eval { $jobs->resolve_grant($handle) };
        like($@, qr/changed/, 'replacing the parent must not redirect the file selection');
        unlink $selected or die $!;
    }
};

subtest 'a stale selection must be renewed' => sub {
    for my $bad (undef, [], '') {
        eval { $jobs->register_file($bad) };
        like($@, qr/Select an existing file/, 'registration needs a path');
        eval { $jobs->resolve_grant($bad) };
        like($@, qr/Unknown or expired file/, 'selection needs an ID');
    }
    $input->remove;
    eval { $jobs->resolve_grant($file_id) };
    like($@, qr/no longer available/, 'reports when an input disappeared');
    eval { $jobs->register_file("$input") };
    like($@, qr/unavailable/, 'cannot register a missing file');
    $jobs->shutdown;
    for my $method (qw(update_settings preview_mapping submit)) {
        eval { $jobs->$method({}) };
        like($@, qr/service has stopped/, "rejects $method during shutdown");
    }
};

done_testing;
