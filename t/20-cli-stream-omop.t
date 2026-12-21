#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Config;
use IO::Compress::Gzip qw(gzip $GzipError);
use JSON::XS qw(decode_json);
use Test::More;
use Test::ConvertPheno qw(
  cli_script_path
  temp_output_file
  test_tmpdir
  gunzip_file_content
  slurp_file
  test_ohdsi_db_dir
  run_command_capture
);

my $cli = cli_script_path();
plan skip_all => "convert-pheno CLI not found at $cli" unless -f $cli;
plan skip_all => 'Skipping CLI stream tests on ld architectures due to known issues'
  if $Config{archname} =~ /-ld\b/;

my $tmpdir = test_tmpdir();
my $test_ohdsi_db_dir = test_ohdsi_db_dir();

sub run_cli {
    my (@cmd) = @_;
    my ( $status, $stdout, $stderr ) =
      run_command_capture( command => \@cmd );
    return ( $status, $stdout . $stderr );
}

{
    my $tmp_file = temp_output_file( suffix => '.json.gz', dir => $tmpdir );
    my @cmd = (
        $^X,
        $cli,
        '-iomop',
        't/fixtures/omop/5.4/in/gz/omop_cdm_eunomia.sql.gz',
        '-obff',           $tmp_file,
        '--stream',
        '--omop-tables',   'DRUG_EXPOSURE',
        '--max-lines-sql', 2700,
        '-O',
        '--test',
    );

    my ( $status, $output ) = run_cli(@cmd);
    diag($output) if $status != 0 && defined $output && length $output;
    is( $status, 0, 'CLI omop2bff stream SQL.gz exits successfully' );
    is(
        gunzip_file_content('t/fixtures/omop/5.4/out/bff/2.3.0/individuals_drug_exposure.json.gz'),
        gunzip_file_content($tmp_file),
        'CLI omop2bff stream SQL.gz matches reference output',
    );
}

{
    my $tmp_file = temp_output_file( suffix => '.json.gz', dir => $tmpdir );
    my @cmd = (
        $^X,
        $cli,
        '-iomop',
        't/fixtures/omop/5.4/in/gz/PERSON.csv.gz',
        't/fixtures/omop/5.4/in/gz/CONCEPT.csv.gz',
        't/fixtures/omop/5.4/in/gz/DRUG_EXPOSURE.csv.gz',
        '-obff',                $tmp_file,
        '--stream',
        '--ohdsi-db',
        '--path-to-ohdsi-db',  $test_ohdsi_db_dir,
        '--sep',                "\t",
        '--max-lines-sql',      2700,
        '-O',
        '--test',
    );

    my ( $status, $output ) = run_cli(@cmd);
    diag($output) if $status != 0 && defined $output && length $output;
    is( $status, 0, 'CLI omop2bff stream CSV.gz exits successfully' );
    is(
        gunzip_file_content('t/fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json.gz'),
        gunzip_file_content($tmp_file),
        'CLI omop2bff stream CSV.gz matches reference output',
    );
}

subtest 'SQL streaming keeps requested order and per-table limits' => sub {
    # A multibyte character before the first event distinguishes byte offsets
    # from character counts. Both event tables precede PERSON in the dump.
    my $dump = join "\n",
      "-- Caf\xc3\xa9",
      'COPY test.condition_occurrence (person_id, condition_start_date) FROM stdin;',
      "1\t2020-05-01", "1\t2021-05-01", '\.',
      'COPY "test".procedure_occurrence (person_id, procedure_date) FROM stdin;',
      "1\t2022-05-01", "1\t2023-05-01", '\.',
      'COPY test.person (person_id, gender_concept_id, birth_datetime) FROM stdin;',
      "1\t8532\t1980-01-01 00:00:00", '\.',
      'COPY test.concept (concept_id, concept_name, concept_code, vocabulary_id) FROM stdin;',
      "8532\tFemale\tF\tGender", '\.', '';

    for my $suffix (qw(.sql .sql.gz .crlf.sql .crlf.sql.gz)) {
        my $bytes = $suffix =~ /crlf/ ? $dump =~ s/\n/\r\n/gr : $dump;
        my $in  = temp_output_file( suffix => $suffix, dir => $tmpdir );
        my $out = temp_output_file( dir => $tmpdir );
        if ( $suffix =~ /\.gz$/ ) {
            gzip \$bytes => $in or die $GzipError;
        }
        else {
            open my $fh, '>:raw', $in or die $!;
            print {$fh} $bytes;
            close $fh or die $!;
        }
        my ( $status, $message ) = run_cli(
            $^X, $cli, '-iomop', $in, '-obff', $out, '--stream', '--test',
            '--omop-tables', qw(PROCEDURE_OCCURRENCE MEASUREMENT CONDITION_OCCURRENCE),
            '--max-lines-sql', 1,
        );
        is( $status, 0, "streams $suffix" ) or diag $message;
        next if $status;
        my @rows = map { decode_json($_) } split /\n/, slurp_file($out);
        is( scalar @rows, 2, 'one row per present table' );
        is( $rows[0]{interventionsOrProcedures}[0]{dateOfProcedure}, '2022-05-01', 'first procedure comes first' );
        is( $rows[1]{diseases}[0]{ageOfOnset}{iso8601duration}, 'P40Y', 'first condition comes second' );
    }
};

done_testing();
