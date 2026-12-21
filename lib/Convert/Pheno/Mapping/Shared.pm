package Convert::Pheno::Mapping::Shared;

use strict;
use warnings;
use autodie;
use feature qw(say);
use utf8;
use Data::Dumper;
use JSON::XS;
use Time::HiRes qw(gettimeofday);
use POSIX       qw(strftime);
use DateTime::Format::ISO8601;
use Scalar::Util qw(looks_like_number);
use List::Util   qw(first);
use Cwd          qw(cwd);
use Sys::Hostname;
use Convert::Pheno::Audit::Terminology;
use Convert::Pheno::DB::SQLite;
use Convert::Pheno::Utils::Default qw(get_defaults);
use Exporter 'import';
use open qw(:std :encoding(UTF-8));

our @EXPORT =
  qw(map_ontology_term dotify_and_coerce_number get_current_utc_iso8601_timestamp map_iso8601_date2timestamp map_iso8601_timestamp2date get_date_component map_reference_range map_reference_range_csv map_age_range map2redcap_dict map2ohdsi convert2boolean get_age_from_date_and_birthday get_date_at_age generate_random_alphanumeric_string allocate_surrogate_integer map_operator_concept_id map_info_field map_omop_visit_occurrence convert_date_to_iso8601 validate_format get_metaData get_info merge_omop_tables convert_label_to_days finalize_term_audit record_term_audit term_audit_review);

my $DEFAULT = get_defaults();
use constant DEVEL_MODE => 0;
use constant MAX_OMOP_INTEGER => 2_147_483_647;

sub _public_ontology_entry {
    my ($entry) = @_;
    my %public_entry = %{$entry};
    delete $public_entry{search_resolution};
    delete $public_entry{match_source};
    delete $public_entry{search_evidence};
    return \%public_entry;
}

sub _term_match_status {
    my ($entry) = @_;
    return 'not_found'
      if !defined $entry->{id} || $entry->{id} =~ /:NA0000\z/;
    return 'matched';
}

sub _term_decision_reason {
    my ( $status, $resolution, $evidence ) = @_;
    return 'direct_mapping'
      if $status eq 'configured' || $resolution eq 'direct_term';
    return 'not_searched' if $status eq 'not_searched';
    return 'invalid_identifier'   if $evidence->{invalid_identifier};
    return 'identifier_ambiguous' if $evidence->{ambiguous_identifier};
    return 'score_below_threshold'
      if $status eq 'not_found'
      && defined $evidence->{best_candidate_score};
    return 'no_candidate' if $status eq 'not_found';
    return 'spelling_variant_accepted'
      if $status eq 'matched' && $evidence->{spelling_variant};
    return 'similarity_accepted' if $resolution eq 'similarity';
    return 'exact_match'          if $resolution eq 'exact';
    return 'source_fallback'      if $resolution eq 'fallback_source';
    return 'resolved';
}

sub _term_audit_config {
    my ($self) = @_;
    my $search = $self->can('search')
      ? $self->search
      : $self->{search};
    my $text_similarity_method = $self->can('text_similarity_method')
      ? $self->text_similarity_method
      : $self->{text_similarity_method};
    my $min_text_similarity_score = $self->can('min_text_similarity_score')
      ? $self->min_text_similarity_score
      : $self->{min_text_similarity_score};
    my $levenshtein_weight = $self->can('levenshtein_weight')
      ? $self->levenshtein_weight
      : $self->{levenshtein_weight};

    return {
        search => defined $search ? $search : 'exact',
        text_similarity_method => defined $text_similarity_method
        ? $text_similarity_method
        : 'cosine',
        min_text_similarity_score =>
          defined $min_text_similarity_score
        ? $min_text_similarity_score
        : 0.8,
        levenshtein_weight => defined $levenshtein_weight
        ? $levenshtein_weight
        : 0.1,
    };
}

