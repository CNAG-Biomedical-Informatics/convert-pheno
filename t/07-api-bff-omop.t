#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Temp qw(tempdir);
use Test::More;
use Test::ConvertPheno qw(build_convert load_csv_table slurp_file test_ohdsi_db_dir);

my $convert = build_convert(
    in_file   => 't/fixtures/bff/2.0.0/in/roundtrip/individuals.json',
    ohdsi_db  => 1,
    path_to_ohdsi_db => test_ohdsi_db_dir(),
    method    => 'bff2omop',
);

my $got = $convert->bff2omop;

my %expected = (
    PERSON               => load_csv_table('t/fixtures/bff/2.0.0/out/omop/5.4/eunomia_PERSON.csv'),
    CONDITION_OCCURRENCE => load_csv_table('t/fixtures/bff/2.0.0/out/omop/5.4/eunomia_CONDITION_OCCURRENCE.csv'),
    OBSERVATION          => load_csv_table('t/fixtures/bff/2.0.0/out/omop/5.4/eunomia_OBSERVATION.csv'),
    PROCEDURE_OCCURRENCE => load_csv_table('t/fixtures/bff/2.0.0/out/omop/5.4/eunomia_PROCEDURE_OCCURRENCE.csv'),
);

for my $table ( sort keys %expected ) {
    ok( exists $got->{$table}, "$table table is present" );
    my @headers = sort keys %{ $expected{$table}[0] };
    my @normalized = map {
        my $source = $_;
        my %row = map { $_ => ( exists $source->{$_} ? $source->{$_} : '' ) } @headers;
        \%row;
    } @{ $got->{$table} };
    is_deeply( \@normalized, $expected{$table}, "$table matches fixture" );
}

subtest 'Desktop BFF example preserves the source and audits the cleaned lookup' => sub {
    my $tmp = tempdir(CLEANUP => 1);
    my $desktop = build_convert(
        method           => 'bff2omop',
        in_file          => 't/fixtures/bff/2.0.0/in/individuals.json',
        ohdsi_db         => 1,
        path_to_ohdsi_db => test_ohdsi_db_dir(),
        term_audit_file  => "$tmp/audit.tsv",
    );
    my $tables = $desktop->bff2omop;
    my $label = 'Cannulation of lymphatic duct';
    my $source = "OPCS(v4-0.0):$label";
    my ($procedure) = grep { $_->{procedure_source_value} eq $source }
      @{ $tables->{PROCEDURE_OCCURRENCE} };
    is( $procedure->{procedure_concept_id}, 4072153, 'original procedure label maps to the standard concept' );
    is( $procedure->{procedure_source_concept_id}, 0, 'target concept does not replace the unknown source code' );

    my %audit = map { $_->{source_value} => $_ } @{ $desktop->term_audit_review->{rows} };
    my $row = $audit{'OPCS4:T89.4'};
    is( $row->{source_label}, $source, 'review keeps the original BFF label' );
    is( $row->{lookup_query}, $label, 'review shows the exact query used' );
    is( $row->{converted_term_id}, 'SNOMED:178324008', 'review identifies the matched procedure' );
    is( $audit{'OPCS4:T77.2'}{lookup_query}, 'Wide excision of muscle', 'unresolved queries are also cleaned' );
    is( $audit{'OPCS4:T77.2'}{review_action}, 'resolve_or_accept_fallback', 'an absent label remains unresolved' );

    my $review = $audit{'OPCS4:L46.3'};
    is( $review->{source_label}, 'OPCS(v4-0.0):Ligation of visceral branch of abdominal aorta NEC',
        'review keeps the complete overlength label' );
    like( $review->{source_value_note}, qr/50 characters: used source ID/,
        'review explains why the source column contains the code' );
    my ($original) = grep { $_->{procedure_source_value} eq 'OPCS4:L46.3' }
      @{ $tables->{PROCEDURE_OCCURRENCE} };
    is( $original->{procedure_concept_id}, 0, 'does not assign a replacement based on the label' );
    is( $original->{procedure_source_concept_id}, 0, 'inactive SNOMED matches do not replace the OPCS source ID' );
    is( $review->{review_action}, 'review_mapping', 'reports an ineligible exact label separately' );
    is( $review->{decision_reason}, 'inactive_exact_label', 'explains why the identical label was rejected' );
    is( $review->{fallback_action}, 'concept_0', 'records the actual fallback' );
    is( $review->{best_candidate_label}, 'Ligation of artery', 'suggests the common standard target' );
    is( $review->{best_candidate_id}, 'OHDSI:4101470', 'identifies the suggested OMOP concept' );
    ok( !defined $review->{best_candidate_score}, 'a relationship is not a similarity score' );
    like( $review->{mapping_path}, qr/SNOMED:554721000000105.*SNOMED:175537008.*Maps to: SNOMED:25381003/,
        'both inactive codes and the shared target are traceable' );
    like( slurp_file("$tmp/audit.tsv"), qr/\t\Q$review->{mapping_path}\E$/m, 'TSV contains the same evidence' );
};

done_testing();
