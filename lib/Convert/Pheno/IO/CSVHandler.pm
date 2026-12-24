package Convert::Pheno::IO::CSVHandler;

use strict;
use warnings;
use autodie;
use feature qw(say state);
use JSON::XS ();
use File::Basename;
use Text::CSV_XS           qw(csv);
use Sort::Naturally        qw(nsort);
use List::Util             qw(any);
use File::Spec::Functions  qw(catdir catfile);
use File::ShareDir::ProjectDistDir qw(dist_dir);
use IO::Compress::Gzip     qw($GzipError);
use IO::Uncompress::Gunzip qw($GunzipError);

use Data::Dumper;
use Devel::Size qw(total_size);
use Convert::Pheno::Mapping::Compiler qw(
  assert_mapping_version
  load_mapping_document
);
use Convert::Pheno::Tabular::REDCap::Dictionary;
use Convert::Pheno::OMOP::Definitions;
use Convert::Pheno::Audit::OMOP qw(skip_ungrouped_row);
use Convert::Pheno::Utils::Schema;
use Convert::Pheno::Utils::Scalar qw(as_number);
use Convert::Pheno::Mapping::Shared;
use Exporter 'import';
our @EXPORT =
  qw(read_csv read_csv_stream read_redcap_dict_file read_mapping_file read_sqldump read_sqldump_stream sqldump2csv transpose_omop_data_structure write_csv open_filehandle load_exposures get_headers convert_table_aoh_to_hoh);

use constant DEVEL_MODE => 0;

#########################
#########################
#  SUBROUTINES FOR CSV  #
#########################
#########################

sub read_redcap_dictionary {
    my $filepath = shift;
    return Convert::Pheno::Tabular::REDCap::Dictionary->from_file($filepath);
}

sub read_redcap_dict_file {
    my $arg = shift;

    # Read and load REDCap CSV dictionary
    return read_redcap_dictionary( $arg->{redcap_dictionary} );
}

sub read_mapping_file {
    my $arg = shift;
    return $arg->{_source_mapping} if $arg->{_source_mapping};

    # Read and load mapping file
    my $data_mapping_file = load_mapping_document( $arg->{mapping_file} );
    assert_mapping_version($data_mapping_file);

    # Validate mapping file against JSON schema
    my $jv = Convert::Pheno::Utils::Schema->new(
        {
            data        => $data_mapping_file,
            debug       => $arg->{self_validate_schema},
            schema_file => $arg->{schema_file}
              // catfile( dist_dir('Convert-Pheno'), 'schema', 'mapping-v2.json' )
        }
    );
    $jv->json_validate;

    # Return if succesful
    return $data_mapping_file;
}

sub _open_sql_dump {
    my ($path) = @_;
    return open_filehandle( $path, 'r' ) if $path =~ /\.gz$/;
    # Windows newline translation can shift COPY offsets between tell and
    # seek. Keep the same byte positions in both passes and trim CRLF below.
    open my $fh, '<:raw:encoding(UTF-8)', $path;
    return $fh;
}

# Decide once per header, not once per cell. Unlisted columns (including
# concept_code, specimen_source_id and *_source_value) are text.
my %OMOP_NUMERIC = map { $_ => 1 } qw(
    concept_id person_id provider_id location_id care_site_id
    condition_occurrence_id procedure_occurrence_id drug_exposure_id specimen_id
    measurement_id measurement_event_id observation_id observation_event_id
    visit_occurrence_id preceding_visit_occurrence_id visit_detail_id
    year_of_birth month_of_birth day_of_birth refills days_supply quantity
    value_as_number range_low range_high
);

# Eunomia CSV exports use upper case, PostgreSQL dumps usually lower case.
sub _omop_headers {
    my ($headers) = @_;
    my %seen;
    for my $field (@$headers) {
        $field = lc $field;
        die "Duplicate OMOP column <$field>\n" if $seen{$field}++;
    }
    return $headers;
}

