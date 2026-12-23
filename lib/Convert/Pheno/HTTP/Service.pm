package Convert::Pheno::HTTP::Service;

use strict;
use warnings;

use File::Basename qw(dirname);
use File::Spec::Functions qw(catfile);
use JSON::XS;
use MIME::Base64 qw(encode_base64);
use Path::Tiny qw(path);
use Scalar::Util qw(blessed looks_like_number refaddr);
use Text::CSV_XS;
use DBI;
use DBD::SQLite::Constants qw(SQLITE_OPEN_READONLY);

use Convert::Pheno;
use Convert::Pheno::DB::Bundle qw(bundle_manifest bundled_database_path);
use Convert::Pheno::DB::SQLite qw(identifier_predicate identifier_bindings identifier_curie);
use Convert::Pheno::Execution::Files qw(execute_file_conversion);
use Convert::Pheno::IO::CSVHandler qw(get_headers);
use Convert::Pheno::OMOP::Definitions qw(omop_headers_for @omop_supported_tables);
use Convert::Pheno::Operations qw(
  conversion_spec
  is_http_conversion
  is_public_conversion
  public_conversions
  registry_metadata
);

use Exporter 'import';
our @EXPORT_OK = qw(catalog execute execute_files health is_service_error lookup_omop_concept search_terms);

my $JSON = JSON::XS->new->canonical->pretty;

sub lookup_omop_concept {
    my ($id) = @_;
    _throw(422, 'invalid_concept_id', 'Provide a non-negative OMOP concept ID')
      unless defined($id) && !ref($id) && $id =~ /\A\d{1,10}\z/ && $id <= 2147483647;
    return {state => 'not_assigned', message => 'OMOP concept ID 0 means no matching concept was assigned.'} if $id == 0;
    my ($available, undef, $paths) = _availability(['ohdsi'], {});
    return {state => 'unavailable', message => 'The OHDSI database is not installed.'} unless $available;
    my $rows = _inspect_terms('ohdsi', $paths->{ohdsi}, 'concept_id', $id);
    return {state => 'unavailable', message => 'The installed OHDSI database could not be queried.'}
      if !$rows || @$rows > 1;
    return @$rows ? {state => 'found', concept => $rows->[0], database => 'ohdsi'}
      : {state => 'not_found', message => 'No matching concept in the installed OHDSI database.'};
}

# Interactive inspection is deliberately separate from conversion matching.
# A prefix result is not an accepted match or a recommended crosswalk.
sub search_terms {
    my ($request) = @_;
    _throw(422, 'invalid_request', 'Provide a database, column and search text')
      unless ref($request) eq 'HASH' && !grep { !defined || ref } @{$request}{qw(database column query)};
    my ($db, $column, $query) = @{$request}{qw(database column query)};
    _throw(422, 'invalid_request', 'Choose a bundled terminology database')
      unless $db =~ /\A[a-z0-9_]+\z/ && exists bundle_manifest($Convert::Pheno::share_dir)->{databases}{$db};
    _throw(422, 'invalid_request', 'Choose a label, code or OMOP concept ID')
      unless $column eq 'label' || $column eq 'id' || ($db eq 'ohdsi' && $column eq 'concept_id');
    $query =~ s/^\s+|\s+$//g;
    _throw(422, 'invalid_request', 'Enter a search term of up to 256 characters')
      unless length($query) && length($query) <= 256 && $query !~ /[\x00-\x1f]/;
    _throw(422, 'invalid_concept_id', 'Enter a numeric OMOP concept ID')
      if $column eq 'concept_id' && ($query !~ /\A[0-9]{1,10}\z/ || $query > 2147483647);
    my $file = $db eq 'ohdsi' ? (_availability(['ohdsi'], {}))[2]->{ohdsi}
      : bundled_database_path($Convert::Pheno::share_dir, $db);
    _throw(503, 'missing_resource', 'This terminology database is not installed') unless $file && -f $file;
    my $rows = _inspect_terms($db, $file, $column, $query);
    _throw(503, 'resource_error', 'The selected database could not be queried') unless $rows;
    my $more = @$rows > 25;
    pop @$rows if $more;
    for my $row (@$rows) {
        my $curie = identifier_curie( $db, $row->{id}, $row->{vocabulary_id} );
        $row->{curie} = $curie if defined $curie;
    }
    return { database => $db, rows => $rows, truncated => $more ? JSON::XS::true : JSON::XS::false };
}