sub record_term_audit {
    my ($arg) = @_;
    my $self = $arg->{self};
    my $write = defined $self->{term_audit_file} && length $self->{term_audit_file};
    my $report = $arg->{report_target} && $self->{_report};
    return 1 unless $write || $report;

    my $entry = $arg->{term} || {};
    my $lookup_column = $arg->{lookup_column} // q{};
    my $status = $arg->{match_status} // _term_match_status($entry);
    my $resolution = $arg->{lookup_resolution}
      // $entry->{search_resolution}
      // ( $status eq 'matched' ? 'exact' : 'fallback_na' );
    my $fallback_action = $arg->{fallback_action}
      // ( $status eq 'not_found' ? 'na' : 'none' );
    my $evidence = $entry->{search_evidence} || {};
    my $decision_reason = $arg->{decision_reason}
      // _term_decision_reason( $status, $resolution, $evidence );
    my $check = $arg->{report_check};
    if ($report) {
        my $source = $arg->{source_field};
        my $ontology = $arg->{report_ontology} // $arg->{ontology};
        $source .= " ($ontology.$lookup_column)" if length $lookup_column;
        $check = $report->pair( 'terminology', $source, $arg->{report_target},
            $arg->{source_value}, $entry,
            $status eq 'configured' ? ('assigned', $decision_reason)
          : !length $lookup_column ? ('unassigned', 'No assignment or query for this value')
          : $status eq 'matched' ? ('resolved', $decision_reason)
          : $decision_reason eq 'identifier_ambiguous' ? ('ambiguous', $decision_reason)
          : ('unresolved', $decision_reason) );
    }
    return 1 unless $write;
    my $config = _term_audit_config($self);
    my $effective_search_mode = $arg->{effective_search_mode}
      // ( $lookup_column eq 'id' || $lookup_column eq 'concept_id'
        ? 'exact'
        : length($lookup_column) ? $config->{search} : 'not_used' );
    my %retrieval_path_name = (
        exact_index => 'exact_lookup',
        strict_fts  => 'all_tokens',
        relaxed_fts => 'one_token_relaxed',
        not_used    => 'not_used',
    );
    my $retrieval_path = exists $retrieval_path_name{ $evidence->{candidate_strategy} // q{} }
      ? $retrieval_path_name{ $evidence->{candidate_strategy} }
      : ( $effective_search_mode eq 'not_used' ? 'not_used' : q{} );

    my $writer = $self->{_term_audit_writer};
    unless ($writer) {
        $writer = Convert::Pheno::Audit::Terminology->new(
            path   => $self->{term_audit_file},
            config => $config,
            review_focus => $self->{_review_focus},
        );
        $self->{_term_audit_writer} = $writer;
    }

    $writer->write_row(
        {
            row                       => $self->{current_row},
            source_record             => $arg->{source_record},
            source_field              => $arg->{source_field},
            source_value              => $arg->{source_value},
            source_label              => $arg->{source_label},
            source_value_note         => $arg->{source_value_note},
            lookup_query              => $arg->{lookup_query},
            lookup_column             => $lookup_column,
            converted_term_label      => $entry->{label},
            converted_term_id         => $entry->{id},
            ontology                  => $arg->{ontology},
            configured_search_mode    => $config->{search},
            effective_search_mode     => $effective_search_mode,
            text_similarity_method    => $config->{text_similarity_method},
            min_text_similarity_score => $config->{min_text_similarity_score},
            levenshtein_weight        => $config->{levenshtein_weight},
            match_status              => $status,
            decision_reason           => $decision_reason,
            match_source              => $arg->{match_source},
            lookup_resolution         => $resolution,
            fallback_action           => $fallback_action,
            retrieval_path            => $retrieval_path,
            best_candidate_label      => $evidence->{best_candidate_label},
            best_candidate_id         => $evidence->{best_candidate_id},
            best_candidate_score      => $evidence->{best_candidate_score},
            score_margin              => $evidence->{score_margin},
            mapping_path              => $evidence->{mapping_path},
        },
        $check, $arg->{report_concept_id}
    );

    return 1;
}

sub finalize_term_audit {
    my ($self) = @_;
    return 1 unless exists $self->{_term_audit_writer};

    my $writer = delete $self->{_term_audit_writer};
    $writer->close;
    $self->{_term_audit_review} = $writer->review;
    return 1;
}

sub term_audit_review {
    my ($self) = @_;
    return $self->{_term_audit_review};
}

#############################
#############################
#  HELPER SUBS FOR MAPPING  #
#############################
#############################

