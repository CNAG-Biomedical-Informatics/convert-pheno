#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
use IO::Uncompress::Gunzip;
use File::Basename qw(dirname);
use File::Spec;
use File::Temp qw(tempdir);
use Convert::Pheno::Execution::Files qw(execute_file_conversion);
use Convert::Pheno::IO::CSVHandler qw(read_sqldump);
use JSON::XS qw(decode_json);
use Test::ConvertPheno qw(
  build_convert
  slurp_file
  temp_output_file
  test_ohdsi_db_dir
  write_csv_rows
  write_zip_from_files
);

sub gunzip_file_content {
    my ($file) = @_;
    my $z = IO::Uncompress::Gunzip->new($file)
      or die "Cannot gunzip '$file': $IO::Uncompress::Gunzip::GunzipError";
    my $content = do { local $/; <$z> };
    $z->close();
    return $content;
}

{
    my $tmp_file = temp_output_file( suffix => '.json.gz' );
    my $convert  = build_convert(
        in_files       => ['t/fixtures/omop/5.4/in/gz/omop_cdm_eunomia.sql.gz'],
        out_file       => $tmp_file,
        stream         => 1,
        omop_tables    => ['DRUG_EXPOSURE'],
        max_lines_sql  => 2700,
        sep            => ',',
        method         => 'omop2bff',
    );

    $convert->omop2bff;

    is(
        gunzip_file_content('t/fixtures/omop/5.4/out/bff/2.3.0/individuals_drug_exposure.json.gz'),
        gunzip_file_content($tmp_file),
        'omop2bff stream SQL.gz matches reference output',
    );
}

{
    my $directory = tempdir( CLEANUP => 1 );
    my $archive = File::Spec->catfile( $directory, 'omop-stream.zip' );
    write_zip_from_files(
        $archive,
        [ map {
            +{
                file => "t/fixtures/omop/5.4/in/gz/$_.csv.gz",
                name => "tables/$_.csv.gz",
            }
        } qw(PERSON CONCEPT DRUG_EXPOSURE) ],
    );

    my $tmp_file = temp_output_file( suffix => '.json.gz' );
    my $convert  = build_convert(
        in_files       => [$archive],
        out_file       => $tmp_file,
        ohdsi_db       => 1,
        path_to_ohdsi_db => test_ohdsi_db_dir(),
        stream         => 1,
        max_lines_sql  => 2700,
        sep            => "\t",
        method         => 'omop2bff',
    );

    $convert->omop2bff;
    is(
        gunzip_file_content('t/fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json.gz'),
        gunzip_file_content($tmp_file),
        'omop2bff streams ZIP-packaged CSV.gz tables without changing output',
    );
    my ($extracted) = grep { /DRUG_EXPOSURE\.csv\.gz\z/ }
      @{ $convert->{filepaths_csv} || [] };
    ok( defined $extracted, 'streaming records the extracted clinical table path' );
    ok( !-d dirname($extracted), 'temporary OMOP ZIP extraction is cleaned after conversion' );
}

{
    my $tmp_file = temp_output_file( suffix => '.json.gz' );
    my $convert  = build_convert(
        in_files => [
            't/fixtures/omop/5.4/in/gz/PERSON.csv.gz',
            't/fixtures/omop/5.4/in/gz/CONCEPT.csv.gz',
            't/fixtures/omop/5.4/in/gz/DRUG_EXPOSURE.csv.gz',
        ],
        out_file      => $tmp_file,
        ohdsi_db      => 1,
        path_to_ohdsi_db => test_ohdsi_db_dir(),
        stream        => 1,
        max_lines_sql => 2700,
        sep           => "\t",
        method        => 'omop2bff',
    );

    $convert->omop2bff;
    is(
        gunzip_file_content('t/fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json.gz'),
        gunzip_file_content($tmp_file),
        'omop2bff stream CSV.gz matches reference output',
    );
}

subtest 'invalid final CSV record does not publish an incomplete conversion' => sub {
    my $root = tempdir(CLEANUP => 1);
    my @files = map { "$root/$_.csv" } qw(PERSON CONCEPT CONDITION_OCCURRENCE);
    write_csv_rows( $files[0], [qw(person_id gender_concept_id birth_datetime)],
        [{ person_id => 2, gender_concept_id => 8532, birth_datetime => '1990-01-01 00:00:00' }] );
    write_csv_rows( $files[1], [qw(concept_id concept_name vocabulary_id concept_code)],
        [{ concept_id => 8532, concept_name => 'Female', vocabulary_id => 'Gender', concept_code => 'F' },
         { concept_id => 90, concept_name => 'Diagnosis', vocabulary_id => 'Test', concept_code => 'diag' }] );
    write_csv_rows( $files[2], [qw(person_id condition_concept_id condition_start_date)],
        [{ person_id => 2, condition_concept_id => 90, condition_start_date => '2025-03-10' }] );
    my $out = "$root/individuals.json";
    my %request = ( method => 'omop2bff', in_files => \@files, out_file => $out, sep => ';',
        omop_tables => ['CONDITION_OCCURRENCE'], entities => ['individuals'], stream => 1 );
    my $log;
    {
        open my $capture, '>', \$log or die $!;
        local *STDOUT = $capture;
        execute_file_conversion( build_convert(%request, verbose => 1), \%request );
    }
    my $previous = slurp_file($out);
    is( decode_json($previous)->{diseases}[0]{diseaseCode}{id}, 'Test:diag', 'control file is readable' );
    like( $log, qr/Rows total:\s+1/, 'verbose stream counts complete rows' );
    open my $fh, '>>:raw', $files[2] or die $!;
    print {$fh} "2;90;2025-03-11\n2;90;\"unfinished\n";
    close $fh or die $!;
    for my $stream (1, 0) {
        $request{stream} = $stream;
        eval { execute_file_conversion( build_convert(%request), \%request ) };
        like( $@, qr/quoted|CSV_XS/i, "stream=$stream fails on truncated final row" );
        is( slurp_file($out), $previous, 'previous output is unchanged' );
    }
};

