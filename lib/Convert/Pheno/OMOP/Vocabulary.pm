package Convert::Pheno::OMOP::Vocabulary;

use strict;
use warnings;

use Exporter 'import';
use Convert::Pheno::DB::SQLite ();
use Convert::Pheno::Mapping::Shared qw(record_term_audit);
use Convert::Pheno::Audit::OMOP qw(check_term check_source_value);

our @EXPORT_OK = qw(resolve_standard_concept fit_source_value);

sub prepare_terminology_mapping {
    my ($self) = @_;
    delete $self->{_omop_terminology};
    delete $self->{_ohdsi_standard_concept_cache};
    return unless defined $self->{mapping_file} && length $self->{mapping_file};

    require Convert::Pheno::IO::CSVHandler;
    require Convert::Pheno::Mapping::Compiler;
    require File::ShareDir::ProjectDistDir;
    require File::Spec;
    my $mapping = Convert::Pheno::IO::CSVHandler::read_mapping_file({
        mapping_file => $self->{mapping_file},
        schema_file => $self->{schema_file} // File::Spec->catfile(
            File::ShareDir::ProjectDistDir::dist_dir('Convert-Pheno'),
            'schema', 'mapping-v2.json'),
        self_validate_schema => $self->{self_validate_schema} || 0,
    });
    my $compiled = Convert::Pheno::Mapping::Compiler::compile_mapping(
        $mapping, source_profile => 'bff');
    $self->{_omop_terminology} = $compiled->{terminology};
    return $mapping->{target}{schemaVersion};
}

my %VOCABULARY_ALIAS = (
    SNOMEDCT       => 'SNOMED',
    RXNORM         => 'RxNorm',
    RXNORMEXTENSION => 'RxNorm Extension',
    ICD10CM        => 'ICD10CM',
    ICD9CM         => 'ICD9CM',
    OMOPEXTENSION  => 'OMOP Extension',
);

