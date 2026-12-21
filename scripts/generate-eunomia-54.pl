#!/usr/bin/env perl
# Rebuild the Convert-Pheno fixture, not a general-purpose CDM migration.
use strict;
use warnings;
use IO::Compress::Gzip qw(gzip $GzipError);
use File::Path qw(make_path);

my ($ddl_file, $dir) = @ARGV;
die "Usage: $0 OHDSI-postgresql-5.4-ddl.sql output-directory\n" unless @ARGV == 2;
open my $schema, '<:raw', $ddl_file or die "$ddl_file: $!";
my $ddl = do { local $/; <$schema> };
$ddl =~ s/\r\n/\n/g;
$ddl =~ s/\@cdmDatabaseSchema/"OMOP_cdm_eunomia"/g;
my %columns;
while ($ddl =~ /^CREATE TABLE "OMOP_cdm_eunomia"\.(\w+) \(\n(.*?)\);/msg) {
    my ($table, $definition) = ($1, $2);
    $columns{$table} = [ $definition =~ /^\s+("[^"]+"|\w+)\s+/mg ];
}
die "Expected OHDSI's 5.4 PostgreSQL DDL\n"
    unless keys(%columns) == 39 && $ddl =~ /cdm_version_concept_id/ && $ddl !~ /value_as_date/;

my %rename = (
    admitting_source_concept_id => 'admitted_from_concept_id',
    admitting_source_value      => 'admitted_from_source_value',
    discharge_to_concept_id     => 'discharged_to_concept_id',
    discharge_to_source_value   => 'discharged_to_source_value',
    visit_detail_parent_id      => 'parent_visit_detail_id',
    reveue_code_source_value    => 'revenue_code_source_value',
);

open my $src, '-|', 'git', 'show', '0.36:t/omop2bff/in/omop_cdm_eunomia.sql' or die $!;
binmode $src;
make_path("$dir/gz");
my $file = "$dir/omop_cdm_eunomia.sql";
open my $out, '>:raw', "$file.tmp" or die "$file.tmp: $!";
print {$out} <<'HEADER';
-- Eunomia 5.3.1 adapted for Convert-Pheno. See ../README.md.
-- DDL: OHDSI/CommonDataModel v5.5.0, inst/ddl/5.4/postgresql
CREATE SCHEMA "OMOP_cdm_eunomia";

HEADER
print {$out} $ddl;
my %seen;
while (<$src>) {
    next unless /^COPY "OMOP_cdm_eunomia"\.(\w+) \((.*?)\) FROM stdin;/;
    my ($table, $names) = ($1, $2);
    if ($table eq 'attribute_definition' || $table eq 'cohort_attribute') {
        die "Nonempty legacy table: $table" unless <$src> eq "\\.\n";
        next;
    }
    my $target = $columns{$table} or die "Unexpected table: $table";
    die "Duplicate table: $table" if $seen{$table}++;
    my %index;
    for my $field (split /, /, $names) {
        $index{$rename{$field} // $field} = scalar keys %index;
    }
    my @positions = @index{@$target};
    die "Would lose a field in $table" unless (grep { defined } @positions) == keys %index;
    print {$out} qq{\nCOPY "OMOP_cdm_eunomia".$table (}, join(', ', @$target), ") FROM stdin;\n";
    while (<$src>) {
        last if $_ eq "\\.\n";
        chomp;
        my @row = split /\t/, $_, -1;
        die "Unexpected width in $table at line $." unless @row == keys %index;
        if ($table eq 'cdm_source') {
            die "Not the original Eunomia dump" unless $row[$index{cdm_version}] eq 'v5.3.1';
            $row[$index{cdm_version}] = 'v5.4';
            $row[$index{cdm_release_date}] = '2026-12-21';
            $row[$index{cdm_etl_reference}] = 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/scripts/generate-eunomia-54.pl';
            $row[$index{source_description}] .= ' Adapted from Eunomia CDM 5.3.1 for Convert-Pheno.';
        }
        print {$out} join("\t", map {
            defined $positions[$_] ? $row[$positions[$_]]
                : $target->[$_] eq 'cdm_version_concept_id' ? 756265 : '\N'
        } 0 .. $#$target), "\n";
    }
    die "Incomplete COPY for $table" unless defined;
    if ($table eq 'concept') {
        print {$out} join("\t", 756265, 'OMOP CDM Version 5.4.0', 'Metadata', 'CDM',
            'CDM', 'S', 'CDM v5.4.0', '2021-09-25', '2099-12-31', '\N'), "\n";
    }
    print {$out} "\\.\n";
}
close $src or die "Cannot read the original fixture from tag 0.36\n";
die "Missing source tables" if grep { !$seen{$_} && !/^episode(?:_event)?$/ } keys %columns;
close $out or die $!;
gzip "$file.tmp" => "$dir/gz/omop_cdm_eunomia.sql.gz", Time => 0, Name => '' or die $GzipError;
rename "$file.tmp", $file or die $!;