sub _inspect_terms {
    my ($db, $file, $column, $query) = @_;
    my ($dbh, $rows);
    my $ok = eval {
        $dbh = DBI->connect("dbi:SQLite:dbname=$file", '', '', {
            sqlite_open_flags => SQLITE_OPEN_READONLY, RaiseError => 1, PrintError => 0,
            AutoCommit => 1, sqlite_unicode => 1,
        });
        $dbh->sqlite_busy_timeout(1000);
        my $table = $dbh->quote_identifier(uc($db) . '_table');
        my @fields = qw(label id);
        if ($db eq 'ohdsi') {
            my %columns = map { lc($_->{name}) => 1 } @{$dbh->selectall_arrayref("PRAGMA table_info($table)", {Slice => {}})};
            die 'Missing concept columns' if grep { !$columns{$_} } qw(concept_id label id);
            push @fields, grep { $columns{$_} } qw(concept_id vocabulary_id domain_id concept_class_id standard_concept valid_start_date valid_end_date invalid_reason);
        }
        my $where = $column eq 'concept_id' ? 'concept_id = ?' : 'id = ? COLLATE NOCASE';
        my @bindings;
        if ($column eq 'label') {
            # Treat user-entered wildcards literally. The NOCASE index can
            # serve the prefix range and the ordering, even for large OHDSI.
            $query =~ s/([!%_])/!$1/g;
            $query .= '%';
            $where = q{label LIKE ? ESCAPE '!' ORDER BY label COLLATE NOCASE};
        }
        # A bare OHDSI code may be explored across vocabularies, but a
        # qualified ID from the audit must only show its own vocabulary.
        if ($column eq 'id' && $query =~ /:/) {
            $where = identifier_predicate($db);
            @bindings = identifier_bindings($db, $query);
        }
        else {
            @bindings = ($query);
        }
        $rows = @bindings
          ? $dbh->selectall_arrayref('SELECT '.join(', ', @fields)." FROM $table WHERE $where LIMIT 26", {Slice => {}}, @bindings)
          : [];
        1;
    };
    $dbh->disconnect if $dbh;
    return $ok ? $rows : undef;
}

sub health {
    return {
        ok   => JSON::XS::true,
        data => {
            status => 'ok',
            engine => 'perl',
            version => $Convert::Pheno::VERSION,
        },
    };
}

sub catalog {
    my $metadata = registry_metadata();
    my $omop_headers = omop_headers_for('5.5');
    my %concept_fields = map { $_ => 1 }
      grep { /(?:\A|_)concept_id(?:_[12])?\z/ } map { @$_ } values %$omop_headers;
    my @conversions;

    for my $name ( @{ public_conversions() } ) {
        next unless is_http_conversion($name);
        my $spec = conversion_spec($name);
        my $source = $metadata->{formats}{ $spec->{source} } || {};
        my $target = $metadata->{formats}{ $spec->{target} } || {};
        # Source-profile maturity is not the maturity of the HTTP interface.
        # A route may override its source designation; unmarked routes get no badge.
        my $maturity = $spec->{maturity} // $source->{maturity};
        my @required = _required_resources( $name, $metadata );
        my ( $available, $reason ) = _availability( \@required, $metadata );
        my @option_names = _applicable_options( $name, $spec, $metadata );
        my $input = _conversion_input_definition( $spec, $metadata );
        my @options = map {
            +{ name => $_, %{ _option_definition($_, $spec, $metadata) } }
        } @option_names;
        # OMOP preserves extension-based separators unless explicitly overridden.
        delete $_->{default} for grep { $spec->{source} eq 'omop' && $_->{name} eq 'separator' } @options;
        # An unset version allows source detection and mapping-file defaults.
        delete $_->{default} for grep { $_->{name} =~ /_version$/ } @options;
        $_->{values} = [grep { $_ ne 'CDM_SOURCE' } @omop_supported_tables] for grep { $_->{name} eq 'omop_tables' } @options;
        push @options, {name=>'stream', %{$metadata->{option_definitions}{stream}}}
          if $spec->{streaming};

        push @conversions, {
            id          => $name,
            omopConceptFields => [sort keys %concept_fields],
            label       => ( $source->{label} || $spec->{source} ) . ' to '
              . ( $target->{label} || $spec->{target} ),
            source      => {
                id         => $spec->{source},
                label      => $source->{label} || $spec->{source},
                kind       => $source->{kind} || 'json',
                inputShape => $source->{inputShape} || 'A JSON object',
            },
            target      => {
                id    => $spec->{target},
                label => $target->{label} || $spec->{target},
                kind  => $target->{kind} || 'json',
                ( $target->{output_version} ? ( defaultVersion => $target->{output_version}{default} ) : () ),
            },
            ( defined $maturity ? ( maturity => $maturity ) : () ),
            options     => \@options,
            streaming   => $spec->{streaming} ? JSON::XS::true : JSON::XS::false,
            input       => {
                transports => [ @{ $input->{transports} || ['json'] } ],
                files      => [ map { _public_file_definition($_) }
                    @{ $input->{files} || [] } ],
            },
            entities    => {
                default   => [ @{ $spec->{entities}{default} } ],
                supported => [ @{ $spec->{entities}{supported} } ],
            },
            resources   => \@required,
            available   => $available ? JSON::XS::true : JSON::XS::false,
            ( $reason ? ( unavailableReason => $reason ) : () ),
        };
    }

    return {
        ok   => JSON::XS::true,
        data => \@conversions,
        meta => { count => scalar @conversions },
    };
}

