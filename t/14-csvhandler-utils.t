#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use JSON::PP ();
use Test::More;
use File::Temp qw(tempdir tempfile);
use Convert::Pheno::Audit::Conversion;
use Convert::Pheno::IO::CSVHandler qw(
  convert_table_aoh_to_hoh
  get_headers
  load_exposures
  open_filehandle
  read_csv
  read_mapping_file
  read_redcap_dict_file
  read_sqldump
  sqldump2csv
  transpose_omop_data_structure
  write_csv
);

{
    my $self = bless { debug => 0, verbose => 0 }, 'Convert::Pheno';
    my $data = {
        PERSON => [
            { person_id => 2, gender_concept_id => 1 },
            { person_id => 1, gender_concept_id => 2 },
        ],
        MEASUREMENT => [
            { person_id => 2, measurement_concept_id => 10 },
            { person_id => 2, measurement_concept_id => 11 },
        ],
        OBSERVATION => [],
        CONDITION_OCCURRENCE => [],
        PROCEDURE_OCCURRENCE => [],
        DRUG_EXPOSURE => [],
        VISIT_OCCURRENCE => [],
        CONCEPT => [],
    };

    my $aoh = transpose_omop_data_structure( $self, $data );
    is( scalar @$aoh, 2, 'transpose_omop_data_structure returns one entry per person' );
    is( $aoh->[0]{PERSON}{person_id}, 1, 'transpose_omop_data_structure sorts by person_id' );
    is( scalar @{ $aoh->[1]{MEASUREMENT} }, 2, 'transpose_omop_data_structure keeps array tables grouped' );

    for my $ids ( [qw(2 10 101)], [qw(P2 P10 P101)] ) {
        my $rows = { PERSON => [map { +{person_id => $_} } reverse @$ids] };
        my $sorted = transpose_omop_data_structure( $self, $rows );
        is_deeply( [map { $_->{PERSON}{person_id} } @$sorted], $ids, 'preserves natural person order' );
    }
}

{
    my $data = {
        CONCEPT => [
            { concept_id => 10, concept_name => 'Ten' },
            { concept_id => 20, concept_name => 'Twenty' },
        ],
        PERSON => [
            { person_id => 1, gender_concept_id => 8507 },
            { person_id => 2, gender_concept_id => 8532 },
        ],
        VISIT_OCCURRENCE => [
            { visit_occurrence_id => 5, person_id => 1 },
        ],
    };

    my $concept = convert_table_aoh_to_hoh( $data, 'CONCEPT', {} );
    is( $concept->{10}{concept_name}, 'Ten', 'convert_table_aoh_to_hoh indexes CONCEPT by concept_id' );
    is( scalar @{ $data->{CONCEPT} }, 0, 'convert_table_aoh_to_hoh drains the source array for CONCEPT' );

    my $person = convert_table_aoh_to_hoh( $data, 'PERSON', {} );
    is( $person->{2}{gender_concept_id}, 8532, 'convert_table_aoh_to_hoh indexes PERSON by person_id' );

    my $visit = convert_table_aoh_to_hoh( $data, 'VISIT_OCCURRENCE', {} );
    is( $visit->{5}{person_id}, 1, 'convert_table_aoh_to_hoh indexes VISIT_OCCURRENCE by visit_occurrence_id' );
}

