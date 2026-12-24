#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Temp qw(tempdir);
use DBI;
use Test::Exception;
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
    my $extension = resolve(
        term   => { id => 'OMOP_Extension:OMOP5165859' },
        domain => 'Observation',
    );
    is( $extension->{concept_id}, 1340204, 'resolves a vocabulary with an escaped space' );
};

subtest 'missing or malformed identifiers cannot supply a source concept' => sub {
    for my $id ( 'OHDSI:NA0000', '195967001', 'SNOMED:' ) {
        my $result = resolve( term => { id => $id, label => 'Asthma' }, domain => 'Condition' );
        is( $result->{source_concept_id}, 0, "does not infer an ID from $id" );
        is( $result->{concept_id}, 317009, 'an eligible label can still supply the target' );
    }
    my $empty = resolve( term => { label => '  ' }, domain => 'Condition' );
    is( $empty->{resolution}, 'not_searched', 'whitespace is not a terminology query' );
};

subtest 'the relationship distinguishes an observation from its value' => sub {
    my $term = { id => 'SNOMED:428251008', label => 'History of appendectomy' };
    my $value = resolve( term => $term, domain => 'Procedure', relationships => ['Maps to value'] );
    is( $value->{concept_id}, 4198190, 'Maps to value selects appendectomy' );
    my $both = resolve_standard_concept({
        self          => $convert,
        term          => $term,
        domains       => [qw(Observation Procedure)],
        relationships => ['Maps to', 'Maps to value'],
    });
    is( $both->{concept_id}, 0, 'does not choose between two eligible targets' );
    is( $both->{decision_reason}, 'mapping_ambiguous', 'reports a relationship conflict' );
    is( $both->{source_concept_id}, 4323208, 'keeps the original source concept' );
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

subtest 'mixed search rejects ties and does not relax a misspelt token' => sub {
    my $mixed = build_convert(
        method => 'bff2omop', ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
        search => 'mixed',
    );
    open_connections_SQLite($mixed);
    for my $case (
        ['pharyngitis viral acute',    'Condition',   4112343, 'domain_label_similarity'],
        ['Streptococal sore throat',   'Condition',   0,       'no_standard_concept'],
        ['Oral!',                      'Observation', 0,       'similarity_ambiguous'],
        ['---',                        'Condition',   0,       'no_standard_concept'],
    ) {
        my ($label, $domain, $id, $reason) = @$case;
        my $result = resolve_standard_concept({ self => $mixed, term => $label, domain => $domain });
        is( $result->{concept_id}, $id, "mixed result for $label" );
        is( $result->{decision_reason}, $reason, "mixed reason for $label" );
    }
    close_connections_SQLite($mixed);
};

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

subtest 'identity conflicts and large sets of review suggestions never decide a mapping' => sub {
    my $tmp = tempdir(CLEANUP => 1);
    my $instance = build_convert(method => 'bff2omop', term_audit_file => "$tmp/audit.tsv");
    my $lookup = sub {
        my ($term) = @_;
        return resolve_standard_concept({self => $instance, term => $term, mapping_type => 'test',
            domains => [undef, '', 'Procedure'], relationship => 'Maps to'});
    };
    throws_ok { resolve_standard_concept({}) } qr/requires a converter/, 'needs a converter';
    throws_ok { resolve_standard_concept({self => $instance}) } qr/expected OMOP domain/, 'no unrestricted lookup';
    throws_ok { $lookup->('Test') } qr/open ohdsi.db/, 'needs an open database';

    my $dbh = DBI->connect('dbi:SQLite:dbname=:memory:', '', '', {RaiseError => 1});
    $instance->{dbh}{ohdsi} = $dbh;
    $dbh->do('CREATE TABLE OHDSI_table (concept_id INTEGER, vocabulary_id, id, label, domain_id, standard_concept, invalid_reason)');
    $dbh->do('CREATE TABLE OHDSI_maps_to (source_concept_id INTEGER, target_concept_id INTEGER, relationship_id, invalid_reason)');
    my $add = $dbh->prepare(q{INSERT INTO OHDSI_table VALUES (?, 'Example Vocabulary', ?, ?, 'Procedure', ?, ?)});
    $add->execute(1, 'P', 'Same', 'S', '');
    $add->execute(2, 'P', 'Same', 'S', '');
    $add->execute(3, 'X', 'Obsolete', 'S', 'D');
    $add->execute(4, 'Y', 'Ambiguous map', '', '');
    for my $n (1..26) {
        $add->execute(100 + $n, "A$n", 'Common', '', 'D');
        $add->execute(200 + $n, "T$n", "Target $n", 'S', '');
        $dbh->do(q{INSERT INTO OHDSI_maps_to VALUES (4, ?, 'Maps to', '')}, undef, 200 + $n);
    }
    my $duplicate = $lookup->({id => 'Example_Vocabulary:P', label => 'Target 1'});
    is($duplicate->{decision_reason}, 'identifier_ambiguous', 'no label rescue when the code is ambiguous');
    is($duplicate->{concept_id}, 0, 'does not select the first standard concept');
    is($lookup->({id => 'OHDSI:3'})->{source_concept_id}, 3, 'inactive standard retained only as a source');
    is($lookup->({id => 'OHDSI:not-a-number'})->{concept_id}, 0, 'invalid numeric reference');
    is($lookup->({id => ':X'})->{concept_id}, 0, 'an empty prefix is not a vocabulary');
    is($lookup->('Common')->{concept_id}, 0, 'no inference from the first 25 labels');
    is($lookup->('Ambiguous map')->{concept_id}, 0, 'no automatic selection between many mapped targets');
    $instance->finalize_term_audit;
    my %rows = map { $_->{lookup_query} => $_ } @{$instance->term_audit_review->{rows}};
    like($rows{Common}{mapping_path}, qr/more matches omitted/, 'truncated search is marked');
    like($rows{'Ambiguous map'}{mapping_path}, qr/Target 25 .*more options omitted/, 'displayed options have a limit');
    unlike($rows{'Ambiguous map'}{mapping_path}, qr/Target 26 /, 'only 25 shown');
    $dbh->disconnect;
};

done_testing;
