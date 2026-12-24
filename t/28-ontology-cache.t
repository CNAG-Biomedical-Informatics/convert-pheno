use strict;
use warnings;

use lib qw(./lib ../lib);

use Test::More;
use File::Temp qw(tempdir);

use Convert::Pheno::Audit::Conversion;
use Convert::Pheno::Mapping::Shared qw(map_ontology_term record_term_audit finalize_term_audit term_audit_review);

sub cache_self {
    my ($source) = @_;
    return bless(
        {
            source                    => $source,
            debug                     => 0,
            search                    => 'exact',
            text_similarity_method    => 'cosine',
            min_text_similarity_score => 0.8,
            levenshtein_weight        => 0.1,
            databases                 => ['ncit'],
            sth                       => {
                ncit => {
                    label      => {},
                    concept_id => {},
                },
            },
        },
        'OntologyCacheProbe'
    );
}

{
    no warnings 'redefine';

    my $calls = 0;
    local *Convert::Pheno::Mapping::Shared::get_ontology_terms = sub {
        my ($arg) = @_;
        $calls++;
        return (
            'NCIT:' . $arg->{self}{source},
            $arg->{self}{source},
            100 + $calls,
            'exact',
        );
    };

    my $first  = cache_self('first');
    my $second = cache_self('second');

    my $first_result = map_ontology_term(
        {
            self     => $first,
            ontology => 'ncit',
            column   => 'label',
            query    => 'shared query',
        }
    );
    my $first_cached = map_ontology_term(
        {
            self     => $first,
            ontology => 'ncit',
            column   => 'label',
            query    => 'shared query',
        }
    );
    my $second_result = map_ontology_term(
        {
            self     => $second,
            ontology => 'ncit',
            column   => 'label',
            query    => 'shared query',
        }
    );

    is( $first_result->{label}, 'first', 'first converter receives its lookup result' );
    is_deeply( $first_cached, $first_result, 'identical lookup reuses the object-local cache' );
    is_deeply( [sort keys %$first_cached], [qw(id label)], 'ordinary terms omit lookup metadata' );
    $first_cached->{label} = 'changed by caller';
    my $metadata = map_ontology_term( {
        self => $first, ontology => 'ncit', query => 'shared query', return_metadata => 1,
    } );
    is( $metadata->{label}, 'first', 'editing an emitted term does not alter the cache' );
    is( $metadata->{match_source}, 'cache', 'a metadata request still identifies a cache hit' );
    is( $second_result->{label}, 'second', 'second converter does not reuse another converter cache' );
    is( $calls, 2, 'only identical lookups on the same converter are cached' );
}

{
    no warnings 'redefine';

    my $calls = 0;
    local *Convert::Pheno::Mapping::Shared::get_ontology_terms = sub {
        my ($arg) = @_;
        $calls++;
        return (
            'NCIT:' . $arg->{column},
            $arg->{column},
            4000 + $calls,
            'exact',
        );
    };

    my $self = cache_self('semantic');
    my $label_result = map_ontology_term(
        {
            self     => $self,
            ontology => 'ncit',
            column   => 'label',
            query    => 'same value',
        }
    );
    my $concept_result = map_ontology_term(
        {
            self               => $self,
            ontology           => 'ncit',
            column             => 'concept_id',
            query              => 'same value',
            require_concept_id => 1,
        }
    );

    is( $label_result->{label}, 'label', 'label lookup keeps its result' );
    is( $concept_result->{label}, 'concept_id', 'concept-id lookup has a separate cache key' );
    ok( exists $concept_result->{concept_id}, 'concept-id requirement is preserved in the cache key' );
    is( $calls, 2, 'different lookup semantics perform separate database queries' );
}

subtest 'exact and approximate label results do not leak across search modes' => sub {
    no warnings 'redefine';
    my @searches;
    local *Convert::Pheno::Mapping::Shared::get_ontology_terms = sub {
        my ($arg) = @_;
        push @searches, $arg->{search};
        return $arg->{search} eq 'fuzzy'
            ? ('NCIT:C85173', 'Sudden Infant Death Syndrome', undef, 'similarity')
            : ('NCIT:NA0000', $arg->{query}, undef, 'fallback_na');
    };
    my $self = cache_self('review');
    $self->{debug} = 2;
    $self->{_report} = Convert::Pheno::Audit::Conversion->new('csv2bff');
    my %lookup = (
        self => $self, ontology => 'ncit', source_field => 'diagnosis',
        report_target => 'diseases.diseaseCode', query => 'Sudden Infant Deth Syndrome',
    );
    my @terms = map { map_ontology_term({ %lookup, search => $_ })->{id} } qw(exact fuzzy fuzzy exact);
    is_deeply( \@terms, [qw(NCIT:NA0000 NCIT:C85173 NCIT:C85173 NCIT:NA0000)], 'results follow the requested mode' );
    is_deeply( \@searches, [qw(exact fuzzy)], 'only the first lookup per mode hits the database' );
    is( $self->{db_profile}{mapping}{cache_hits}, 2, 'profile counts both cached lookups' );
    is_deeply( $self->{_report}->summary->{resolution}, { attempted => 4, resolved => 2 },
        'the conversion report counts occurrences, including cache hits' );
};