sub map_ontology_term {
    my ($arg)    = @_;
    my $query    = $arg->{query};
    my $ontology = $arg->{ontology};
    my $self     = $arg->{self};
    my $column   = $arg->{column} // 'label';
    my $effective_search =
      $column eq 'id' || $column eq 'concept_id'
      ? 'exact'
      : ( $arg->{search} // $self->{search} // 'exact' );
    my $profile_enabled =
      $self && defined $self->{debug} && $self->{debug} >= 2;

    if ($profile_enabled) {
        $self->{db_profile}{mapping}{requests}++;
        $self->{db_profile}{ontology}{$ontology}{requests}++;
    }

    # 1) Historical guard: pure numeric label searches used to create noisy
    # matches in generic ontology lookups, so we still short-circuit them for
    # label-like queries. Do not apply this to explicit concept_id resolution,
    # or OMOP fallback by concept_id will never reach the DB.
    if ( looks_like_number($query) && $column ne 'concept_id' && $column ne 'id' ) {
        $self->{_report}->pair( 'terminology', $arg->{source_field}, $arg->{report_target},
            $arg->{source_value} // $query, $DEFAULT->{ontology_term},
            'unassigned', 'Numeric values are not searched as labels' )
          if $arg->{report_target} && $self->{_report};
        return $DEFAULT->{ontology_term};
    }

    # 2) If already an object, assume pre‑mapped
    return $query if ref $query eq 'HASH';

    # Cache lookup semantics as well as the query itself. Keeping the cache on
    # the converter prevents results leaking between API requests.
    my $column_key = $column;
    my $result_key = $arg->{require_concept_id} ? 'with_concept_id' : 'term';
    my $cache =
      ( $self->{_ontology_term_cache} ||= {} )->{$ontology}{$column_key}
      {$result_key} ||= {};

    # 3) Fast return on cache hit
    if ( exists $cache->{$query} ) {
        say "Skipping searching for <$query> in <$ontology> (cached)"
          if DEVEL_MODE;
        if ($profile_enabled) {
            $self->{db_profile}{mapping}{cache_hits}++;
            $self->{db_profile}{ontology}{$ontology}{cache_hits}++;
            my $resolution =
              $cache->{$query}{search_resolution} // 'fallback_na';
            $self->{db_profile}{final_resolution}{$resolution}++;
            $self->{db_profile}{ontology}{$ontology}{final_resolution}
              {$resolution}++;
        }
        my $cached = { %{ $cache->{$query} }, match_source => 'cache' };
        record_term_audit(
            {
                self                  => $self,
                source_record         => $arg->{source_record},
                source_field          => $arg->{source_field},
                report_target         => $arg->{report_target},
                source_value          => $arg->{source_value} // $query,
                source_label          => $arg->{source_label} // $query,
                lookup_query          => $query,
                lookup_column         => $column,
                ontology              => $ontology,
                term                  => $cached,
                effective_search_mode => $effective_search,
                match_source          => 'cache',
            }
          )
          unless exists $arg->{audit} && !$arg->{audit};
        return $arg->{return_metadata}
          ? $cached
          : _public_ontology_entry($cached);
    }

    # 4) --ohdsi-db
    if ( $ontology eq 'ohdsi' && !$self->{ohdsi_db} ) {

        #If -iomop and term not found in RAM <CONCEPT> die unless --ohdsi-db
        if ( $self->{method} =~ /^omop2bff/ ) {
            die "Could not find concept_id:<$query> in provided CONCEPT table. "
              . "Use --ohdsi-db to enable Athena‑OHDSI lookup.\n";
        }

        # Any search that involves 'ohdsi' as an ontology (e.g., mapping file)
        else {
            die "You have to use --ohdsi-db to perform Athena‑OHDSI lookups.\n";
        }
    }

    # 5) Perform the lookup
    say "Searching for <$query> in <$ontology>…" if DEVEL_MODE;
    if ($profile_enabled) {
        $self->{db_profile}{mapping}{db_lookups}++;
        $self->{db_profile}{ontology}{$ontology}{db_lookups}++;
    }
    my ( $id, $label, $concept_id, $search_resolution, $search_evidence ) =
      get_ontology_terms(
        {
            self                   => $self,
            sth_column_ref         => $self->{sth}{$ontology}{$column},
            query                  => $query,
            ontology               => $ontology,
            databases              => $self->{databases},
            column                 => $column,
            search                 => $effective_search,
            text_similarity_method => $self->{text_similarity_method},
            min_text_similarity_score => $self->{min_text_similarity_score},
            levenshtein_weight        => $self->{levenshtein_weight},
        }
    );
    if ($profile_enabled) {
        my $resolution = $search_resolution // 'fallback_na';
        $self->{db_profile}{final_resolution}{$resolution}++;
        $self->{db_profile}{ontology}{$ontology}{final_resolution}
          {$resolution}++;
    }

    # 6) Store in cache
    my $entry =
      $arg->{require_concept_id}
      ? {
        id                => $id,
        label             => $label,
        concept_id        => $concept_id,
        search_resolution => $search_resolution,
        search_evidence   => $search_evidence,
      }
      : {
        id                => $id,
        label             => $label,
        search_resolution => $search_resolution,
        search_evidence   => $search_evidence,
      };

    my $match_source = _term_match_status($entry) eq 'matched'
      ? 'db'
      : 'fallback_na';
    $entry->{match_source} = $match_source;
    $cache->{$query} = $entry;
    record_term_audit(
        {
            self                  => $self,
            source_record         => $arg->{source_record},
            source_field          => $arg->{source_field},
            report_target         => $arg->{report_target},
            source_value          => $arg->{source_value} // $query,
            source_label          => $arg->{source_label} // $query,
            lookup_query          => $query,
            lookup_column         => $column,
            ontology              => $ontology,
            term                  => $entry,
            effective_search_mode => $effective_search,
            match_source          => $match_source,
        }
      )
      unless exists $arg->{audit} && !$arg->{audit};

    return $arg->{return_metadata}
      ? { %{$entry} }
      : _public_ontology_entry($entry);
}

sub dotify_and_coerce_number {
    my $val = shift;

    # Premature return
    return undef unless ( defined $val && $val ne '' );

    # looks_like_number does not work with commas so we must tr first
    ( my $tr_val = $val ) =~ tr/,/./;

    #print "#$val#$tr_val#\n";

    # coercing to number $tr_val
    return looks_like_number($tr_val)
      ? 0 + $tr_val
      : $val;
}

sub get_current_utc_iso8601_timestamp {

    # Standard modules (gmtime()===>Coordinated Universal Time(UTC))
    # NB: The T separates the date portion from the time-of-day portion.
    #     The Z on the end means UTC (that is, an offset-from-UTC of zero hours-minutes-seconds).
    #     - The Z is pronounced “Zulu”.
    my $now = time();
    return strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime($now) );
}

