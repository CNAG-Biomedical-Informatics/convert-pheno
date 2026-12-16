#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Temp qw(tempdir);
use Test::More;
use Test::ConvertPheno qw(build_convert test_ohdsi_db_dir);
use Convert::Pheno::DB::SQLite qw(
  open_connections_SQLite close_connections_SQLite
);
use Convert::Pheno::OMOP::Vocabulary qw(resolve_standard_concept);

my $convert = build_convert(
    method           => 'bff2omop',
    ohdsi_db         => 1,
    path_to_ohdsi_db => test_ohdsi_db_dir(),
);
open_connections_SQLite($convert);

sub resolve {
    my (%arg) = @_;
    return resolve_standard_concept(
        {
            self         => $convert,
            mapping_type => $arg{mapping_type} // 'test',
            term         => $arg{term},
            domain       => $arg{domain},
            defined $arg{relationships}
            ? ( relationships => $arg{relationships} )
            : (),
        }
    );
}

subtest 'standard source identifier is retained directly' => sub {
    my $result = resolve(
        term   => { id => 'SNOMED:195662009', label => 'Acute viral pharyngitis' },
        domain => 'Condition',
    );
    is( $result->{concept_id}, 4112343, 'uses the standard Condition concept' );
    is( $result->{source_concept_id}, 4112343, 'retains the source concept identifier' );
    is( $result->{resolution}, 'identifier_standard', 'reports direct identifier resolution' );
};

subtest 'non-standard identifier follows Maps to' => sub {
    my $result = resolve(
        term   => { id => 'ICD10CM:E11', label => 'Type 2 diabetes mellitus' },
        domain => 'Condition',
    );
    is( $result->{concept_id}, 201826, 'uses the mapped standard SNOMED concept' );
    is( $result->{source_concept_id}, 1567956, 'retains the ICD10CM source concept' );
    is( $result->{resolution}, 'maps_to_standard', 'reports relationship resolution' );
};

subtest 'obsolete NDC source maps to a standard RxNorm Drug' => sub {
    my $result = resolve(
        term => {
            id    => 'NDC:00088500010',
            label => 'Fexofenadine hydrochloride 30 MG Oral Tablet',
        },
        domain => 'Drug',
    );
    is( $result->{concept_id}, 40223821, 'uses the RxNorm target concept' );
    is( $result->{source_concept_id}, 44957998, 'retains the obsolete NDC source concept' );
    is( $result->{target_id}, 'RxNorm:997488', 'returns the target vocabulary identifier' );
};

subtest 'domain-constrained label fallback avoids a wrong-domain identifier' => sub {
    my $result = resolve(
        term   => { id => 'LOINC:LP33332-5', label => 'metFORMIN' },
        domain => 'Drug',
    );
    is( $result->{concept_id}, 1503297, 'selects standard RxNorm metformin' );
    is( $result->{source_concept_id}, 44787139, 'retains the supplied LOINC source concept' );
    is( $result->{resolution}, 'domain_label_exact', 'reports domain label fallback' );
};

subtest 'label fallback can resolve a source term into another OMOP domain' => sub {
    my $result = resolve(
        term   => { id => 'LOINC:LA4457-3', label => 'White' },
        domain => 'Race',
    );
    is( $result->{concept_id}, 8527, 'selects the standard Race concept' );
    is( $result->{source_concept_id}, 45877987, 'retains the LOINC answer source concept' );
};

subtest 'wrong-domain match fails conservatively' => sub {
    my $result = resolve(
        term   => { id => 'LOINC:LA9367-9', label => 'Oral' },
        domain => 'Route',
    );
    is( $result->{concept_id}, 0, 'does not use the LOINC Meas Value as a Route' );
    is( $result->{source_concept_id}, 45878097, 'still records the supplied source concept' );
    is( $result->{decision_reason}, 'no_standard_concept', 'reports that no standard Route was found' );
};

subtest 'identifier prefix aliases are supported' => sub {
    my $result = resolve(
        term   => { id => 'SNOMEDCT:195662009', label => 'Acute viral pharyngitis' },
        domain => 'Condition',
    );
    is( $result->{concept_id}, 4112343, 'normalizes SNOMEDCT to the OHDSI SNOMED vocabulary' );
};

subtest 'exact label retry handles export formatting, not clinical qualifiers' => sub {
    for my $case (
        ['OPCS(v4.0.0): Plain chest X-ray', 'Procedure', 4163872],
        ['Type  2 diabetes mellitus', 'Condition', 201826],
        ['2 - kilogram', 'Unit', 9529],
        ['0 (White)', 'Race', 8527],
        ['Family history:Asthma', 'Condition', 0],
        ['2 - 5 kilogram', 'Unit', 0],
        ['OPCS(v4-0.0):Plain chest X-ray', 'Condition', 0],
    ) {
        my ($label, $domain, $id) = @$case;
        my $result = resolve( term => { label => $label }, domain => $domain );
        is( $result->{concept_id}, $id, "$domain: $label" );
    }
    my $ambiguous = resolve( term => { label => '0 (Negative)' }, domain => 'Meas Value' );
    is( $ambiguous->{decision_reason}, 'label_ambiguous', 'cleaning does not break ties' );
};

