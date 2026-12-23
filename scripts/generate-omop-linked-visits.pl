#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use File::Path qw(make_path);
use DBI;
use DBD::SQLite::Constants qw(SQLITE_OPEN_READONLY);
use Convert::Pheno::IO::CSVHandler qw(read_csv read_sqldump write_csv);

my $in = "$Bin/../t/fixtures/omop/5.4/in";
my $out = shift // "$in/linked_visits";
my $db = shift // "$Bin/../share/db/v0/ohdsi.db";
die "Usage: $0 [output-directory [ohdsi.db]]\n" if @ARGV;

# Read the entire adapted dump: the first 500 rows of each table do not form a cohort.
my ($data, $columns) = read_sqldump({
    in => "$in/omop_cdm_eunomia.sql",
    self => { max_lines_sql => 0, omop_tables => [qw(PERSON DRUG_EXPOSURE VISIT_OCCURRENCE CONCEPT)] },
});
$data->{SPECIMEN} = read_csv({
    in => "$in/SPECIMEN.csv", sep => ';', omop => 1,
    table => 'SPECIMEN', table_headers => $columns,
});

my %visit = map { $_->{visit_occurrence_id} => $_ } @{$data->{VISIT_OCCURRENCE}};
my @drugs = grep {
    my $v = $visit{$_->{visit_occurrence_id} // ''};
    $v && $v->{person_id} eq $_->{person_id}
        && $_->{drug_exposure_start_date} ge $v->{visit_start_date}
        && $_->{drug_exposure_start_date} le $v->{visit_end_date}
} @{$data->{DRUG_EXPOSURE}};
my %people = map { $_->{person_id} => 1 } @drugs, @{$data->{SPECIMEN}};
my %visits = map { $_->{visit_occurrence_id} => 1 } @drugs;
$data->{DRUG_EXPOSURE} = \@drugs;
$data->{PERSON} = [grep { $people{$_->{person_id}} } @{$data->{PERSON}}];
$data->{VISIT_OCCURRENCE} = [grep { $visits{$_->{visit_occurrence_id}} } @{$data->{VISIT_OCCURRENCE}}];
for my $v (@{$data->{VISIT_OCCURRENCE}}) {
    $v->{preceding_visit_occurrence_id} = undef unless $visits{$v->{preceding_visit_occurrence_id} // ''};
}
die "Unexpected Eunomia subset; check the source dump\n"
    unless @drugs == 165 && @{$data->{VISIT_OCCURRENCE}} == 150 && @{$data->{PERSON}} == 151;

# Prefer the original Eunomia vocabulary. Fill only missing codes from the v0 snapshot.
my %needed;
for my $table (qw(PERSON DRUG_EXPOSURE VISIT_OCCURRENCE SPECIMEN)) {
    my @codes = grep { /_concept_id$/ } @{$columns->{$table}};
    for my $row (@{$data->{$table}}) {
        for my $key (keys %$row) {
            $row->{$key} = undef if defined $row->{$key} && $row->{$key} eq '\N';
        }
        $needed{$_} = 1 for grep { $_ } @{$row}{@codes};
    }
}
my %concept = map { $_->{concept_id} => $_ } @{$data->{CONCEPT}};
my $dbh = DBI->connect("dbi:SQLite:dbname=$db", '', '', {
    RaiseError => 1, sqlite_open_flags => SQLITE_OPEN_READONLY,
});
my $lookup = $dbh->prepare('SELECT *, label AS concept_name, id AS concept_code FROM OHDSI_table WHERE concept_id = ?');
for my $id (sort { $a <=> $b } keys %needed) {
    next if $concept{$id};
    $lookup->execute($id);
    my $row = $lookup->fetchrow_hashref or die "Missing OHDSI concept $id\n";
    $row->{$_} =~ s/^(\d{4})(\d\d)(\d\d)$/$1-$2-$3/ for qw(valid_start_date valid_end_date);
    $concept{$id} = $row;
}
$data->{CONCEPT} = [map { $concept{$_} } sort { $a <=> $b } keys %needed];

make_path($out);
for my $table (qw(CONCEPT PERSON DRUG_EXPOSURE VISIT_OCCURRENCE SPECIMEN)) {
    write_csv({ filepath => "$out/$table.csv", sep => ';', headers => $columns->{$table}, data => $data->{$table} });
    print "$table: ", scalar @{$data->{$table}}, " rows\n";
}