sub resolve_standard_concept {
    my ($arg) = @_;
    my $self = $arg->{self}
      or die "OHDSI concept resolution requires a converter instance\n";
    my $term = ref( $arg->{term} ) eq 'HASH'
      ? $arg->{term}
      : { label => $arg->{term} };
    my @domains = ref( $arg->{domains} ) eq 'ARRAY'
      ? @{ $arg->{domains} }
      : ( $arg->{domain} );
    @domains = grep { defined && length } @domains;
    die "OHDSI concept resolution requires an expected OMOP domain\n"
      unless @domains;

    my @relationships = ref( $arg->{relationships} ) eq 'ARRAY'
      ? @{ $arg->{relationships} }
      : ( $arg->{relationship} // 'Maps to' );
    my $source_id    = _trim( $term->{id} );
    my $source_label = _trim( $term->{label} );
    my $source_value = length($source_label) ? $source_label : $source_id;

    unless ( length($source_id) || length($source_label) ) {
        my $empty = _empty_result($source_value);
        check_term( $self->{_report}, $arg->{source_field}, $empty ) if $self->{_report};
        return $empty;
    }

    my ($original_id, $original_label) = ($source_id, $source_label);
    my $rule = $self->{_omop_terminology}{ $arg->{source_field} // q{} };
    my $mapped = 0;
    if ($rule) {
        my $query = $rule->{query};
        my $key = $query->{from} eq 'id' ? $source_id : $source_label;
        if (exists $query->{aliases}{$key}) {
            my $alias = _trim($query->{aliases}{$key});
            die "Empty OMOP query alias for <$arg->{source_field}>\n" unless length $alias;
            # A reviewed identifier must resolve as an identifier. Do not rescue
            # a wrong-domain or missing ID using the source label instead.
            ($source_id, $source_label) = ($query->{column} // 'label') eq 'id'
              ? ($alias, q{}) : (q{}, $alias);
            $mapped = 1;
        }
    }

    my $search = _setting( $self, 'search', 'exact' );
    my $cache_key = join "\x1e",
      $arg->{mapping_type} // q{}, join( q{|}, @domains ),
      join( q{|}, @relationships ), $source_id, $source_label, $search,
      $original_id, $original_label, $mapped, $arg->{source_field} // q{};
    my $cache = $self->{_ohdsi_standard_concept_cache} ||= {};
    if ( exists $cache->{$cache_key} ) {
        my $cached = { %{ $cache->{$cache_key} }, match_source => 'cache' };
        return _public_result( $self, $arg, $cached );
    }

    my $result;
    my $source_concept;
    if ( length $source_id ) {
        my $source_candidates = _lookup_identifier( $self, $source_id );
        if ( @{$source_candidates} > 1 ) {
            $result = _failure_result(
                source_value    => $source_value,
                source_id       => $source_id,
                source_label    => $source_label,
                decision_reason => 'identifier_ambiguous',
                lookup_query    => $source_id,
                lookup_column   => 'id',
            );
        }
        elsif ( @{$source_candidates} == 1 ) {
            $source_concept = $source_candidates->[0];
            if ( _is_eligible_standard( $source_concept, \@domains ) ) {
                $result = _success_result(
                    target            => $source_concept,
                    source_concept_id => $source_concept->{concept_id},
                    source_value      => $source_value,
                    source_id         => $source_id,
                    source_label      => $source_label,
                    resolution        => 'identifier_standard',
                    decision_reason   => 'identifier_standard',
                    lookup_query      => $source_id,
                    lookup_column     => 'id',
                );
            }
            else {
                my $targets = _lookup_mapped_targets(
                    $self, $source_concept->{concept_id},
                    \@relationships, \@domains
                );
                if ( @{$targets} == 1 ) {
                    $result = _success_result(
                        target            => $targets->[0],
                        source_concept_id => $source_concept->{concept_id},
                        source_value      => $source_value,
                        source_id         => $source_id,
                        source_label      => $source_label,
                        resolution        => 'maps_to_standard',
                        decision_reason   => 'identifier_maps_to_standard',
                        lookup_query      => $source_id,
                        lookup_column     => 'id',
                    );
                }
                elsif ( @{$targets} > 1 ) {
                    $result = _failure_result(
                        source_value      => $source_value,
                        source_id         => $source_id,
                        source_label      => $source_label,
                        source_concept_id => $source_concept->{concept_id},
                        decision_reason   => 'mapping_ambiguous',
                        lookup_query      => $source_id,
                        lookup_column     => 'id',
                    );
                }
            }
        }
    }

    my $label_query = $source_label;
    unless ($result) {
        my $source_concept_id = $source_concept
          ? $source_concept->{concept_id}
          : 0;
        if ( length $label_query ) {
            my $label_candidates =
              _lookup_standard_label( $self, $label_query, \@domains );
            # Never reinterpret a reviewed alias or bypass an ambiguous literal match.
            if ( !@{$label_candidates} && !$mapped ) {
                $label_query = _normalize_label($source_label);
                $label_candidates = _lookup_standard_label( $self, $label_query, \@domains )
                  if $label_query ne $source_label;
            }
            if ( @{$label_candidates} == 1 ) {
                $result = _success_result(
                    target            => $label_candidates->[0],
                    source_concept_id => $source_concept_id,
                    source_value      => $source_value,
                    source_id         => $source_id,
                    source_label      => $source_label,
                    resolution        => 'domain_label_exact',
                    decision_reason   => 'domain_label_exact',
                    lookup_query      => $label_query,
                    lookup_column     => 'label',
                );
            }
            elsif ( @{$label_candidates} > 1 ) {
                $result = _failure_result(
                    source_value      => $source_value,
                    source_id         => $source_id,
                    source_label      => $source_label,
                    source_concept_id => $source_concept_id,
                    decision_reason   => 'label_ambiguous',
                    lookup_query      => $label_query,
                    lookup_column     => 'label',
                );
            }
            elsif ( $search eq 'mixed' || $search eq 'fuzzy' ) {
                my $similar = _lookup_similar_standard_label(
                    $self, $label_query, \@domains, $search
                );
                if ( $similar->{target} ) {
                    $result = _success_result(
                        target            => $similar->{target},
                        source_concept_id => $source_concept_id,
                        source_value      => $source_value,
                        source_id         => $source_id,
                        source_label      => $source_label,
                        resolution        => 'domain_label_similarity',
                        decision_reason   => 'domain_label_similarity',
                        lookup_query      => $label_query,
                        lookup_column     => 'label',
                        search_evidence   => $similar->{search_evidence},
                    );
                }
                elsif ( $similar->{ambiguous} ) {
                    $result = _failure_result(
                        source_value      => $source_value,
                        source_id         => $source_id,
                        source_label      => $source_label,
                        source_concept_id => $source_concept_id,
                        decision_reason   => 'similarity_ambiguous',
                        lookup_query      => $label_query,
                        lookup_column     => 'label',
                        search_evidence   => $similar->{search_evidence},
                    );
                }
            }
        }
    }

    # Look for evidence only after normal resolution has failed. Keep it in
    # the cache, but never turn a label-only suggestion into a source or target.
    my $review;
    if ( !$result && length $label_query && ( $self->{term_audit_file} || $self->{_report} ) ) {
        $review = _review_ineligible_label( $self, $label_query, \@relationships, \@domains );
    }
    $result ||= _failure_result(
        source_value      => $source_value,
        source_id         => $source_id,
        source_label      => $source_label,
        source_concept_id => $source_concept ? $source_concept->{concept_id} : 0,
        decision_reason   => 'no_standard_concept',
        lookup_query      => length($label_query) ? $label_query : $source_id,
        lookup_column     => length($label_query) ? 'label' : 'id',
        search_evidence   => $review,
    );

    $result->{match_source} = ( $result->{matched} || $review ) ? 'db' : 'fallback_na';
    if ($mapped) {
        # The query belongs to the mapping, not to the source record. Preserve
        # the actual BFF provenance in OMOP *_source_* columns and in the audit.
        my $original = length($original_id) ? _lookup_identifier($self, $original_id) : [];
        $result->{source_concept_id} = @{$original} == 1 ? 0 + $original->[0]{concept_id} : 0;
        $result->{source_id} = $original_id;
        $result->{source_label} = $original_label;
        $result->{source_value} = $source_value;
        $result->{decision_reason} = 'mapped_' . $result->{decision_reason};
        $result->{mapping_applied} = 1;
    }
    $cache->{$cache_key} = { %{$result} };
    return _public_result( $self, $arg, $result );
}

sub _lookup_identifier {
    my ( $self, $curie ) = @_;
    return [] if $curie =~ /:NA0000\z/i;

    my ( $prefix, $code ) = split /:/, $curie, 2;
    return [] unless defined $code && length $prefix && length $code;

    if ( uc($prefix) eq 'OHDSI' && $code =~ /\A\d+\z/ ) {
        my $rows = _select_rows(
            _statement(
                $self,
                concept_id => 'SELECT * FROM OHDSI_table WHERE concept_id = ?'
            ),
            0 + $code
        );
        return _deduplicate_concepts($rows);
    }

    my @vocabularies = _vocabulary_candidates($prefix);
    my @rows;
    my $sth = _statement(
        $self,
        vocabulary_code =>
          'SELECT * FROM OHDSI_table '
          . 'WHERE vocabulary_id = ? COLLATE NOCASE AND id = ? COLLATE NOCASE'
    );
    for my $vocabulary (@vocabularies) {
        push @rows, @{ _select_rows( $sth, $vocabulary, $code ) };
    }
    return _deduplicate_concepts(\@rows);
}

sub _lookup_mapped_targets {
    my ( $self, $source_concept_id, $relationships, $domains ) = @_;
    my $sth = _statement(
        $self,
        maps_to =>
          'SELECT t.* FROM OHDSI_maps_to AS m '
          . 'JOIN OHDSI_table AS t ON t.concept_id = m.target_concept_id '
          . 'WHERE m.source_concept_id = ? AND m.relationship_id = ? '
          . q{AND m.invalid_reason = '' AND t.standard_concept = 'S' }
          . q{AND t.invalid_reason = ''}
    );

    my @rows;
    for my $relationship ( @{$relationships} ) {
        push @rows,
          grep { _domain_matches( $_->{domain_id}, $domains ) }
          @{ _select_rows( $sth, $source_concept_id, $relationship ) };
    }
    return _deduplicate_concepts(\@rows);
}

sub _normalize_label {
    my ($label) = @_;
    # Strip versioned vocabulary tags such as OPCS(v4-0.0):, not clinical
    # qualifiers like "Family history:" or punctuation within a concept name.
    $label =~ s/\A[A-Za-z][A-Za-z0-9._-]*\(v\d+(?:[.-]\d+)*\):\s*(?=\S)//i;
    $label =~ s/\A\d+\s+-\s+(?=\p{L})//;       # 2 - mild
    $label =~ s/\A\d+\s+\((\p{L}.*)\)\z/$1/;  # 0 (none)
    $label =~ s/\s+/ /g;
    return $label;
}

sub _lookup_standard_label {
    my ( $self, $label, $domains ) = @_;
    my $sth = _statement(
        $self,
        standard_label =>
          'SELECT * FROM OHDSI_table '
          . q{WHERE domain_id = ? COLLATE NOCASE AND standard_concept = 'S' }
          . q{AND label = ? COLLATE NOCASE AND invalid_reason = ''}
    );

    my @rows;
    for my $domain ( @{$domains} ) {
        push @rows, @{ _select_rows( $sth, $domain, $label ) };
    }
    return _deduplicate_concepts(\@rows);
}

sub _review_ineligible_label {
    my ( $self, $label, $relationships, $domains ) = @_;
    my $placeholders = join ', ', ('?') x @$domains;
    my $sth = _statement(
        $self,
        'review_label_' . @$domains =>
          'SELECT concept_id, vocabulary_id, id, invalid_reason FROM OHDSI_table '
          . 'WHERE label = ? COLLATE NOCASE '
          . "AND domain_id COLLATE NOCASE IN ($placeholders) "
          . q{AND (invalid_reason <> '' OR standard_concept <> 'S') }
          . 'ORDER BY concept_id LIMIT 26'
    );
    my $matches = _select_rows( $sth, $label, @$domains );
    return unless @$matches;

    # A common label can have many codes. Never infer consensus from a subset.
    my $truncated = @$matches > 25;
    pop @$matches if $truncated;
    my ( @path, %status, %options );
    my $all_mapped = !$truncated;
    for my $match (@$matches) {
        my $status = length $match->{invalid_reason} ? 'inactive' : 'non-standard';
        $status{$status} = 1;
        push @path, _concept_curie($match) . " (OHDSI:$match->{concept_id}, $status)";
        next if $truncated;
        my $targets = _lookup_mapped_targets(
            $self, $match->{concept_id}, $relationships, $domains
        );
        $all_mapped = 0 unless @$targets;
        $options{ $_->{concept_id} } = $_ for @$targets;
    }
    my $evidence = {
        candidate_strategy => 'exact_index',
        review_reason      => keys(%status) > 1 ? 'inactive_and_non_standard_labels'
          : $status{inactive} ? 'inactive_exact_label' : 'non_standard_exact_label',
        mapping_path       => join( '; ', @path ),
    };
    if ( $all_mapped && keys(%options) == 1 ) {
        my ($target) = values %options;
        $evidence->{best_candidate_label} = $target->{label};
        $evidence->{best_candidate_id} = 'OHDSI:' . $target->{concept_id};
        $evidence->{mapping_path} .= ' -> ' . join( '/', @$relationships ) . ': ' . _concept_curie($target);
    }
    elsif (%options) {
        my @ids = sort { $a <=> $b } keys %options;
        my $more = @ids > 25;
        splice @ids, 25 if $more;
        $evidence->{mapping_path} .= '; Options (not assigned): '
          . join( '; ', map { "$options{$_}{label} (OHDSI:$_)" } @ids );
        $evidence->{mapping_path} .= '; more options omitted' if $more;
    }
    elsif ($truncated) {
        $evidence->{mapping_path} .= '; more matches omitted';
    }
    return $evidence;
}

sub _lookup_similar_standard_label {
    my ( $self, $label, $domains, $search ) = @_;
    my $domain_placeholders = join q{,}, ('?') x @{$domains};
    my $base_sql =
        'SELECT t.label, t.id, t.concept_id, t.vocabulary_id '
      . 'FROM OHDSI_fts JOIN OHDSI_table AS t '
      . 'ON t.concept_id = CAST(OHDSI_fts.concept_id AS INTEGER) '
      . 'WHERE OHDSI_fts.label MATCH ? '
      . q{AND t.standard_concept = 'S' AND t.invalid_reason = '' }
      . "AND t.domain_id COLLATE NOCASE IN ($domain_placeholders)";
    my $normalized = Convert::Pheno::DB::SQLite::prune_problematic_chars(
        $label, 'full_text_search'
    );
    my $strict_query =
      Convert::Pheno::DB::SQLite::build_strict_fts_query($label);
    return { search_evidence => _search_evidence( undef, 'strict_fts' ) }
      unless defined $strict_query;

    my $strict = _score_similarity_candidates(
        $self,
        statement_name => 'standard_fts_' . @{$domains},
        sql            => $base_sql,
        query          => $strict_query,
        scoring_query  => $normalized,
        domains        => $domains,
        search         => $search,
        strategy       => 'strict_fts',
    );
    return $strict if $strict->{target} || $strict->{ambiguous};
    return $strict unless $search eq 'fuzzy';
    return $strict if ( $strict->{search_evidence}{candidates_evaluated} // 0 ) > 0;

    my $relaxed_query =
      Convert::Pheno::DB::SQLite::build_relaxed_fts_query($label);
    return $strict unless defined $relaxed_query;

    return _score_similarity_candidates(
        $self,
        statement_name => 'standard_relaxed_fts_' . @{$domains},
        sql            => $base_sql . ' ORDER BY bm25(OHDSI_fts) LIMIT 200',
        query          => $relaxed_query,
        scoring_query  => $normalized,
        domains        => $domains,
        search         => $search,
        strategy       => 'relaxed_fts',
        allow_spelling_variant => 1,
    );
}

sub _score_similarity_candidates {
    my ( $self, %arg ) = @_;
    my $sth = _statement( $self, $arg{statement_name}, $arg{sql} );
    $sth->execute( $arg{query}, @{ $arg{domains} } );

    my %score_arg = (
        sth                       => $sth,
        query                     => $arg{scoring_query},
        ontology                  => 'ohdsi',
        id_column                 => 1,
        label_column              => 0,
        concept_id_column         => 2,
        text_similarity_method    => _setting( $self, 'text_similarity_method', 'cosine' ),
        min_text_similarity_score => _setting( $self, 'min_text_similarity_score', 0.8 ),
        levenshtein_weight        => _setting( $self, 'levenshtein_weight', 0.1 ),
        self                      => $self,
    );
    my ( $id, undef, $concept_id, $stats ) =
      $arg{search} eq 'mixed'
      ? Convert::Pheno::DB::SQLite::similarity_match(\%score_arg)
      : Convert::Pheno::DB::SQLite::composite_similarity_match(
        { %score_arg, allow_spelling_variant => $arg{allow_spelling_variant} }
      );
    $sth->finish;

    my $evidence = _search_evidence( $stats, $arg{strategy} );
    my $min_score = $score_arg{min_text_similarity_score};
    my $ambiguous = defined $id
      && defined $stats->{runner_up_score}
      && $stats->{runner_up_score} >= $min_score
      && ( $stats->{score_margin} // 0 ) <= 0;
    return { ambiguous => 1, search_evidence => $evidence } if $ambiguous;
    return { search_evidence => $evidence } unless defined $concept_id;

    my $target = _lookup_concept_id( $self, $concept_id );
    return {
        target          => $target,
        search_evidence => $evidence,
    };
}

sub _lookup_concept_id {
    my ( $self, $concept_id ) = @_;
    my $rows = _select_rows(
        _statement(
            $self,
            concept_id => 'SELECT * FROM OHDSI_table WHERE concept_id = ?'
        ),
        $concept_id
    );
    return $rows->[0];
}

sub _statement {
    my ( $self, $name, $sql ) = @_;
    my $dbh = $self->{dbh}{ohdsi}
      or die "Athena-OHDSI lookup requires an open ohdsi.db connection\n";
    return $self->{sth}{ohdsi}{standard_concept}{$name} ||=
      $dbh->prepare($sql);
}

sub _select_rows {
    my ( $sth, @bind ) = @_;
    $sth->execute(@bind);
    my $rows = $sth->fetchall_arrayref( {} );
    $sth->finish;
    return $rows;
}

sub _vocabulary_candidates {
    my ($prefix) = @_;
    my $normalized = uc($prefix);
    $normalized =~ s/[^A-Z0-9]+//g;

    my @candidates;
    push @candidates, $VOCABULARY_ALIAS{$normalized}
      if exists $VOCABULARY_ALIAS{$normalized};
    push @candidates, $prefix;
    if ( $prefix =~ /_/ ) {
        ( my $with_spaces = $prefix ) =~ tr/_/ /;
        push @candidates, $with_spaces;
    }

    my %seen;
    return grep { defined && length && !$seen{lc $_}++ } @candidates;
}

sub _is_eligible_standard {
    my ( $concept, $domains ) = @_;
    return 0 unless ( $concept->{standard_concept} // q{} ) eq 'S';
    return 0 if length( $concept->{invalid_reason} // q{} );
    return _domain_matches( $concept->{domain_id}, $domains );
}

sub _domain_matches {
    my ( $domain, $domains ) = @_;
    return 0 unless defined $domain;
    return scalar grep { lc($domain) eq lc($_) } @{$domains};
}

sub _deduplicate_concepts {
    my ($rows) = @_;
    my %seen;
    return [ grep { !$seen{ $_->{concept_id} }++ } @{$rows} ];
}

sub _success_result {
    my (%arg) = @_;
    return {
        matched           => 1,
        concept_id        => 0 + $arg{target}{concept_id},
        source_concept_id => 0 + ( $arg{source_concept_id} // 0 ),
        source_value      => $arg{source_value},
        source_id         => $arg{source_id},
        source_label      => $arg{source_label},
        target_id         => _concept_curie( $arg{target} ),
        target_label      => $arg{target}{label},
        target_domain     => $arg{target}{domain_id},
        resolution        => $arg{resolution},
        decision_reason   => $arg{decision_reason},
        lookup_query      => $arg{lookup_query},
        lookup_column     => $arg{lookup_column},
        search_evidence   => $arg{search_evidence},
    };
}

sub _failure_result {
    my (%arg) = @_;
    return {
        matched           => 0,
        concept_id        => 0,
        source_concept_id => 0 + ( $arg{source_concept_id} // 0 ),
        source_value      => $arg{source_value},
        source_id         => $arg{source_id},
        source_label      => $arg{source_label},
        target_id         => 'OHDSI:NA0000',
        target_label      => 'No matching standard concept',
        resolution        => 'fallback_concept_0',
        decision_reason   => $arg{decision_reason},
        lookup_query      => $arg{lookup_query},
        lookup_column     => $arg{lookup_column},
        search_evidence   => $arg{search_evidence},
    };
}

sub _empty_result {
    my ($source_value) = @_;
    return {
        concept_id        => 0,
        source_concept_id => 0,
        source_value      => $source_value,
        matched           => 0,
        resolution        => 'not_searched',
    };
}

# OMOP 5.4 terminology *_source_value columns allow 50 characters. Do not
# truncate a clinical term or substitute a mapping alias for the original ID.
sub fit_source_value {
    my ( $self, $field, $value, $id, $domain ) = @_;
    return ( $value, undef ) unless defined $value && length($value) > 50;

    $id = _trim($id);
    my $fits = length($id) && length($id) <= 50
      && $id !~ /\A(?:\\N|N\/A|(?:[^:]+:)?NA0000)\z/i;
    my $output = $fits ? $id : q{};
    my $note = $fits ? 'Label over 50 characters: used source ID'
                     : 'Over 50 characters: no usable source ID, left blank';
    ++$self->{_omop_source_blanks} unless $fits;
    check_source_value( $self->{_report}, $field, $domain, $value, $output, $note )
      if $self->{_report} && defined $field;
    return ( $output, $note );
}

sub _public_result {
    my ( $self, $arg, $result ) = @_;
    # Keep the cache and audit at full length, including on repeated hits.
    my %public = %{$result};
    delete @public{qw(lookup_query lookup_column search_evidence match_source)};
    my $note;
    ( $public{source_value}, $note ) = fit_source_value( $self, $arg->{source_field},
        $result->{source_value}, $result->{source_id}, $result->{target_domain} );
    _record_audit( $self, $arg, $result, $note );
    return \%public;
}

sub _record_audit {
    my ( $self, $arg, $result, $note ) = @_;
    my $evidence = $result->{search_evidence} || {};
    my $reason = $evidence->{review_reason};
    my $check = $self->{_report} && check_term( $self->{_report}, $arg->{source_field}, $result, $reason );
    $reason = "mapped_$reason" if $reason && $result->{mapping_applied};
    record_term_audit(
        {
            self                  => $self,
            report_check          => $check,
            report_concept_id     => $result->{concept_id},
            source_field          => $result->{mapping_applied}
              ? $arg->{source_field} : $arg->{mapping_type},
            source_value          => $result->{source_id} || $result->{source_value},
            source_label          => $result->{source_label},
            source_value_note     => $note,
            lookup_query          => $result->{lookup_query},
            lookup_column         => $result->{lookup_column},
            ontology              => 'ohdsi',
            term                  => {
                id                => $result->{target_id},
                label             => $result->{target_label},
                search_resolution => $result->{resolution},
                search_evidence   => $result->{search_evidence},
            },
            effective_search_mode => $result->{lookup_column} eq 'label'
            ? _setting( $self, 'search', 'exact' )
            : 'exact',
            match_status      => $result->{matched} ? 'matched' : $reason ? 'ineligible' : 'not_found',
            decision_reason   => $reason // $result->{decision_reason},
            match_source      => $result->{match_source},
            lookup_resolution => $result->{resolution},
            fallback_action   => $result->{matched} ? 'none' : 'concept_0',
        }
    );
}

sub _search_evidence {
    my ( $stats, $strategy ) = @_;
    $stats ||= {};
    return {
        candidate_strategy  => $strategy,
        candidates_evaluated => $stats->{candidate_rows} // 0,
        eligible_candidates  => $stats->{shortlisted_candidates} // 0,
        map { $_ => $stats->{$_} }
          grep { exists $stats->{$_} }
          qw(best_candidate_label best_candidate_id best_candidate_score token_similarity base_token_similarity normalized_levenshtein spelling_variant spelling_query_token spelling_candidate_token spelling_token_similarity runner_up_label runner_up_id runner_up_score score_margin),
    };
}

sub _concept_curie {
    my ($concept) = @_;
    my $prefix = $concept->{vocabulary_id};
    $prefix =~ s/\s+/_/g;
    return $prefix . ':' . $concept->{id};
}

sub _setting {
    my ( $self, $name, $default ) = @_;
    my $value = $self->can($name) ? $self->$name : $self->{$name};
    return defined $value ? $value : $default;
}

sub _trim {
    my ($value) = @_;
    return q{} unless defined $value && !ref $value;
    $value =~ s/\A\s+//;
    $value =~ s/\s+\z//;
    return $value;
}

1;