sub execute {
    my ( $conversion, $request, $delivery ) = @_;

    my ( $spec, $metadata, $output, $options ) =
      _validate_request( $conversion, $request, allow_input => 1 );
    my $input = $request->{input};
    _throw( 422, 'invalid_request', "Request field 'input' must be an object" )
      unless ref($input) eq 'HASH';
    _throw( 422, 'invalid_request', "Request field 'input.data' is required" )
      unless exists $input->{data};
    for my $key ( keys %{$input} ) {
        _throw( 422, 'invalid_request', "Unsupported key '$key' in 'input'" )
          unless $key eq 'data';
    }
    _reject_path_values( $input->{data}, 'input.data' );
    _throw( 422, 'invalid_request',
        "Request field 'input.data' must be a JSON object or array" )
      unless ref( $input->{data} ) eq 'HASH' || ref( $input->{data} ) eq 'ARRAY';

    return _execute_arguments(
        $conversion, $spec, $metadata,
        { method => $conversion, data => $input->{data}, %{$output}, %{$options} },
        {}, $delivery,
    );
}

sub execute_files {
    my ( $conversion, $request, $files, $arg ) = @_;
    $request ||= {};
    $arg     ||= {};
    my ( $spec, $metadata, $output, $options ) =
      _validate_request( $conversion, $request, allow_input => 0 );
    _throw( 422, 'invalid_request', 'Uploaded files must be grouped by role' )
      unless ref($files) eq 'HASH';

    my $definition = _conversion_input_definition( $spec, $metadata );
    _throw( 422, 'invalid_request', "Conversion <$conversion> does not accept file uploads" )
      unless grep { $_ eq 'multipart' } @{ $definition->{transports} || [] };

    my %known = map { $_->{name} => $_ } @{ $definition->{files} || [] };
    for my $role ( keys %{$files} ) {
        _throw( 422, 'invalid_request', "Unsupported upload role '$role' for conversion <$conversion>" )
          unless $known{$role};
        _throw( 422, 'invalid_request', "Upload role '$role' must contain an array" )
          unless ref( $files->{$role} ) eq 'ARRAY';
    }

    my ( %file_arguments, %display_paths );
    for my $role_definition ( @{ $definition->{files} || [] } ) {
        my $role    = $role_definition->{name};
        my $uploads = $files->{$role} || [];
        _throw( 422, 'invalid_request', "Required upload role '$role' is missing" )
          if $role_definition->{required} && !@{$uploads};
        my $maximum = $role_definition->{maximum} || ( $role_definition->{multiple} ? 128 : 1 );
        _throw( 422, 'invalid_request', "Upload role '$role' accepts at most $maximum file(s)" )
          if @{$uploads} > $maximum;

        for my $upload ( @{$uploads} ) {
            _throw( 422, 'invalid_request', "Upload role '$role' contains an invalid file" )
              unless ref($upload) eq 'HASH'
              && defined $upload->{path}
              && (-f $upload->{path} || ($arg->{native} && -d $upload->{path}
                  && $role eq 'source' && $spec->{source} =~ /\A(?:omop|i2b2|pcornet|sentinel|cbioportal)\z/))
              && defined $upload->{filename} && !ref( $upload->{filename} );
            _throw( 422, 'invalid_request', "File <$upload->{filename}> is not accepted for upload role '$role'" )
              unless -d $upload->{path} || _accepted_filename( $upload->{filename}, $role_definition->{accept} );
            $display_paths{ $upload->{path} } = $upload->{filename};
        }

        next unless @{$uploads};
        my $argument = $role_definition->{argument};
        if ( $role_definition->{multiple} ) {
            $file_arguments{$argument} = [ map { $_->{path} } @{$uploads} ];
        }
        else {
            $file_arguments{$argument} = $uploads->[0]{path};
        }
    }

    my %normalized_options = %{$options};
    $normalized_options{sep} = delete $normalized_options{separator}
      if exists $normalized_options{separator};
    my $audit = delete $normalized_options{term_audit};
    if ( defined $audit && $audit ne 'none' ) {
        my $workspace = $arg->{workspace};
        _throw( 500, 'infrastructure_error', 'The upload workspace is unavailable' )
          unless defined $workspace && -d $workspace;
        $normalized_options{term_audit_file} = "$workspace/term-audit.$audit";
    }
    $normalized_options{schema_file} =
      catfile( $Convert::Pheno::share_dir, 'schema', 'mapping-v2.json' )
      if $file_arguments{mapping_file};

    return _execute_arguments(
        $conversion, $spec, $metadata,
        {
            method      => $conversion,
            in_textfile => 1,
            %file_arguments,
            %{$output},
            %normalized_options,
        },
        \%display_paths, $arg,
    );
}