{
    my $headers = get_headers(
        [
            { alpha => 1, beta => 2, nested => { ignore => 1 } },
            { beta => 3, gamma => 4 },
        ]
    );
    is_deeply( $headers, [ 'alpha', 'beta', 'gamma' ], 'get_headers collects scalar keys and skips nested refs' );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $file = "$tmpdir/exposures.tsv";
    open my $fh, '>', $file or die $!;
    print {$fh} "concept_id\tlabel\n101\tAlpha\n202\tBeta\n";
    close $fh;

    my $exposures = load_exposures($file);
    is_deeply( $exposures, { 101 => 1, 202 => 1 }, 'load_exposures returns concept_id lookup hash' );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $plain = "$tmpdir/plain.txt";
    my $gz    = "$tmpdir/plain.txt.gz";

    my $fh_plain = open_filehandle( $plain, 'w' );
    print {$fh_plain} "hello\n";
    close $fh_plain;

    my $fh_plain_r = open_filehandle( $plain, 'r' );
    my $plain_content = do { local $/; <$fh_plain_r> };
    close $fh_plain_r;
    is( $plain_content, "hello\n", 'open_filehandle reads plain files' );

    my $fh_gz = open_filehandle( $gz, 'w' );
    print {$fh_gz} "hello-gz\n";
    close $fh_gz;

    my $fh_gz_r = open_filehandle( $gz, 'r' );
    my $gz_content = do { local $/; <$fh_gz_r> };
    close $fh_gz_r;
    is( $gz_content, "hello-gz\n", 'open_filehandle reads gzipped files' );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $gz = "$tmpdir/redcap_dictionary.csv.gz";

    my $fh = open_filehandle( $gz, 'w' );
    print {$fh}
      "Variable / Field Name;Choices, Calculations, OR Slider Labels;Field Label\n";
    print {$fh} "sex;1, Male | 2, Female;Sex\n";
    close $fh;

    my $dict = read_redcap_dict_file( { redcap_dictionary => $gz } );
    is( $dict->field_label('sex'), 'Sex', 'read_redcap_dict_file reads gzipped REDCap dictionaries into a dictionary object' );
    is( $dict->choice_label( 'sex', 1 ), 'Male', 'read_redcap_dict_file populates labels from gzipped REDCap dictionaries' );
    is( $dict->choice_label( 'sex', 2 ), 'Female', 'read_redcap_dict_file preserves all label mappings from gzipped REDCap dictionaries' );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $file = "$tmpdir/redcap_dictionary_complex.csv";

    my $fh = open_filehandle( $file, 'w' );
    print {$fh}
      "Variable / Field Name;Choices, Calculations, OR Slider Labels;Field Label\n";
    print {$fh}
      "severity;1, Mild, moderate symptoms | 2, Severe symptoms;Severity\n";
    print {$fh}
      "calc;[foo]+[bar];Calculated field\n";
    close $fh;

    my $dict = read_redcap_dict_file( { redcap_dictionary => $file } );
    is(
        $dict->choice_label( 'severity', 1 ),
        'Mild, moderate symptoms',
        'read_redcap_dict_file preserves commas inside REDCap choice labels',
    );
    is(
        $dict->choice_label( 'severity', 2 ),
        'Severe symptoms',
        'read_redcap_dict_file still parses later REDCap choice labels',
    );
    ok(
        !$dict->has_choice_labels('calc'),
        'read_redcap_dict_file leaves non-choice REDCap dictionary content unparsed',
    );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $file = "$tmpdir/raw.csv";
    open my $fh, '>', $file or die $!;
    print {$fh} "id;decimal;code\n";
    print {$fh} "00123;12,5;A01\n";
    close $fh;

    my $coerced = read_csv( { in => $file, sep => ';' } );
    is( $coerced->[0]{id}, 123, 'read_csv coerces numeric-looking identifiers by default' );
    is( $coerced->[0]{decimal}, 12.5, 'read_csv normalizes locale-style decimals in coercing mode' );

    my $raw = read_csv( { in => $file, sep => ';', coerce_numbers => 0 } );
    is( $raw->[0]{id}, '00123', 'read_csv can preserve leading-zero identifiers in raw-string mode' );
    is( $raw->[0]{decimal}, '12,5', 'read_csv raw-string mode preserves original scalar text' );
}

subtest 'one record, inferred headers and concatenated gzip members' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $single = { id => '0004', label => "micro \x{3bc}", nested => { x => 1 } };
    is_deeply( get_headers($single), [qw(id label)], 'single row excludes nested fields' );
    for my $ext (qw(csv csv.gz tsv tsv.gz)) {
        my $file = "$dir/data.$ext";
        my $sep = $ext =~ /^tsv/ ? "\t" : ';';
        write_csv({ filepath => $file, data => $single, sep => $sep });
        is_deeply( read_csv({ in => $file, coerce_numbers => 0 }),
            [{ id => '0004', label => "micro \x{3bc}" }], "$ext preserves codes and non-ASCII text" );
    }
    my $file = "$dir/members.txt.gz";
    for my $line (qw(first second)) {
        my $out = open_filehandle($file, 'a', raw => 1);
        print {$out} "$line\n";
        close $out;
    }
    my $in = open_filehandle($file, 'r', raw => 1);
    is_deeply( [ <$in> ], ["first\n", "second\n"], 'each appended gzip member is readable' );
    close $in;
    eval { write_csv({ filepath => "$dir/wrong.json", data => $single, sep => ';' }) };
    like( $@, qr/Extensions allowed/, 'do not write CSV under another format' );
    ok( !-e "$dir/wrong.json", 'extension rejected before opening the destination' );
    for my $headers (undef, []) {
        eval { sqldump2csv( { PERSON => [$single] }, $dir, { PERSON => $headers } ) };
        like( $@, qr/No header data found for table 'PERSON'/, 'never guess a SQL export header' );
    }
};