subtest 'review distinguishes skipped labels, explicit IDs and ambiguous IDs' => sub {
    my $self = cache_self('review');
    $self->{_report} = Convert::Pheno::Audit::Conversion->new('csv2bff');
    my %entry = ( self => $self, source_field => 'code', report_target => 'sex', ontology => 'ncit' );
    my $term = { id => 'NCIT:C16576', label => 'Female' };
    my $numeric = map_ontology_term({ %entry, query => 0 });
    is_deeply(map_ontology_term({ %entry, query => 0, report_target => undef }), $numeric,
        'skipping the report does not change numeric label handling');
    {
        local $self->{_report};
        is_deeply(map_ontology_term({ %entry, query => 0 }), $numeric, 'same without an active report');
    }
    is_deeply( map_ontology_term({ %entry, query => $term }), $term, 'a reviewed term needs no lookup' );
    record_term_audit({ %entry, term => $term, match_status => 'configured' });
    record_term_audit({ %entry, term => { search_evidence => { ambiguous_identifier => 1 } },
        lookup_column => 'id' });
    my $summary = $self->{_report}->summary;
    is_deeply( $summary->{counts}{terminology}, { assigned => 1, unassigned => 1, ambiguous => 1 },
        'numeric labels are not treated as either failed or successful ID searches' );
    is_deeply( $summary->{resolution}, { attempted => 1, resolved => 0 }, 'only the ambiguous ID was searched' );
};

subtest 'search defaults, reviewed values and audit opt-out' => sub {
    my $dir = tempdir(CLEANUP => 1);
    my $self = cache_self('defaults');
    $self->{term_audit_file} = "$dir/audit.tsv";
    $self->{search} = 'mixed';
    my %entry = (self => $self, ontology => 'ncit', lookup_column => 'label');
    record_term_audit({%entry, source_field => 'a', term => {id => 'NCIT:1'}});
    record_term_audit({%entry, source_field => 'b', lookup_column => 'id'});
    record_term_audit({%entry, source_field => 'c', term => {id => 'LOCAL:c', search_resolution => 'fallback_source'}});
    record_term_audit({%entry, source_field => 'd', term => {id => 'LOCAL:d', search_resolution => 'local'}});
    {
        no warnings 'redefine';
        local *Convert::Pheno::Mapping::Shared::get_ontology_terms = sub { return ('NCIT:1', 'A', undef, 'exact') };
        my %query = (self => $self, ontology => 'ncit', query => 'A', source_field => 'e');
        map_ontology_term({%query, audit => 0});
        my $repeat = map_ontology_term({%query, audit => 1, return_metadata => 1, source_label => 'source A'});
        is($repeat->{match_source}, 'cache', 'suppressing an audit row does not disable caching');
    }
    finalize_term_audit($self);
    my $review = term_audit_review($self);
    is($review->{total_decisions}, 5, 'no audit entry for the suppressed lookup');
    my %rows = map { $_->{source_field} => $_ } @{$review->{rows}};
    is_deeply([@{$rows{a}}{qw(lookup_resolution effective_search_mode)}], ['exact', 'mixed'],
        'resolution differs from the requested mode');
    is_deeply([@{$rows{b}}{qw(fallback_action effective_search_mode)}], ['na', 'exact'],
        'ID lookup does not use mixed search');
    is($rows{c}{review_action}, 'review_source_fallback', 'preserving an unverified source code needs review');
    is($rows{d}{decision_reason}, 'resolved', 'non-search resolution');
    is($rows{e}{source_label}, 'source A', 'cached result keeps the label from this record');
    $self->{method} = 'csv2bff';
    eval { map_ontology_term({self => $self, ontology => 'ohdsi', query => 'Example'}) };
    like($@, qr/use --ohdsi-db/, 'a missing optional database is not reported as a missing concept');
};

done_testing;