sub _validate_request {
    my ( $conversion, $request, %arg ) = @_;
    _throw( 404, 'unknown_conversion', "Unknown conversion <$conversion>" )
      unless is_public_conversion($conversion) && is_http_conversion($conversion);
    _throw( 422, 'invalid_request', 'Request body must be a JSON object' )
      unless ref($request) eq 'HASH';

    my %root_allowed = map { $_ => 1 } qw(output options);
    $root_allowed{input} = 1 if $arg{allow_input};
    for my $key ( keys %{$request} ) {
        _throw( 422, 'invalid_request', "Unsupported request field '$key'" )
          unless $root_allowed{$key};
    }

    my $output  = exists $request->{output}  ? $request->{output}  : {};
    my $options = exists $request->{options} ? $request->{options} : {};
    _throw( 422, 'invalid_request', "Request field 'output' must be an object" )
      unless ref($output) eq 'HASH';
    _throw( 422, 'invalid_request', "Request field 'options' must be an object" )
      unless ref($options) eq 'HASH';

    my $spec     = conversion_spec($conversion);
    my $metadata = registry_metadata();
    my %allowed_output = $spec->{target} eq 'beacon'
      ? map { $_ => 1 } qw(entities derived_entity_overrides)
      : ();
    for my $key ( keys %{$output} ) {
        _throw( 422, 'invalid_request',
            "Option '$key' is not applicable to conversion <$conversion>" )
          unless $allowed_output{$key};
    }
    if ( $spec->{target} eq 'beacon' ) {
        if ( exists $output->{entities} ) {
            _throw( 422, 'invalid_request', "Output field 'entities' must be an array" )
              unless ref( $output->{entities} ) eq 'ARRAY';
            my %supported = map { $_ => 1 } @{ $spec->{entities}{supported} };
            for my $entity ( @{ $output->{entities} } ) {
                _throw( 422, 'invalid_request', "Unsupported BFF entity '$entity' for conversion <$conversion>" )
                  unless defined $entity && !ref($entity) && $supported{$entity};
            }
            _throw( 422, 'invalid_request', "At least one BFF entity must be requested" )
              unless @{ $output->{entities} };
        }
        if ( exists $output->{derived_entity_overrides} ) {
            _throw( 422, 'invalid_request',
                "Output field 'derived_entity_overrides' must be an object" )
              unless ref( $output->{derived_entity_overrides} ) eq 'HASH';
        }
    }

    my %allowed_options = map { $_ => 1 }
      _applicable_options( $conversion, $spec, $metadata );
    $allowed_options{stream}=1 if $spec->{streaming};
    $allowed_options{test} = 1; # deterministic fixture mode; not advertised by the UI catalog
    for my $key ( keys %{$options} ) {
        _throw( 422, 'invalid_request',
            "Option '$key' is not applicable to conversion <$conversion>" )
          unless $allowed_options{$key};
        _validate_option( $key, $options->{$key}, $metadata, $spec );
    }

    my @required = _required_resources( $conversion, $metadata );
    push @required, 'ohdsi' if $spec->{source} eq 'omop' && $options->{ohdsi_db};
    my ( $available, $reason, $resource_paths ) =
      _availability( \@required, $metadata );
    _throw( 503, 'resource_unavailable', $reason ) unless $available;

    return ( $spec, $metadata, $output, $options );
}