sub _omop_numeric_columns {
    my ($headers) = @_;
    return [ map { $OMOP_NUMERIC{$_} || /_concept_id\z/ ? 1 : 0 } @$headers ];
}

sub _read_headers {
    my ( $csv, $fh, $file ) = @_;
    my $headers = $csv->getline($fh);
    die "Missing column header in <$file>\n" unless $headers && grep { length } @$headers;
    return $headers;
}

sub _typed_row {
    my ( $headers, $numeric, $fields ) = @_;
    # Build fresh numeric scalars, rather than retaining each input string's
    # buffer on the number. Most OMOP cells are small integer keys.
    my $row;
    my $i = -1;
    @{$row}{@$headers} = map {
        ++$i;
        !defined || !length            ? undef
          : !$numeric->[$i] || $_ eq '\\N' ? $_
          : /\A-?[0-9]{1,10}\z/         ? 0 + $_
          : as_number( $_, $headers->[$i] ) // $_
    } @$fields;
    return $row;
}

sub read_sqldump {
    my $arg      = shift;
    my $filepath = $arg->{in};
    my $self     = $arg->{self};

    # Before resorting to writting this subroutine I performed an exhaustive search on CPAN:
    # - Tested MySQL::Dump::Parser::XS but I could not make it work...
    # - App-MysqlUtils-0.022 has a CLI utility (mysql-sql-dump-extract-tables)
    # - Of course one can always use *nix tools (sed, grep, awk, etc) or other programming languages....
    # Anyway, I ended up writting the parser myself...

    # Define variables that modify what we load
    my $max_lines_sql = $self->{max_lines_sql};
    my @omop_tables   = @{ $self->{omop_tables} };
    push @omop_tables, 'CDM_SOURCE' if $arg->{table_headers} && !grep { $_ eq 'CDM_SOURCE' } @omop_tables;
    my $stream_index  = $arg->{stream_index};
    my %requested = map { lc($_) => 1 } @{ $self->{prev_omop_tables} || [] };

    #COPY "OMOP_cdm_eunomia".attribute_definition (attribute_definition_id, attribute_name, attribute_description, attribute_type_concept_id, attribute_syntax) FROM stdin;
    # ......
    # \.

    # Verbose
    say "Reading the SQL dump...\n" if $self->{verbose};

    # Start reading the SQL dump
    my $fh = _open_sql_dump($filepath);

    # Determine the print interval based on file size
    my $print_interval = get_print_interval($filepath);

    # We'll store the data in the hashref $data
    my $data = {};

    # Now we we start processing line by line
    my $switch      = 0;
    my $local_count = 0;
    my $total_count = 0;
    my @headers;
    my $numeric;
    my $headers_data_structure = $arg->{table_headers} || {};
    my $table_name;

    while ( my $line = <$fh> ) {

        if ( $line =~ m/^COPY/ ) {

            chomp $line;

            # First line contains the headers
            #COPY "OMOP_cdm_eunomia".attribute_definition (attribute_definition_id, attribute_name, ..., attribute_syntax) FROM stdin;

            # Create an array to hold the column names for this table
            $line =~ s/[\(\),]//g;    # getting rid of (),
            @headers = split /\s+/, $line;

            $table_name = uc( ( split /\./, $headers[1] )[1] );
            next unless (any { $_ eq $table_name } @omop_tables)
              || ($arg->{table_headers} && any { $_ eq $table_name } @omop_supported_tables);
            my $columns = _omop_headers([ @headers[ 2 .. $#headers - 2 ] ]);
            $headers_data_structure->{$table_name} = $columns;

            # The metadata pass already scans the whole dump. Bookmark the
            # first row after each requested COPY header so we can stream in
            # the user's table order without scanning every preceding line
            # again. Keep one offset and column list per table, not its rows.
            if ( $stream_index && $requested{lc $table_name} ) {
                $stream_index->{$table_name} //= {
                    offset  => tell($fh),
                    headers => $columns,
                };
            }

            # Discarding non @$omop_tables:
            # This step improves RAM consumption
            next unless any { $_ eq $table_name } @omop_tables;

            # Discarding headers which are not terms/variables
            @headers = @$columns;
            $numeric = _omop_numeric_columns(\@headers);

            # Turning on the switch for later
            $switch = 1;

            # Reset count
            $local_count = 0;

            # Initializing $data>key as empty arrayref
            $data->{$table_name} = [];

            # Jump one line
            $line = <$fh>;

            # Say if verbose
            say "Loading <$table_name> in memory..."
              if $self->{verbose};

        }

        # Loading the data if $switch
        if ($switch) {

            $line =~ s/\r?\n\z//;

            # Zero disables the limit, including for the streaming metadata pass.
            my $end = $line eq '\.';
            if ( $end || ( $max_lines_sql && $local_count >= $max_lines_sql ) ) {
                $self->{_report}->truncated( $table_name, $max_lines_sql )
                  if !$end && $self->{_report};
                $switch = 0;
                print "==============\nRows read(total): $local_count\n\n"
                  if $self->{verbose};
                next;
            }
            $local_count++;
            $total_count++;

            push @{ $data->{$table_name} }, _typed_row( \@headers, $numeric, [ split /\t/, $line ] );

            # Print
            say "Rows read: $local_count"
              if ( $self->{verbose} && $local_count % $print_interval == 0 );
        }
    }
    close $fh;

    # Print if verbose
    print
"==========================\nRows read (sqldump-total): $total_count\n==========================\n\n"
      if $self->{verbose};

    # RAM Usage
    say ram_usage_str( 'read_sqldump', $data )
      if ( DEVEL_MODE || $self->{verbose} );

    return ( $data, $headers_data_structure );
}

sub _stream_table_headers {
    my ( $fh, $table, $index ) = @_;
    if ($index) {
        my $block = $index->{$table} or return;
        # Plain SQL seeks directly. Gunzip uses uncompressed offsets: on a
        # fresh handle it inflates and skips earlier bytes in blocks rather
        # than parsing them line by line. It cannot seek backwards.
        seek $fh, $block->{offset}, 0;
        return @{ $block->{headers} };
    }

    # Standalone callers may not have run the metadata pass.
    my $name = lc $table;
    my $copy = qr/^COPY "?\w+"?\.\Q$name\E /;
    while ( my $line = <$fh> ) {
        next unless $line =~ $copy;
        $line =~ s/[(),]//g;
        my @fields = split /\s+/, $line;
        return @{ _omop_headers([ @fields[ 2 .. $#fields - 2 ] ]) };
    }
    return;
}

sub read_sqldump_stream {
    my $arg           = shift;
    my $filein        = $arg->{in};
    my $self          = $arg->{self};
    my $person        = $arg->{person};
    my $table_name    = $self->{omop_tables}[0];
    my $entity_stream_mode =
      Convert::Pheno::omop_streams_multiple_entities_wrapper($self);

    # Define variables that modify what we load
    my $max_lines_sql = $self->{max_lines_sql};

    # Open filehandles
    my $fh_in  = _open_sql_dump($filein);
    my $fh_out =
      $entity_stream_mode ? undef : open_filehandle( $self->{out_file}, 'a', raw => 1 );

    # Determine the print interval based on file size
    my $print_interval = get_print_interval($filein);

    my @headers = _stream_table_headers( $fh_in, $table_name, $self->{_omop_stream_index} );
    my $numeric = _omop_numeric_columns(\@headers);
    my $count = 0;
    while ( @headers && defined( my $line = <$fh_in> ) ) {
        $line =~ s/\r?\n\z//;
        last if $line =~ /^\\\.$/;
        if ( $max_lines_sql && $count >= $max_lines_sql ) {
            $self->{_report}->truncated( $table_name, $max_lines_sql ) if $self->{_report};
            last;
        }
        my $hash_slice = _typed_row( \@headers, $numeric, [ split /\t/, $line ] );

        my $person_id = $hash_slice->{person_id};
        die "We could not find person_id:$person_id. Try increasing the #lines with --max-lines-sql\n"
          unless exists $person->{$person_id};

        my $encoded_data =
          encode_omop_stream( $table_name, $hash_slice, $person, ++$count, $self, $entity_stream_mode );
        say $fh_out $encoded_data if defined $encoded_data && $encoded_data ne 'null';

        say "Rows processed: $count"
          if ( $self->{verbose} && $count % $print_interval == 0 );
    }
    say "==============\nRows processed(total): $count\n" if $self->{verbose};

    # Closing filehandles
    close $fh_in;
    close $fh_out if $fh_out;
    return 1;
}

sub encode_omop_stream {
    my ( $table_name, $hash_slice, $person, $count, $self, $entity_stream_mode ) = @_;

    # *** IMPORTANT ***
    # Table PERSON only has 1 individual
    my $person_id = $hash_slice->{person_id};
    my $data      = {
        $table_name => [$hash_slice],
        PERSON      => $count == 1
        ? $person->{$person_id}
        : {
            map { $_ => $person->{$person_id}{$_} }
              qw(person_id gender_concept_id birth_datetime)
        }
    };

    my $stream = Convert::Pheno::omop2bff_stream_processing( $self, $data, $entity_stream_mode );

    if ($entity_stream_mode) {
        Convert::Pheno::omop_stream_targets_write_wrapper( $self, $stream );
        return undef;
    }

    state $json = JSON::XS->new->canonical->utf8;
    return $json->encode($stream);
}

sub sqldump2csv {
    my ( $data, $dir, $sql_headers_data_structure ) = @_;

    # CSV separator (tab character)
    my $sep = "\t";

    # Natural sort flag: set to 0 (off) by default.
    my $sort = 0;

    # Iterate over each table in the data hash.
    for my $table ( keys %{$data} ) {

        # Build the file path for the CSV file.
        my $filepath = catdir( $dir, "$table.csv" );

        # Retrieve header fields for the current table.
        my $table_headers = $sql_headers_data_structure->{$table};
        die "No header data found for table '$table'"
          unless defined $table_headers && @$table_headers;

        # Determine header order: natural sort if enabled, or as stored.
        my $headers =
          $sort
          ? [ nsort( @{$table_headers} ) ]
          : $table_headers;

        # Write the CSV file using the specified separator, headers, and data.
        write_csv(
            {
                sep      => $sep,
                filepath => $filepath,
                headers  => $headers,
                data     => $data->{$table},
            }
        );
    }
    return 1;
}

sub transpose_omop_data_structure {
    my ( $self, $data ) = @_;

    # The situation is the following, $data comes in format:
    #
    #$VAR1 = {
    #          'MEASUREMENT' => [
    #                             {
    #                               'measurement_concept_id' => 1,
    #                               'person_id' => 666
    #                             },
    #                             {
    #                               'measurement_concept_id' => 2,
    #                               'person_id' => 666
    #                             }
    #                           ],
    #          'PERSON' => [
    #                        {
    #                          'person_id' => 666
    #                        },
    #                        {
    #                          'person_id' => 1
    #                        }
    #                      ]
    #        };

    # where all 'person_id' are together inside the TABLE_NAME.
    # But, BFF "ideally" works at the individual level so we are going to
    # transpose the data structure to end up into something like this
    # NB: MEASUREMENT and OBSERVATION (among others, i.e., CONDITION_OCCURRENCE, PROCEDURE_OCCURRENCE)
    #     can have multiple values for one 'person_id' so they will be loaded as arrays
    #
    #
    #$VAR1 = {
    #          '1' => {
    #                     'PERSON' => {
    #                                   'person_id' => 1
    #                                 }
    #                   },
    #          '666' => {
    #                     'MEASUREMENT' => [
    #                                        {
    #                                          'measurement_concept_id' => 1,
    #                                          'person_id' => 666
    #                                        },
    #                                        {
    #                                          'measurement_concept_id' => 2,
    #                                          'person_id' => 666
    #                                        }
    #                                      ],
    #                     'PERSON' => {
    #                                   'person_id' => 666
    #                                 }
    #                   }
    #        };

    # Debug messages
    say "> Transposing OMOP data..." if $self->{debug};
    my $omop_person_id = {};

    # Both CDM layouts use the same person-level grouping.
    for my $table ( 'PERSON', @omop_array_tables ) {
        my $multiple = any { $_ eq $table } @omop_array_tables;

        # We void the table when reading to avoid data duplication in RAM
        while ( my $item = shift @{ $data->{$table} } ) {         # We want to keep order (!pop)

            if ( exists $item->{person_id} && $item->{person_id} ) {
                my $person_id = $item->{person_id};

                # {person_id} can have multiple rows in @omop_array_tables
                if ($multiple) {
                    push @{ $omop_person_id->{$person_id}{$table} }, $item;    # array
                }

                # {person_id} only has one value in a given table
                else {
                    skip_ungrouped_row( $self->{_report}, $table, 1 )
                      if $self->{_report} && $table eq 'PERSON' && exists $omop_person_id->{$person_id}{$table};
                    $omop_person_id->{$person_id}{$table} = $item;             # scalar
                }
            }
            elsif ( $self->{_report} ) {
                skip_ungrouped_row( $self->{_report}, $table );
            }
        }
    }

    # To get any unused memory back to Perl
    $data = undef;

    # Finally we get rid of the 'person_id' key and return values as an array
    #
    #$VAR1 = [
    #          {
    #            'PERSON' => {
    #                          'person_id' => 1
    #                        }
    #          },
    # ------------------------------------------------
    #          {
    #            'MEASUREMENT' => [
    #                               {
    #                                 'measurement_concept_id' => 1,
    #                                 'person_id' => 666
    #                               },
    #                               {
    #                                 'measurement_concept_id' => 2,
    #                                 'person_id' => 666
    #                               }
    #                             ],
    #            'PERSON' => {
    #                          'person_id' => 666
    #                        }
    #          }
    #        ];
    say "> Sorting OMOP data by <person_id>..." if $self->{debug};

    # Native numeric sort avoids splitting and comparing text on every
    # comparison. Keep the original natural order for non-standard IDs.
    my @ids = keys %$omop_person_id;
    if ( any { !/\A[1-9][0-9]{0,9}\z/ } @ids ) {
        @ids = nsort @ids;
    }
    else {
        @ids = sort { $a <=> $b } @ids;
    }

    my $aoh;
    for my $key (@ids) {
        push @$aoh, delete $omop_person_id->{$key};
    }

    # RAM usage
    say ram_usage_str( 'transpose_omop_data_structure', $aoh )
      if ( DEVEL_MODE || $self->{verbose} );

    return $aoh;
}

sub read_csv {
    my $arg      = shift;
    my $filepath = $arg->{in};
    my $sep      = $arg->{sep};
    my $self     = exists $arg->{self} ? $arg->{self} : { verbose => 0 };
    my $coerce_numbers =
      exists $arg->{coerce_numbers} ? $arg->{coerce_numbers} : 1;

    # Define split record separator from file extension
    my ($separator) = define_separator( $filepath, $sep );

    # *** IMPORTANT ***
    # Text::CSV_XS functional interface
    # duplicates RAM <= DEPRECATED
    #my $aoh = csv(
    #    in       => $filepath,
    #    sep_char => $separator,
    #    headers  => "auto",
    #    encoding  => $encoding,
    #    auto_diag => 1
    #);

    # Create a new Text::CSV_XS object
    my $csv = Text::CSV_XS->new(
        {
            sep_char  => $separator,
            binary    => 1,
            auto_diag => 2,
        }
    );

    # Open fh
    my $fh = open_filehandle( $filepath, 'r' );

    # Determine the print interval based on file size
    my $print_interval = get_print_interval($filepath);

    # Get headers
    my $headers = _read_headers( $csv, $fh, $filepath );
    _omop_headers($headers) if $arg->{omop};
    # CSV and REDCap mappings need the source text, including choice codes.
    my $numeric = $arg->{omop} ? _omop_numeric_columns($headers)
      : $coerce_numbers ? [ (1) x @$headers ] : [];

    # Check for too many occurrences of separators
    die
      "Are you sure you are using the right --sep <$separator> for your data?\n"
      if is_separator_incorrect($headers);

    $arg->{table_headers}{ $arg->{table} } = $headers if $arg->{table_headers};
    if ($arg->{header_only}) {
        close $fh;
        return;
    }

    # Load data
    my @aoh;
    my $count = 0;
    while ( my $row = $csv->getline($fh) ) {
        push @aoh, _typed_row( $headers, $numeric, $row );
        $count++;

        say "Rows read: $count"
          if ( $self->{verbose} && $count % $print_interval == 0 );

    }

    # Close fh
    close $fh;

    # Print if verbose
    print
"==========================\nRows read (total): $count\n==========================\n\n"
      if $self->{verbose};

    # RAM usage
    say ram_usage_str( "read_csv($filepath)", \@aoh )
      if ( DEVEL_MODE || $self->{verbose} );

    # Return data
    return \@aoh;
}

sub is_separator_incorrect {
    my $keys           = shift;
    my $max_delimiters = 5;

    # Count the number of delimiters (comma, semicolon, or tab) in the first key
    my $sep_count = ( $keys->[0] =~ tr/,;\t// );

    # Return true (1) if the number of delimiters exceeds the maximum allowed, otherwise false (0)
    return $sep_count > $max_delimiters ? 1 : 0;
}

sub read_csv_stream {
    my $arg     = shift;
    my $filein  = $arg->{in};
    my $self    = $arg->{self};
    my $sep     = $arg->{sep};
    my $person  = $arg->{person};
    my $entity_stream_mode =
      Convert::Pheno::omop_streams_multiple_entities_wrapper($self);

    # Define split record separator
    my ( $separator, undef, $table_name ) = define_separator( $filein, $sep );
    my $table_name_lc = lc($table_name);

    # Create a new Text::CSV_XS object
    my $csv = Text::CSV_XS->new(
        {
            sep_char  => $separator,
            binary    => 1,
            auto_diag => 2,
        }
    );

    # Open filehandles
    my $fh_in  = open_filehandle( $filein,  'r' );
    my $fh_out =
      $entity_stream_mode ? undef : open_filehandle( $self->{out_file}, 'a', raw => 1 );

    # Get headers
    my $headers = _omop_headers( _read_headers( $csv, $fh_in, $filein ) );
    my $numeric = _omop_numeric_columns($headers);

    # *** IMPORTANT ***
    # On Feb-19-2023 I tested Parallel::ForkManager and:
    # 1 - The performance was by far slower than w/o it
    # 2 - We hot SQLite errors for concurring fh
    # Thus, it was not implemented

    my $count = 0;

    while ( my $row = $csv->getline($fh_in) ) {

        my $record = _typed_row( $headers, $numeric, $row );
        my $encoded_data =
          encode_omop_stream( $table_name, $record, $person, $count, $self, $entity_stream_mode );

        # Only after encoding we are able to discard 'null'
        say $fh_out $encoded_data
          if defined $encoded_data
          && $encoded_data ne 'null';

        # Increment $count
        $count++;

        # Verbose logging every 10,000 rows
        if ( $self->{verbose} && $count % 10_000 == 0 ) {
            say "Rows processed: $count";
        }
    }
    say "==============\nRows total:     $count\n" if $self->{verbose};

    close $fh_in;
    close $fh_out if $fh_out;
    return 1;
}

sub write_csv {
    my $arg      = shift;
    my $sep      = $arg->{sep};
    my $data     = $arg->{data};
    my $filepath = $arg->{filepath};
    my $headers  = $arg->{headers};

    # Ensure $data is an array reference of hashes
    if ( ref $data eq 'HASH' ) {
        $data = [$data];    # Convert to an array reference containing one hash
    }

    my @exts = qw(.csv .tsv .csv.gz .tsv.gz);
    my $msg =
      qq(Can't recognize <$filepath> extension. Extensions allowed are: )
      . ( join ',', @exts ) . "\n";
    my ( undef, undef, $ext ) = fileparse( $filepath, @exts );
    die $msg unless any { $_ eq $ext } @exts;

    $headers ||= get_headers($data);

    my $fh = open_filehandle( $filepath, 'w' );
    my $csv = Text::CSV_XS->new(
        {
            binary   => 1,
            eol      => "\n",
            sep_char => $sep,
        }
    ) or die "Cannot initialize CSV writer for <$filepath>";

    $csv->print( $fh, $headers );
    for my $row ( @{$data} ) {
        $csv->print(
            $fh,
            [ map { exists $row->{$_} ? $row->{$_} : undef } @{$headers} ]
        );
    }

    close $fh;
    return 1;
}

sub open_filehandle {
    my ( $filepath, $mode, %options ) = @_;
    my $handle = $mode eq 'a' ? '>>' : $mode eq 'w' ? '>' : '<';
    my $fh;
    if ( $filepath =~ /\.gz$/ ) {
        if ( $mode eq 'a' || $mode eq 'w' ) {
            # Gzip ignores binmode, so encode character strings here instead.
            my %gzip_args;
            $gzip_args{Encode} = 'UTF-8' unless $options{raw};
            $gzip_args{Append} = 1 if ( $mode eq 'a' && -e $filepath );
            $fh = IO::Compress::Gzip->new( $filepath, %gzip_args );
        }
        else {
            $fh = IO::Uncompress::Gunzip->new( $filepath, MultiStream => 1 );
        }
        binmode( $fh, ":encoding(UTF-8)" ) unless $options{raw};
    }
    else {
        # Generated records use LF on every OS; embedded source newlines must
        # also pass through unchanged. Input retains its existing read layers.
        my $layers = $mode eq 'r' ? '' : ':raw';
        $layers .= ':encoding(UTF-8)' unless $options{raw};
        open $fh, qq($handle$layers), $filepath;
    }
    return $fh;
}

sub define_separator {
    my ( $filepath, $sep ) = @_;

    # Define split record separator from file extension
    my @exts = map { $_, $_ . '.gz' } qw(.csv .tsv .sql .txt);
    my ( $table_name, undef, $ext ) = fileparse( $filepath, @exts );

    # Defining separator character
    my $separator =
        $sep
      ? $sep
      : $ext eq '.csv'    ? ';'     # Note we don't use comma but semicolon
      : $ext eq '.csv.gz' ? ';'     # idem
      : $ext eq '.tsv'    ? "\t"
      : $ext eq '.tsv.gz' ? "\t"
      :                     "\t";

    # Return 3 but some callers only use 1 or 2
    return ( $separator, undef, $table_name );
}

sub to_gb {
    my $bytes = shift;

    # base 2 => 1,073,741,824
    my $gb = $bytes / 1_073_741_824;
    return sprintf( '%9.4f', $gb ) . ' GB';
}

sub ram_usage_str {
    my ( $func, $data ) = @_;
    return qq/***RAM Usage***($func):/ . to_gb( total_size($data) ) . "\n";
}

sub load_exposures {
    my $data = read_csv( { in => shift, sep => "\t" } );

    # We will only use the key 'concept_id' and discard the rest
    #$VAR1 = {
    #      '4138352' => 1
    #    };
    my %hash = map { $_->{concept_id} => 1 } @$data;

    # Returning hashref
    return \%hash;
}

sub get_headers {
    my $data = shift;

    # Ensure $data is an array reference, wrap it in an array if it's a hash reference.
    $data = [$data] unless ref $data eq 'ARRAY';

    # Step 1 & 2: Collect all unique keys from all hashes, ignoring hash references.
    my %all_keys;
    foreach my $row (@$data) {
        foreach my $key ( keys %$row ) {

            # Skip any key where the value is a reference (including hash references)
            # Why?
            # In pxf2csv I encountered HASH(foobarbaz) as header. This is actually
            # a deeper issue I have to investigate
            next if ref $row->{$key};
            $all_keys{$key} = ();
        }
    }

    # Step 3: Sort keys for consistency.
    my @headers = sort keys %all_keys;
    return \@headers;
}

sub convert_table_aoh_to_hoh {
    my ( $data, $table, $self ) = @_;

    my %table_cursor =
      map { $_ => $data->{$_} } qw(CONCEPT PERSON VISIT_OCCURRENCE);
    my %table_id = (
        CONCEPT          => 'concept_id',
        PERSON           => 'person_id',
        VISIT_OCCURRENCE => 'visit_occurrence_id'
    );
    my $array_ref = $table_cursor{$table};
    my $id        = $table_id{$table};

    ###########
    # CONCEPT #
    ###########

    # $VAR1 = [
    #          {
    #            'concept_class_id' => '4-char billing code',
    #            'concept_code' => 'K92.2',
    #            'concept_id' => 35208414,
    #            'concept_name' => 'Gastrointestinal hemorrhage, unspecified',
    #            'domain_id' => 'Condition',
    #            'invalid_reason' => undef,
    #            'standard_concept' => undef,
    #            'valid_end_date' => '2099-12-31',
    #            'valid_start_date' => '2007-01-01',
    #            'vocabulary_id' => 'ICD10CM'
    #          },
    #
    # and we convert it to hash to allow for quick searches by 'concept_id'
    #
    # $VAR1 = {
    #          '1107830' => {
    #                         'concept_class_id' => 'Ingredient',
    #                         'concept_code' => 28889,
    #                         'concept_id' => 1107830,
    #                         'concept_name' => 'Loratadine',
    #                         'domain_id' => 'Drug',
    #                         'invalid_reason' => undef,
    #                         'standard_concept' => 'S',
    #                         'valid_end_date' => '2099-12-31',
    #                         'valid_start_date' => '1970-01-01',
    #                         'vocabulary_id' => 'RxNorm'
    #                         },
    #
    # NB: We store all columns yet we'll use 4:
    # 'concept_id', 'concept_code', 'concept_name', 'vocabulary_id'

    ####################
    # VISIT_OCCURRENCE #
    ####################

    # Going from
    #$VAR1 = [
    #        {
    #          'admitting_source_concept_id' => 0,
    #          'visit_occurrence_id' => 85,
    #          ...
    #        }
    #      ];

    # To
    #$VAR1 = {
    #        '85' => {
    #                  'admitting_source_concept_id' => 0,
    #                  'visit_occurrence_id' => 85,
    #                  ...
    #                }
    #      };

    # Initialize the new hash for transformed data
    my $hoh = {};

    # Iterate over the array and build the hash while clearing the array
    while ( my $item = pop @{$array_ref} ) {    #faster than shift (order irrelevant here)
        my $key = $item->{$id};                 # avoid stringfication
        $hoh->{$key} = $item;
    }

    # The original array @{ $self->{data}{$table} is now empty
    # RAM Usage
    say ram_usage_str( "convert_table_aoh_to_hoh($table)", $hoh )
      if ( $self->{verbose} || DEVEL_MODE );

    return $hoh;
}

sub get_print_interval {
    my $filepath = shift;

    # Determine file size
    my $file_size = -s $filepath;

    # Set print interval based on file size (threshold: 10 MB)
    my $print_interval = $file_size > 10 * 1024 * 1024 ? 10_000 : 1_000;

    return $print_interval;
}

1;