subtest 'ambiguous exact labels are not selected by row order' => sub {
    my $result = resolve(
        term   => { label => 'Oral' },
        domain => 'Observation',
    );
    is( $result->{concept_id}, 0, 'returns concept 0 for multiple standard Observation matches' );
    is( $result->{decision_reason}, 'label_ambiguous', 'reports exact-label ambiguity' );
};

close_connections_SQLite($convert);

my $fuzzy_convert = build_convert(
    method           => 'bff2omop',
    ohdsi_db         => 1,
    path_to_ohdsi_db => test_ohdsi_db_dir(),
    search           => 'fuzzy',
);
open_connections_SQLite($fuzzy_convert);

subtest 'fuzzy fallback remains constrained to the target domain' => sub {
    my $result = resolve_standard_concept(
        {
            self         => $fuzzy_convert,
            mapping_type => 'disease',
            term         => { label => 'Streptococal sore throat' },
            domain       => 'Condition',
        }
    );
    is( $result->{concept_id}, 28060, 'accepts a one-token spelling variant' );
    is( $result->{target_domain}, 'Condition', 'returns only a Condition candidate' );
    is( $result->{resolution}, 'domain_label_similarity', 'reports similarity resolution' );
};

close_connections_SQLite($fuzzy_convert);

subtest 'exact label evidence never changes the assigned OMOP concept' => sub {
    my $tmp = tempdir(CLEANUP => 1);
    my $instance = build_convert(
        method => 'bff2omop', ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
    );
    open_connections_SQLite($instance);
    my $lookup = sub {
        my ($label, $domain) = @_;
        return resolve_standard_concept({
            self => $instance, term => {label => $label}, domain => $domain,
            mapping_type => 'test',
        });
    };
    my $without = $lookup->('kg', 'Unit');
    ok( !grep(/^review_label_/, keys %{ $instance->{sth}{ohdsi}{standard_concept} }),
        'no extra queries when the audit is off' );
    delete $instance->{_ohdsi_standard_concept_cache};
    $instance->{term_audit_file} = "$tmp/audit.tsv";
    is_deeply( $lookup->('kg', 'Unit'), $without, 'audit on and off return identical results' );
    is( $lookup->('kg', 'Unit')->{concept_id}, 0, 'a cached suggestion is not assigned' );
    $lookup->('kg', 'Procedure');
    $lookup->('Hemoglobin', 'Observation');
    $lookup->('Suture open wound', 'Procedure');
    {
        no warnings 'redefine';
        local *Convert::Pheno::OMOP::Vocabulary::_lookup_mapped_targets = sub {
            my ($self, $source) = @_;
            return $source == 3532277
              ? [{concept_id => 101, label => 'First target'}]
              : [{concept_id => 102, label => 'Second target'}];
        };
        $lookup->('Ligation of visceral branch of abdominal aorta NEC', 'Procedure');
    }
    $instance->finalize_term_audit;
    my $audit = $instance->term_audit_review;
    my @units = grep { $_->{lookup_query} eq 'kg' && $_->{review_action} eq 'review_mapping' } @{ $audit->{rows} };
    is( scalar @units, 2, 'both occurrences of a non-standard Unit are reviewable' );
    is( $units[0]{best_candidate_id}, 'OHDSI:9529', 'suggests the standard unit' );
    is( $units[1]{match_source}, 'cache', 'reuses cached mapping evidence' );
    is( $units[1]{mapping_path}, $units[0]{mapping_path}, 'cache retains the path' );
    my %rows = map { $_->{lookup_query} => $_ } @{ $audit->{rows} };
    is( $audit->{counts}{resolve_or_accept_fallback}, 1, 'a Unit is not a Procedure candidate' );
    is( $rows{Hemoglobin}{review_action}, 'review_mapping', 'even an unmapped non-standard label is visible' );
    ok( !defined $rows{Hemoglobin}{best_candidate_id}, 'no invented replacement' );
    is( $rows{'Suture open wound'}{review_action}, 'keep', 'a standard label takes precedence over an inactive one' );
    my $conflict = $rows{'Ligation of visceral branch of abdominal aorta NEC'};
    ok( !defined $conflict->{best_candidate_id}, 'conflicting mappings produce no preferred suggestion' );
    like( $conflict->{mapping_path}, qr/First target .*Second target/, 'lists both alternatives for review' );
    close_connections_SQLite($instance);
};

done_testing;