sub _execute_arguments {
    my ( $conversion, $spec, $metadata, $arguments, $display_paths, $delivery ) = @_;
    my @required = _required_resources( $conversion, $metadata );
    push @required, 'ohdsi' if $spec->{source} eq 'omop' && $arguments->{ohdsi_db};
    my ( $available, $reason, $resource_paths ) =
      _availability( \@required, $metadata );
    _throw( 503, 'resource_unavailable', $reason ) unless $available;

    if ( $resource_paths->{ohdsi} ) {
        $arguments->{ohdsi_db} = 1;
        $arguments->{path_to_ohdsi_db} = dirname( $resource_paths->{ohdsi} );
    }
    elsif ( $arguments->{mapping_file} ) {
        my ( $installed, undef, $paths ) = _availability( ['ohdsi'], $metadata );
        $arguments->{path_to_ohdsi_db} = dirname( $paths->{ohdsi} ) if $installed;
    }
    if ( $spec->{source} eq 'omop' && !$delivery->{native} ) {
        $arguments->{max_archive_uncompressed_bytes} =
          $ENV{CONVERT_PHENO_HTTP_MAX_ARCHIVE_BYTES} || 1024 * 1024 * 1024;
    }

    my @warnings;
    my ( $result, $artifacts, $audit_review, $report, $output_version );
    my %examples;
    $arguments->{collect_report} = 1 if delete $arguments->{conversion_report};
    my $ok = eval {
        local $SIG{__WARN__} = sub {
            my ($warning) = @_;
            chomp $warning;
            push @warnings, $warning if length $warning;
        };
        if ($delivery->{directory}) {
            $arguments->{out_dir} = $delivery->{directory};
            $arguments->{conversion_report_file} = catfile( $delivery->{directory}, 'conversion-report.json' )
              if $arguments->{collect_report};
            my $filename = $spec->{target} eq 'beacon' ? 'individuals.json'
              : $spec->{target} eq 'pxf' ? 'pxf.json'
              : $spec->{target} eq 'csv' ? 'result.csv'
              : $spec->{target} eq 'jsonld' ? 'result.jsonld' : 'result.json';
            $arguments->{out_file} = catfile($delivery->{directory}, $filename);
            $arguments->{entities} ||= $spec->{entities}{default} if $spec->{target} eq 'beacon';
            if (my $audit = delete $arguments->{term_audit}) {
                $arguments->{term_audit_file} = catfile($delivery->{directory}, "term-audit.$audit") unless $audit eq 'none';
            }
        }
        my $convert = Convert::Pheno->new($arguments);
        if ($delivery->{directory}) {
            $convert->{_report_examples} = \%examples if $delivery->{native} && $delivery->{report_examples};
            $convert->{_preview_rows} = $delivery->{preview_rows} if $delivery->{native} && $delivery->{preview_rows};
            $convert->{_review_focus} = $delivery->{review_focus} if $delivery->{review_focus};
            execute_file_conversion($convert, $arguments);
            $artifacts = [];
            for my $file (sort { "$a" cmp "$b" } path($delivery->{directory})->children) {
                next unless $file->is_file;
                my $name = $file->basename;
                next unless $name =~ /\.(json|jsonld|csv|tsv|xlsx)\z/;
                my $kind = $1;
                die "Conversion produced an empty structured output file <$name>\n"
                  if ($kind eq 'json' || $kind eq 'jsonld') && !-s $file;
                (my $id = $name) =~ s/\.[^.]+\z//;
                push @$artifacts, {
                    id => $id, filename => $name, kind => $kind, bytes => -s $file,
                    mediaType => $kind eq 'json' ? 'application/json' : $kind eq 'csv' ? 'text/csv'
                      : $kind eq 'tsv' ? 'text/tab-separated-values' : $kind eq 'jsonld' ? 'application/ld+json'
                      : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
                };
            }
        }
        elsif ( $spec->{target} eq 'beacon' ) {
            my $entities = $arguments->{entities} || $spec->{entities}{default};
            $arguments->{entities} = $entities;
            $convert = Convert::Pheno->new($arguments);
            my $bundle = $convert->_run_bundle_view;
            $artifacts = [ map {
                _json_artifact( $_, "$_.json", 'application/json', 'json',
                    $bundle->entities($_) )
            } @{$entities} ];
        }
        else {
            $result = $convert->$conversion();
            $artifacts = _artifacts_for_result( $conversion, $spec, $result, $convert->{_omop_output_version} );
        }
        $audit_review = $convert->term_audit_review;
        $report = $convert->conversion_report;
        $output_version = $convert->{_beacon_version} // $convert->{_omop_output_version};
        1;
    };
    unless ($ok) {
        my $message = $@ || 'Conversion failed';
        chomp $message;
        $message = _display_message( $message, $display_paths );
        _throw( 422, 'conversion_error', $message );
    }

    if ( !$delivery->{directory} && $arguments->{term_audit_file} && -f $arguments->{term_audit_file} ) {
        push @{$artifacts}, _audit_artifact( $arguments->{term_audit_file} );
    }
    @warnings = map { _display_message( $_, $display_paths ) } @warnings;

    my %meta = ( conversion => $conversion );
    $meta{outputVersion} = "$output_version" if defined $output_version;
    if ($report) {
        $meta{conversionReport} = $report;
        push @$artifacts, _json_artifact( 'conversion-report', 'conversion-report.json',
            'application/json', 'json', $report ) unless $delivery->{directory};
    }
    $meta{terminologyAudit} = _public_audit_review($audit_review)
      if $audit_review;
    _report_details( \%meta, $report, $audit_review, \%examples ) if $delivery->{native} && $report;

    return {
        ok        => JSON::XS::true,
        artifacts => $artifacts,
        warnings  => \@warnings,
        meta      => \%meta,
    };
}