my @common_month_days = ( 0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 );

sub map_iso8601_date2timestamp {
    my $iso_str = shift;
    $iso_str =~ s/ /T/;

    # Avoid building a DateTime for each streamed event. Leave leap days,
    # offsets, fractional seconds and invalid input to the full parser.
    my ( $date, $month, $day, $time ) = $iso_str =~ m{
        \A ([1-9]\d{3}-(\d{2})-(\d{2}))
        (?: T ((?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d) Z? )? \z
    }ax;
    if ( defined $date && $day > 0 && $day <= ( $common_month_days[$month] // 0 ) ) {
        return $date . 'T' . ( $time // '00:00:00' ) . 'Z';
    }

    my $dt = DateTime::Format::ISO8601->parse_datetime($iso_str);
    return $dt->strftime('%Y-%m-%dT%H:%M:%SZ');
}

sub map_iso8601_timestamp2date {
    my $iso_str = shift;
    $iso_str =~ s/\s+/T/;

    # split on 'T' and take the date portion
    my ($date) = split /T/, $iso_str;
    return $date;
}

sub get_date_component {
    my ( $date, $component ) = @_;
    $component //= 'year';
    $date =~ s/T.*//;    # get rid of 'T00:00:00Z'

    my @parts   = split /-/, $date;
    my %indexes = ( year => 0, month => 1, day => 2 );

    # Return the requested component if valid; otherwise, warn and return the year.
    return exists $indexes{$component}
      ? $parts[ $indexes{$component} ]
      : do {
        warn
"Invalid component <$component> requested. Returning year by default.\n";
        $parts[ $indexes{'year'} ];
      };
}

sub map_reference_range {
    my $arg         = shift;
    my $field       = $arg->{field};
    my $redcap_dict = $arg->{redcap_dict};
    my $unit        = $arg->{unit};
    my %hash = ( low => 'Text Validation Min', high => 'Text Validation Max' );
    my $hashref = {
        unit => $unit,
        map { $_ => undef } qw(low high)
    };    # Initialize low,high to undef
    for my $range (qw (low high)) {
        my $meta = $redcap_dict->field_meta($field);
        $hashref->{$range} =
          dotify_and_coerce_number( $meta->{ $hash{$range} } );
    }

    return $hashref;
}

sub map_reference_range_csv {
    my ( $unit, $range ) = @_;
    $range->{unit} = $unit;
    return $range;
}

sub map_age_range {
    my $str = shift;

    # Premature return if not range
    return { age =>
          { iso8601duration => 'P' . dotify_and_coerce_number($str) . 'Y' } }
      unless $str =~ m/\-|\+/;

    # if range
    $str =~ s/\+/\-999/;    # from '70+' '70-999'
    my ( $start, $end ) = split /\-/, $str;

    return {
        ageRange => {
            start => {
                iso8601duration => 'P' . dotify_and_coerce_number($start) . 'Y'
            },
            end =>
              { iso8601duration => 'P' . dotify_and_coerce_number($end) . 'Y' }
        }
    };
}

sub map2redcap_dict {
    my $arg = shift;
    my ( $redcap_dict, $participant, $field, $labels ) = (
        $arg->{redcap_dict}, $arg->{participant},
        $arg->{field},       $arg->{labels}
    );

    # Options:
    #  labels = 1
    #     _labels
    #  labels = 0
    #    'Field Note'

    # NB: Some numeric fields will get stringified at $participant->{$field}
    return $labels
      ? $redcap_dict->{$field}{_labels}{ $participant->{$field} }
      : $redcap_dict->{$field}{'Field Note'};
}

sub map2ohdsi {
    my $arg = shift;
    my ( $ohdsi_dict, $concept_id, $self ) =
      ( $arg->{ohdsi_dict}, $arg->{concept_id}, $arg->{self} );

    #######################
    # OPTION A: <CONCEPT> #
    #######################

    # NB1: Here we don't win any speed over using %SEEN as ...
    # .. we are already searching in a hash
    # NB2: $concept_id is stringified by hash
    my ( $data, $id, $label, $vocabulary ) = ( (undef) x 4 );
    if ( exists $ohdsi_dict->{$concept_id} ) {
        $id         = $ohdsi_dict->{$concept_id}{concept_code};
        $label      = $ohdsi_dict->{$concept_id}{concept_name};
        $vocabulary = $ohdsi_dict->{$concept_id}{vocabulary_id};
        # OMOP has local vocabulary labels such as "Type Concept" or "Meas Type".
        # Keep the vocabulary information but make it safe for Beacon CURIE-like ids.
        $vocabulary =~ s/\s+/_/g;
        $data       = { id => qq($vocabulary:$id), label => $label };
    }

    ######################
    # OPTION B: External #
    ######################

    else {
        $data = map_ontology_term(
            {
                query    => $concept_id,
                column   => 'concept_id',
                ontology => 'ohdsi',
                self     => $self
            }
        );
    }
    return $data;
}

sub convert2boolean {
    my $val = lc(shift);
    return
        ( $val eq 'true'  || $val eq 'yes' ) ? JSON::XS::true
      : ( $val eq 'false' || $val eq 'no' )  ? JSON::XS::false
      :                                        undef;            # unknown = undef

}

sub get_age_from_date_and_birthday {
    my $arg          = shift;
    my $birth_date   = $arg->{birth_day} or return;
    my $current_date = $arg->{date}      or return;

    # Assuming both dates are in a format like "YYYY-MM-DD" (or with spaces instead of a dash separator for the birth date)
    # Split the dates into year, month, and day.
    my ( $birth_year, $birth_month, $birth_day ) = split /[-\s]+/, $birth_date;
    my ( $current_year, $current_month, $current_day ) = split /-/,
      $current_date;

    # Calculate age based on year difference.
    my $age = $current_year - $birth_year;

    # If the current month/day is before the birthday month/day, subtract one year.
    if ( $current_month < $birth_month
        or ( $current_month == $birth_month && $current_day < $birth_day ) )
    {
        $age--;
    }

    # Return the age in ISO8601 duration format (e.g. "P31Y").
    return "P${age}Y";
}

sub get_date_at_age {
    my ( $duration_iso, $birthdate_iso ) = @_;

    # The missing-age placeholder is not an elapsed duration.
    return $DEFAULT->{date} if defined $duration_iso && $duration_iso eq $DEFAULT->{duration};

    # BFF-to-OMOP passes year_of_birth. DateTime interprets a bare year as
    # January 1, so a whole-year age needs no calendar arithmetic or objects.
    if ( defined $birthdate_iso && $birthdate_iso =~ /\A[1-9]\d{3}\z/a
        && defined $duration_iso && $duration_iso =~ /\AP(\d{1,3})Y\z/a )
    {
        my $year = $birthdate_iso + $1;
        return "$year-01-01" if $year <= 9999;
    }

    # Preserve the parser's validation and handling of full dates and leap days.
    my $birthdate = DateTime::Format::ISO8601->parse_datetime($birthdate_iso);

    # Here we only handle durations expressed solely in years.
    # For a string like "P31Y", extract the number 31.
    my $years;
    if ( $duration_iso =~ /^P(\d+)Y/ ) {
        $years = $1;
    }
    else {
        warn "Unsupported duration format: $duration_iso. Only durations in full years (P<number>Y) are supported. Using $DEFAULT->{date}.\n";
        return $DEFAULT->{date};
    }

    # Create a duration object for the extracted number of years.
    my $duration = DateTime::Duration->new( years => $years );

    # Add the duration to the birth date.
    my $date_at_age = $birthdate->clone->add_duration($duration);

    # Return the result in ISO format (YYYY-MM-DD)
    return $date_at_age->ymd;
}

sub generate_random_alphanumeric_string {

    #https://www.perlmonks.org/?node_id=233023
    return join( '',
        map { ( 'a' .. 'z', 'A' .. 'Z', 0 .. 9 )[ rand 62 ] } 0 .. shift );
}

sub map_operator_concept_id {
    my $arg  = shift;
    my $id   = $arg->{operator_concept_id};
    my $val  = $arg->{value_as_number};
    my $unit = $arg->{unit};

    # Define hash for possible values
    my %operator_concept_id = ( 4172704 => 'GT', 4172756 => 'LT' );

    #  4172703 => 'EQ';

    # $hasref will be used for return
    my $hashref = undef;

    # Only for GT || LT
    if ( exists $operator_concept_id{$id} ) {
        $hashref = {
            unit => $unit,
            map { $_ => undef } qw(low high)
        };    # Initialize low,high to undef
        if ( $operator_concept_id{$id} eq 'GT' ) {
            $hashref->{high} = dotify_and_coerce_number($val);
        }
        else {
            $hashref->{low} = dotify_and_coerce_number($val);
        }
    }
    return $hashref;
}

sub map_omop_visit_occurrence {

    # key eq 'visit_occurrence_id'
    # { '85' =>
    #    {
    #          'admitting_source_concept_id' => 0,
    #          'admitting_source_value' => undef,
    #          'care_site_id' => '\\N',
    #          'discharge_to_concept_id' => 0,
    #          'discharge_to_source_value' => undef,
    #          'person_id' => 1,
    #          'preceding_visit_occurrence_id' => 82,
    #          'provider_id' => '\\N',
    #          'visit_concept_id' => 9201,
    #          'visit_end_date' => '1981-08-19',
    #          'visit_end_datetime' => '1981-08-19 00:00:00',
    #          'visit_occurrence_id' => 85,
    #          'visit_source_concept_id' => 0,
    #          'visit_source_value' => '7879d5b2-1af2-49a7-a801-121de124c6af',
    #          'visit_start_date' => '1981-08-18',
    #          'visit_start_datetime' => '1981-08-18 00:00:00',
    #          'visit_type_concept_id' => 44818517
    #        }
    # }

    my $arg                 = shift;
    my $self                = $arg->{self};
    my $ohdsi_dict          = $arg->{ohdsi_dict};
    my $person_id           = $arg->{person_id};
    my $visit_occurrence_id = $arg->{visit_occurrence_id};
    my $visit_occurrence    = $self->{visit_occurrence};

    return undef unless defined $visit_occurrence_id && length $visit_occurrence_id
      && $visit_occurrence_id ne '\N' && $visit_occurrence_id ne '0';

    # warn if we don't have $visit_occurrence_id in VISIT_OCCURRENCE
    unless ( exists $visit_occurrence->{$visit_occurrence_id} ) {
        warn
"Sorry, but <visit_occurrence_id:$visit_occurrence_id> does not exist for <person_id:$person_id>\n"
          if DEVEL_MODE;

        # Premature return
        return undef;    # perlcritic Severity: 5
    }

    # A visit ID alone must never attach another person's encounter or raw row.
    my $hashref = $visit_occurrence->{$visit_occurrence_id};
    # Compare copies so stringification does not change JSON numeric IDs in provenance.
    my $visit_person_id = $hashref->{person_id};
    return undef unless defined $person_id && length $person_id && $person_id ne '\N'
      && defined $visit_person_id && $visit_person_id eq $person_id;

    my $concept = map2ohdsi(
        {
            ohdsi_dict => $ohdsi_dict,
            concept_id => $hashref->{visit_concept_id},
            self       => $self

        }
    );

    # *** IMPORTANT ***
    # Ad hoc to avoid using --ohdsi-db while we find a solution to EUNOMIA not being self-contained
    my $ad_hoc_44818517 = {
        id    => "Visit_Type:OMOP4822465",
        label => "Visit derived from encounter on claim"
    };
    my $type =
        $hashref->{visit_type_concept_id} == 44818517
      ? $ad_hoc_44818517
      : map2ohdsi(
        {
            ohdsi_dict => $ohdsi_dict,
            concept_id => $hashref->{visit_type_concept_id},
            self       => $self

        }
      );
    my $start_date = map_iso8601_date2timestamp( $hashref->{visit_start_date} );
    my $end_date   = map_iso8601_date2timestamp( $hashref->{visit_end_date} );
    my $info =
      _source_info_enabled($self)
      ? { VISIT_OCCURRENCE => { OMOP_columns => $hashref } }
      : undef;

    my $visit = {
        id            => $visit_occurrence_id,
        concept       => $concept,
        type          => $type,
        start_date    => $start_date,
        end_date      => $end_date,
        occurrence_id => $hashref->{visit_occurrence_id}
    };
    $visit->{_info} = $info if defined $info;
    return $visit;
}

sub convert_date_to_iso8601 {
    my $date = shift // '';

    # Trim any accidental whitespace
    $date =~ s/^\s+|\s+$//g;

    # Return default if input is empty
    return '1900-01-01' if $date eq '';

    # If already in ISO format (YYYY-MM-DD), return as-is
    if ( $date =~ /^\d{4}-\d{2}-\d{2}$/ ) {
        return $date;
    }

    # If dot-separated format with four-digit first element (YYYY.MM.DD)
    if ( $date =~ /^(\d{4})\.(\d{2})\.(\d{2})$/ ) {
        return "$1-$2-$3";
    }

    # If dot-separated format with two-digit first element (DD.MM.YYYY)
    if ( $date =~ /^(\d{2})\.(\d{2})\.(\d{4})$/ ) {
        return "$3-$2-$1";
    }

    # Optionally, handle any other unexpected format gracefully
    warn "Invalid date format: $date";
}

sub is_multidimensional {
    return ref shift ? 1 : 0;
}

sub validate_format {
    my ( $data, $format ) = @_;
    return ( $format eq 'pxf' )
      ? !!( exists $data->{subject} )
      : !( exists $data->{subject} );
}

sub get_info {
    my $self = shift;

    # Detecting the number of logical CPUs across different OSes
    my $os = $^O;
    my $threadshost = 1;

    if ( lc($os) eq 'darwin' ) {
        my $out = qx{/usr/sbin/sysctl -n hw.logicalcpu 2>/dev/null};
        chomp $out;
        $threadshost = $1 if defined $out && $out =~ /(\d+)/;
    }
    elsif ( lc($os) eq 'freebsd' ) {
        my $out = qx{sysctl -n hw.ncpu 2>/dev/null};
        chomp $out;
        $threadshost = $1 if defined $out && $out =~ /(\d+)/;
    }
    elsif ( $os eq 'MSWin32' ) {
        my $out = $ENV{NUMBER_OF_PROCESSORS};
        $threadshost = $1 if defined $out && $out =~ /(\d+)/;
    }
    else {
        my $out = qx{/usr/bin/nproc 2>/dev/null};
        chomp $out;
        $threadshost = $1 if defined $out && $out =~ /(\d+)/;
    }

    $threadshost = 0 + $threadshost;    # coercing it to be a number

    return {
        user => $ENV{'LOGNAME'}
          || $ENV{'USER'}
          || $ENV{'USERNAME'}
          || 'dummy-user',
        username            => $self->{username},
        threadshost         => $threadshost,
        cwd                 => cwd,
        id                  => $self->{id},
        hostname            => hostname,
        version             => $Convert::Pheno::VERSION,
        beaconSchemaVersion => '2.0.0',
    };
}

sub get_metaData {
    my $self = shift;

    # Setting a few variables
    my $username = $self->{username};

    # Setting resources
    my $resources = [
        {
            id   => 'icd10',
            name =>
'International Statistical Classification of Diseases and Related Health Problems 10th Revision',
            url             => 'https://icd.who.int/browse10/2019/en#',
            version         => '2019',
            namespacePrefix => 'ICD10',
            iriPrefix       => 'https://icd.who.int/browse10/2019/en#/'
        },
        {
            id              => 'ncit',
            name            => 'NCI Thesaurus',
            url             => 'http://purl.obolibrary.org/obo/ncit.owl',
            version         => '22.03d',
            namespacePrefix => 'NCIT',
            iriPrefix       => 'http://purl.obolibrary.org/obo/NCIT_'
        },
        {
            id              => 'athena-ohdsi',
            name            => 'Athena-OHDSI',
            url             => 'https://athena.ohdsi.org',
            version         => 'v5.3.1',
            namespacePrefix => 'OHDSI',
            iriPrefix       => 'http://www.fakeurl.com/OHDSI_'
        },
        {
            id              => 'hp',
            name            => 'Human Phenotype Ontology',
            url             => 'http://purl.obolibrary.org/obo/hp.owl',
            version         => '2023-04-05',
            namespacePrefix => 'HP',
            iriPrefix       => 'http://purl.obolibrary.org/obo/HP_'
        },
        {
            id              => 'omim',
            name            => 'Online Mendelian Inheritance in Man',
            url             => 'https://www.omim.org',
            version         => '2023-05-22',
            namespacePrefix => 'OMIM',
            iriPrefix       => 'http://omim.org/entry/'
        },
        {
            id   => 'cdisc-terminology',
            name => 'CDISC Terminology',
            url  =>
'https://www.cdisc.org/standards/terminology/controlled-terminology',
            version         => '2023-01-24',
            namespacePrefix => 'CDISC',
            iriPrefix       => 'http://www.fakeurl.com/CDISC_'
        }
    ];
    return {
        created                  => get_current_utc_iso8601_timestamp(),
        createdBy                => $username,
        submittedBy              => $username,
        phenopacketSchemaVersion => '2.0',
        resources                => $resources,
        externalReferences       => [
            {
                id        => 'PMID: 26262116',
                reference =>
                  'https://www.ncbi.nlm.nih.gov/pmc/articles/PMC4815923',
                description =>
'Observational Health Data Sciences and Informatics (OHDSI): Opportunities for Observational Researchers'
            }
        ]
    };
}

sub merge_omop_tables {
    my $individuals = shift;
    # A single patient (e.g. one openEHR composition set) yields one table set.
    $individuals = [$individuals] if ref($individuals) eq 'HASH' && exists $individuals->{PERSON};
    die "Expected an array reference" unless ref($individuals) eq 'ARRAY';

    my %merged;
    foreach my $ind (@$individuals) {

        # Ensure each individual record is a hashref.
        next unless ref($ind) eq 'HASH';

        # For each table in this individual...
        foreach my $table ( keys %$ind ) {

            # If the table is stored as an arrayref, merge its rows.
            if ( ref( $ind->{$table} ) eq 'ARRAY' ) {
                push @{ $merged{$table} }, @{ $ind->{$table} };
            }
            else {
                # If it's a single hash (one row), add it as a single element.
                push @{ $merged{$table} }, $ind->{$table};
            }
        }
    }
    return \%merged;
}

sub convert_label_to_days {
    my ( $label, $count ) = @_;

    # return undef on missing args
    return undef
      unless defined $label && defined $count && looks_like_number($count);

    my $key = lc $label;

    # normalize plural to singular
    $key =~ s/s$//;

    my %mult = (
        day   => 1,
        week  => 7,
        month => 30,
        year  => 365,
    );

    # lookup multiplier
    my $factor = $mult{$key};
    return undef unless defined $factor;

    return $factor * $count;
}

sub allocate_surrogate_integer {
    my ( $self, $scope, $source_key ) = @_;
    die "Missing scope for surrogate integer allocation\n"
      unless defined $scope && length $scope;
    die "Missing source key for surrogate integer allocation\n"
      unless defined $source_key && length $source_key;

    my $map = $self->{_surrogate_integer_map}{$scope} ||= {};
    return $map->{$source_key} if exists $map->{$source_key};

    my $next = ( $self->{_surrogate_integer_counter}{$scope} ||= 0 ) + 1;
    die "Surrogate integer overflow for <$scope>; OMOP integer max is <"
      . MAX_OMOP_INTEGER . ">\n"
      if $next > MAX_OMOP_INTEGER;

    $self->{_surrogate_integer_counter}{$scope} = $next;
    $map->{$source_key} = $next;
    return $next;
}

sub _source_info_enabled {
    my ($self) = @_;
    return !exists $self->{source_info} || $self->{source_info};
}

1;