subtest 'SQL streaming counts rows, not just emitted records' => sub {
    my $root = tempdir(CLEANUP => 1);
    my $sql = "$root/stream.sql";
    open my $fh, '>:raw', $sql or die $!;
    print {$fh} join "\r\n",
        'COPY study.person (person_id, gender_concept_id, birth_datetime) FROM stdin;',
        "1\t8532\t1970-01-01 00:00:00", "2\t\t1970-01-01 00:00:00", '\.',
        'COPY study.concept (concept_id, concept_name, concept_code, vocabulary_id) FROM stdin;',
        "8532\tFemale\tF\tGender", '\.',
        'COPY study.condition_occurrence (person_id, condition_start_date) FROM stdin;',
        "1\t2020-05-01", "2\t2021-05-01", "1\t2022-05-01", '\.', '';
    close $fh or die $!;
    for my $limit (0, 2) {
        my $file = "$root/$limit.json";
        my $convert = build_convert(
            in_files => [$sql], method => 'omop2bff', stream => 1, out_file => $file,
            omop_tables => [qw(CONDITION_OCCURRENCE MEASUREMENT)], max_lines_sql => $limit,
            collect_report => 1, verbose => 1,
        );
        my $log;
        {
            open my $capture, '>', \$log or die $!;
            local *STDOUT = $capture;
            $convert->omop2bff;
        }
        my @people = map { decode_json($_) } split /\n/, slurp_file($file);
        is_deeply( [map { $_->{id} } @people], $limit ? [1] : [1,1], 'no null output for incomplete person' );
        my $stage = $convert->conversion_report->{stages}[0];
        is_deeply( $stage->{truncated}, $limit ? { CONDITION_OCCURRENCE => 2 } : undef,
            'limit is checked against parsed rows, not valid people' );
        like( $log, qr/Mode : --stream/, 'mode shown in diagnostic output' );
    }
    open $fh, '>>:raw', $sql or die $!;
    print {$fh} "COPY study.measurement (person_id, measurement_date) FROM stdin;\n9\t2024-01-01\n\\.\n";
    close $fh or die $!;
    my $bad = build_convert(
        in_files => [$sql], method => 'omop2bff', stream => 1, out_file => "$root/bad.json",
        omop_tables => ['MEASUREMENT'], max_lines_sql => 0,
    );
    eval { $bad->omop2bff };
    like( $@, qr/could not find person_id:9/, 'unmatched person requires a complete PERSON table' );
};

subtest 'standalone SQL stream locates COPY blocks without an index' => sub {
    my $root = tempdir(CLEANUP => 1);
    my $sql = "$root/standalone.sql";
    open my $fh, '>:raw', $sql or die $!;
    print {$fh} join "\r\n",
        'COPY study.person (person_id) FROM stdin;', '7', '\.',
        'COPY "study".condition_occurrence (PERSON_ID, CONDITION_START_DATE) FROM stdin;',
        "7\t2024-01-02", '\.',
        'COPY study.observation (person_id) FROM stdin;', '9', '\.', '';
    close $fh or die $!;
    my $index = {};
    read_sqldump({
        in => $sql,
        self => {omop_tables => ['PERSON'], prev_omop_tables => ['CONDITION_OCCURRENCE']},
        stream_index => $index, table_headers => {},
    });
    my $table = 'CONDITION_OCCURRENCE';
    for my $mode (undef, $index) {
        open my $in, '<:raw:encoding(UTF-8)', $sql or die $!;
        my @fields = Convert::Pheno::IO::CSVHandler::_stream_table_headers($in, $table, $mode);
        is_deeply(\@fields, [qw(person_id condition_start_date)], 'stream reads the requested header');
        is(scalar <$in>, "7\t2024-01-02\r\n", 'handle positioned at the first row, not the next table');
        my @absent = Convert::Pheno::IO::CSVHandler::_stream_table_headers($in, 'MEASUREMENT', $mode);
        is_deeply(\@absent, [], 'an absent COPY block emits no unrelated rows');
        close $in;
    }
};

done_testing();