# The report and audit are sorted independently. Join the original check
# references before serialization, never by label, participant or row number.
sub _report_details {
    my ( $meta, $report, $review, $examples ) = @_;
    my %decisions;
    for my $link ( @{ $review->{report_checks} || [] } ) {
        my $item = $decisions{refaddr($link->{check})} ||= {};
        $item->{conceptId} //= $link->{concept_id} if defined $link->{concept_id};
        push @{ $item->{decisions} }, $link->{index};
    }
    for my $step ( @{ $report->{stages} } ) {
        my $rows = $step->{checks};
        for my $i ( 0 .. $#$rows ) {
            my $key = refaddr($rows->[$i]);
            $meta->{reportDetails}{$step->{stage}}{$i} = $decisions{$key} if $decisions{$key};
            $meta->{reportExamples}{$step->{stage}}{$i} = $examples->{$key} if $examples->{$key};
        }
    }
}

sub _public_audit_review {
    my ($review) = @_;
    my $settings = $review->{settings} || {};
    return {
        totalDecisions => $review->{total_decisions},
        counts         => { %{ $review->{counts} || {} } },
        rows            => [ @{ $review->{rows} || [] } ],
        previewRows     => $review->{preview_rows},
        previewLimitPerAction => $review->{preview_limit_per_action},
        truncated => $review->{truncated} ? JSON::XS::true : JSON::XS::false,
        reportArtifactId => 'term-audit',
        settings => {
            configuredSearchMode   => $settings->{search},
            textSimilarityMethod   => $settings->{text_similarity_method},
            minTextSimilarityScore => $settings->{min_text_similarity_score},
            levenshteinWeight      => $settings->{levenshtein_weight},
        },
    };
}

sub _public_file_definition {
    my ($definition) = @_;
    return { map { $_ => $definition->{$_} }
        grep { exists $definition->{$_} }
        qw(name label description required multiple maximum accept) };
}

sub _conversion_input_definition {
    my ( $spec, $metadata ) = @_;
    my $base = $metadata->{input_definitions}{ $spec->{source} } || {};
    my @transports = @{ $base->{transports} || ['json'] };
    my @files = map { +{%{$_}} } @{ $base->{files} || [] };
    if (!@files) {
        push @transports, 'multipart' unless grep { $_ eq 'multipart' } @transports;
        push @files, $base->{fileSource} ? {%{$base->{fileSource}}}
          : { name=>'source',label=>'Source document',required=>JSON::XS::true,
              multiple=>JSON::XS::false,maximum=>1,argument=>'in_file',accept=>[qw(.json .json.gz .yaml .yml)] };
    }

    my $omop_mapping = $spec->{source} eq 'beacon' && $spec->{target} eq 'omop';
    if ( $omop_mapping || ($spec->{target} eq 'beacon' && $base->{metadataMapping}) ) {
        push @transports, 'multipart'
          unless grep { $_ eq 'multipart' } @transports;
        push @files, { %{ $base->{fileSource} } }
          if !@files && ref( $base->{fileSource} ) eq 'HASH';
        push @files, {
            name        => 'mapping',
            label       => $omop_mapping ? 'Terminology mapping' : 'Dataset and cohort metadata',
            description => $omop_mapping
              ? 'Optional Mapping V2 file with reviewed BFF-to-OMOP terminology queries.'
              : 'Optional compact Mapping V2 YAML or JSON metadata file.',
            required    => JSON::XS::false,
            multiple    => JSON::XS::false,
            maximum     => 1,
            accept      => [qw(.yaml .yml .json)],
            argument    => 'mapping_file',
        };
    }

    return {
        transports => \@transports,
        files      => \@files,
    };
}

sub _accepted_filename {
    my ( $filename, $accepted ) = @_;
    return 1 unless ref($accepted) eq 'ARRAY' && @{$accepted};
    my $lower = lc $filename;
    return scalar grep {
        my $extension = lc $_;
        length($lower) >= length($extension)
          && substr( $lower, -length($extension) ) eq $extension
    } @{$accepted};
}