subtest 'headers are checked before rows are mapped' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $file = "$dir/PERSON.csv";
    my $fh = open_filehandle($file, 'w');
    close $fh;
    for my $omop (0, 1) {
        eval { read_csv({ in => $file, omop => $omop }) };
        like( $@, qr/header/i, 'zero-byte input is not the same as a table containing only headers' );
    }
    eval { read_redcap_dict_file({ redcap_dictionary => $file }) };
    like( $@, qr/header/i, 'empty REDCap dictionary also requires a header' );
    $fh = open_filehandle($file, 'w');
    print {$fh} "PERSON_ID;gender_concept_id\n";
    close $fh;
    is_deeply( read_csv({ in => $file, omop => 1 }), [], 'header-only file is valid' );
    $fh = open_filehandle($file, 'w');
    print {$fh} "PERSON_ID;person_id\n1;2\n";
    close $fh;
    eval { read_csv({ in => $file, omop => 1 }) };
    like( $@, qr/Duplicate OMOP column <person_id>/, 'case-folded headers must not overwrite one another' );
    my $mapping = read_mapping_file({ mapping_file => 't/fixtures/csv/in/csv_mapping.yaml' });
    is( $mapping->{source}{profile}, 'csv', 'the reader can locate the installed mapping schema directly' );
};

subtest 'truncated quotes must not silently discard the end of a file' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $file = "$dir/data.csv";
    for my $dictionary (0, 1) {
        my $fh = open_filehandle($file, 'w');
        print {$fh} $dictionary ? "Variable / Field Name;Field Label\n" : "id;name\n";
        print {$fh} "valid;first\nlast;\"unfinished\n";
        close $fh;
        eval {
            $dictionary ? read_redcap_dict_file({ redcap_dictionary => $file })
                        : read_csv({ in => $file });
        };
        like( $@, qr/CSV|quoted|parse/i, 'incomplete final record stops the import' );
        unlike( $@, qr/unfinished/, 'error does not include data values' );
    }
};

subtest 'SQL limits count data rows, not headers or preceding tables' => sub {
    my $dir = tempdir( CLEANUP => 1 );
    my $sql = "$dir/test.sql";
    my $fh = open_filehandle($sql, 'w');
    print {$fh} "COPY study.person (person_id, person_source_value) FROM stdin;\n";
    print {$fh} "$_\t00$_\n" for 1 .. 1001;
    print {$fh} "\\.\nCOPY study.concept (concept_id, concept_code) FROM stdin;\n7\t007\n\\.\n";
    close $fh;
    my $report = Convert::Pheno::Audit::Conversion->new('omop2bff');
    my $self = { verbose => 1, debug => 1, _report => $report, max_lines_sql => 1000,
        omop_tables => [qw(PERSON CONCEPT)] };
    my ( $csv_data, $participants, $lookup, $log );
    {
        open my $capture, '>', \$log or die $!;
        local *STDOUT = $capture;
        my ($data, $headers) = read_sqldump( { in => $sql, self => $self, table_headers => {} } );
        sqldump2csv( $data, $dir, $headers );
        $csv_data = read_csv( { in => "$dir/PERSON.csv", sep => "\t", omop => 1, self => $self } );
        $lookup = convert_table_aoh_to_hoh($data, 'CONCEPT', $self);
        $participants = transpose_omop_data_structure($self, $data);
    }
    is_deeply( $report->summary->{truncated}, { PERSON => 1000 }, 'only the capped table is marked' );
    is( scalar @$participants, 1000, 'all included people grouped' );
    is( $lookup->{7}{concept_code}, '007', 'next table still read after the limit' );
    is( $csv_data->[999]{person_source_value}, '001000', 'SQL to CSV retains the last included source key' );
    like( $log, qr/Rows read: 1000/, 'progress on the correct data row' );
    like( $log, qr/RAM Usage/, 'verbose mode reports memory usage' );
    unlike( $log, qr/001000/, 'progress excludes source identifiers' );
};

done_testing();