sub _display_message {
    my ( $message, $display_paths ) = @_;
    for my $path ( sort { length($b) <=> length($a) } keys %{ $display_paths || {} } ) {
        my $filename = $display_paths->{$path};
        $message =~ s/\Q$path\E/$filename/g;
    }
    return $message;
}

sub _artifacts_for_result {
    my ( $conversion, $spec, $result, $version ) = @_;
    my $target = $spec->{target};

    if ( $target eq 'omop' ) {
        my $omop_headers = omop_headers_for($version);
        _throw( 422, 'conversion_error', 'OMOP conversion did not return table data' )
          unless ref($result) eq 'HASH';
        return [ map {
            my $table = $_;
            _csv_artifact(
                lc($table), "$table.csv", $omop_headers->{$table},
                $result->{$table}, ';'
            )
        } sort keys %{$result} ];
    }

    if ( $target eq 'csv' ) {
        my $base = $spec->{source} eq 'beacon' ? 'individuals' : 'pxf';
        return [ _csv_artifact( $base, "$base.csv", get_headers($result), $result, ';' ) ];
    }

    my ( $id, $filename, $media_type, $kind ) =
        $target eq 'pxf'    ? ( 'pxf', 'pxf.json', 'application/json', 'json' )
      : $target eq 'jsonf'  ? ( $spec->{source},
            ( $spec->{source} eq 'beacon' ? 'individuals' : 'pxf' ) . '.fold.json',
            'application/json', 'json' )
      : $target eq 'jsonld' ? ( $spec->{source},
            ( $spec->{source} eq 'beacon' ? 'individuals' : 'pxf' ) . '.jsonld',
            'application/ld+json', 'jsonld' )
      :                         ( 'result', 'result.json', 'application/json', 'json' );

    return [ _json_artifact( $id, $filename, $media_type, $kind, $result ) ];
}

sub _json_artifact {
    my ( $id, $filename, $media_type, $kind, $data ) = @_;
    return {
        id        => $id,
        filename  => $filename,
        mediaType => $media_type,
        kind      => $kind,
        encoding  => 'utf-8',
        content   => $JSON->encode($data),
    };
}

sub _csv_artifact {
    my ( $id, $filename, $headers, $rows, $separator ) = @_;
    $rows = [$rows] if ref($rows) eq 'HASH';
    $rows ||= [];
    my $content = q{};
    open my $fh, '>:encoding(UTF-8)', \$content
      or die "Cannot create in-memory CSV artifact: $!";
    my $csv = Text::CSV_XS->new(
        { binary => 1, eol => "\n", sep_char => $separator }
    ) or die 'Cannot initialize in-memory CSV writer';
    $csv->print( $fh, $headers );
    for my $row ( @{$rows} ) {
        $csv->print( $fh,
            [ map { exists $row->{$_} ? $row->{$_} : undef } @{$headers} ] );
    }
    close $fh;
    return {
        id        => $id,
        filename  => $filename,
        mediaType => 'text/csv; charset=utf-8',
        kind      => 'csv',
        encoding  => 'utf-8',
        content   => $content,
    };
}

sub _audit_artifact {
    my ($file) = @_;
    if ( $file =~ /\.xlsx\z/i ) {
        return {
            id        => 'term-audit',
            filename  => 'term-audit.xlsx',
            mediaType => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            kind      => 'xlsx',
            encoding  => 'base64',
            content   => encode_base64( path($file)->slurp_raw, q{} ),
        };
    }
    return {
        id        => 'term-audit',
        filename  => 'term-audit.tsv',
        mediaType => 'text/tab-separated-values; charset=utf-8',
        kind      => 'tsv',
        encoding  => 'utf-8',
        content   => path($file)->slurp_utf8,
    };
}

sub _applicable_options {
    my ( $name, $spec, $metadata ) = @_;
    my $profiles = $metadata->{http_profiles};
    my @names;
    push @names, 'input_version' if $metadata->{formats}{$spec->{source}}{input_version};
    push @names, 'output_version' if $metadata->{formats}{$spec->{target}}{output_version};
    push @names, 'conversion_report' if $spec->{conversion_report};
    push @names, @{ $profiles->{bff_output_options} || [] }
      if $spec->{target} eq 'beacon';
    push @names, @{ $profiles->{common_options} || [] }
      unless $spec->{operation} eq 'direct';
    push @names, @{ $profiles->{terminology_options} || [] }
      if $spec->{target} eq 'omop'
      || grep { $_ eq $spec->{source} } @{ $profiles->{terminology_sources} || [] };
    push @names, 'term_audit'
      if $spec->{target} eq 'omop'
      || grep { $_ eq $spec->{source} } @{ $profiles->{terminology_sources} || [] };
    push @names, 'separator'
      if grep { $_ eq $spec->{source} } @{ $profiles->{separator_sources} || [] };
    push @names, @{ $profiles->{omop_input_options} || [] }
      if $spec->{source} eq 'omop';
    push @names, @{ $profiles->{pxf_output_options} || [] }
      if $spec->{target} eq 'pxf';
    my %seen;
    return grep { !$seen{$_}++ } @names;
}

sub _option_definition {
    my ( $name, $spec, $metadata ) = @_;
    return $metadata->{formats}{$spec->{source}}{$name} if $name eq 'input_version';
    return $metadata->{formats}{$spec->{target}}{$name} if $name eq 'output_version';
    return $metadata->{option_definitions}{$name} || {};
}

sub _validate_option {
    my ( $name, $value, $metadata, $spec ) = @_;
    return if $name eq 'test' && blessed($value) && $value->isa('JSON::PP::Boolean');
    my $definition = _option_definition($name, $spec, $metadata);
    my $kind = $definition->{kind} || q{};
    if ($name eq 'omop_tables') {
        my %supported = map { $_ => 1 } @omop_supported_tables;
        _throw(422, 'invalid_request', "Select supported OMOP input tables")
          unless ref($value) eq 'ARRAY' && !grep { !defined($_) || ref($_) || !$supported{$_} } @$value;
        return;
    }
    my $valid =
        $kind eq 'boolean' ? ( blessed($value) && $value->isa('JSON::PP::Boolean') )
      : $kind eq 'number'  ? ( !ref($value) && defined($value) && looks_like_number($value) )
      : $kind eq 'integer' ? ( !ref($value) && defined($value) && $value =~ /\A\d+\z/ )
      : $kind eq 'string'  ? ( !ref($value) && defined($value) )
      : $kind eq 'select'  ? ( !ref($value) && defined($value)
            && grep { $_ eq $value } @{ $definition->{values} || [] } )
      : 1;
    _throw( 422, 'invalid_request', "Invalid value for option '$name'" )
      unless $valid;

    if ( ( $kind eq 'number' || $kind eq 'integer' ) && defined $value ) {
        _throw( 422, 'invalid_request', "Option '$name' is below its minimum" )
          if defined $definition->{minimum} && $value < $definition->{minimum};
        _throw( 422, 'invalid_request', "Option '$name' is above its maximum" )
          if defined $definition->{maximum} && $value > $definition->{maximum};
    }
}

sub _required_resources {
    my ( $name, $metadata ) = @_;
    my $spec = conversion_spec($name);
    return ('ohdsi') if $spec && $spec->{target} eq 'omop';
    return ();
}

sub _availability {
    my ( $required, $metadata ) = @_;
    my %paths;
    for my $resource ( @{$required} ) {
        next unless $resource eq 'ohdsi';
        my $override = $ENV{CONVERT_PHENO_OHDSI_DB_DIR};
        my $path = defined $override && length $override
          ? "$override/ohdsi.db"
          : eval { bundled_database_path( $Convert::Pheno::share_dir, 'ohdsi' ) };
        unless ( defined $path && -f $path ) {
            my $description = $metadata->{resources}{$resource}{description}
              || 'A required runtime resource is missing.';
            return ( 0, $description, \%paths );
        }
        $paths{$resource} = $path;
    }
    return ( 1, undef, \%paths );
}

sub _reject_path_values {
    my ( $value, $location ) = @_;
    return unless !ref($value);
    return unless defined $value;
    # Input data may legitimately contain slashes and identifiers. Only reject
    # a scalar input that is itself shaped like a host path; structured JSON is safe.
    if ( $value =~ m{\A(?:/|[A-Za-z]:[\\/]|\.\.?[\\/]|~[\\/])} ) {
        _throw( 422, 'invalid_request',
            "Filesystem paths are not accepted in $location" );
    }
}

sub _throw {
    my ( $status, $code, $message ) = @_;
    die bless {
        status  => $status,
        code    => $code,
        message => $message,
    }, 'Convert::Pheno::HTTP::Service::Error';
}

sub is_service_error {
    my ($error) = @_;
    return ref($error) && eval { $error->isa('Convert::Pheno::HTTP::Service::Error') };
}

package Convert::Pheno::HTTP::Service::Error;

use overload q{""} => sub { return $_[0]->{message} }, fallback => 1;

sub status  { return $_[0]->{status} }
sub code    { return $_[0]->{code} }
sub message { return $_[0]->{message} }

1;
