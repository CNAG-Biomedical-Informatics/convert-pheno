package Convert::Pheno::BFF::ToOMOP;

use strict;
use warnings;
use autodie;
use feature qw(say);
use Convert::Pheno::OMOP::Definitions qw(omop_integer_id);
use Convert::Pheno::BFF::Schema qw(normalize_bff_individual);
use Convert::Pheno::Utils::Scalar qw(quantity_value);
use Convert::Pheno::Utils::Default qw(get_defaults);
use Convert::Pheno::Mapping::Shared;
use Convert::Pheno::OMOP::Vocabulary qw(resolve_standard_concept fit_source_value);
use Convert::Pheno::Audit::OMOP qw(check_person check_event);
use Exporter 'import';

our @EXPORT = qw(do_bff2omop);
my $DEFAULT                       = get_defaults();
my $MEASUREMENT_ID_COUNT          = 0;
my $DRUG_EXPOSURE_ID_COUNT        = 0;
my $OBSERVATION_ID_COUNT          = 0;
my $CONDITION_OCCURRENCE_COUNT    = 0;
my $PROCEDURE_OCCURRENCE_ID_COUNT = 0;

# OMOP standard concept fields are domain-specific. An exact label in another
# domain is not interchangeable, even when its text is identical.
my %INVERSE_CONFIG = (
    gender             => { domains => ['Gender'] },
    race               => { domains => ['Race'] },
    ethnicity          => { domains => ['Ethnicity'] },
    demographic        => { domains => [ 'Race', 'Ethnicity' ] },
    disease            => { domains => ['Condition'] },
    stage              => { domains => ['Condition Status'] },
    exposure           => { domains => ['Observation'] },
    phenotypicFeature  => { domains => ['Observation'] },
    procedure          => { domains => ['Procedure'] },
    measurement        => { domains => ['Measurement'] },
    measurementValue   => {
        domains       => ['Meas Value'],
        relationships => ['Maps to value'],
    },
    treatment => { domains => ['Drug'] },
    unit      => { domains => ['Unit'] },
    route     => { domains => ['Route'] },
);

my %SOURCE_FIELDS = (
    gender => 'sex', demographic => 'ethnicity',
    disease => 'diseases.diseaseCode', exposure => 'exposures.exposureCode',
    phenotypicFeature => 'phenotypicFeatures.featureType',
    procedure => 'interventionsOrProcedures.procedureCode',
    measurement => 'measurements.assayCode', measurementValue => 'measurements.measurementValue',
    treatment => 'treatments.treatmentCode', route => 'treatments.routeOfAdministration',
);

###############
###############
#  BFF2OMOP   #
###############
###############

sub _reserved_ids {
    my ( $people, $scope ) = @_;
    my %reserved;
    for my $person (@$people) {
        next unless ref($person) eq 'HASH';
        if ( $scope eq 'person' ) {
            my $id = omop_integer_id( $person->{id} );
            $reserved{$id} = 1 if defined $id && $id > 0;
            next;
        }
        for my $field (qw(diseases exposures phenotypicFeatures interventionsOrProcedures measures measurements treatments)) {
            for my $event ( @{ $person->{$field} || [] } ) {
                my $visit = $event->{_visit} or next;
                my $id = omop_integer_id( $visit->{occurrence_id} );
                $reserved{$id} = 1 if defined $id && $id > 0;
            }
        }
    }
    return \%reserved;
}

sub _omop_id {
    my ( $self, $scope, $source, $key ) = @_;
    my $integer = omop_integer_id($source);
    return $integer if defined $integer;

    # Only scan the batch if a surrogate is needed. A numeric ID later in
    # the file must never collide with an earlier text ID.
    my $state = $self->{_omop_ids};
    my $reserved = $state->{$scope} //= _reserved_ids( $state->{people}, $scope );
    my $assigned = allocate_surrogate_integer( $state, $scope, $key // $source, $reserved );
    if ( $scope eq 'person' ) {
        # Count distinct source IDs, not repeated rows or gaps in the sequence.
        my $count = keys %{ $state->{_surrogate_integer_map}{person} };
        if ( $count > ( $state->{assigned} // 0 ) ) {
            $state->{assigned} = $count;
            $self->{_report}->pair( 'field', 'id', 'PERSON.person_id', $source, $assigned,
                'transformed', 'Assigned an integer ID; original kept in PERSON.person_source_value' )
              if $self->{_report};
        }
    }
    return $assigned;
}

sub do_bff2omop {
    my ( $self, $bff ) = @_;

    # Premature return if no input
    return unless defined($bff);

    # Validate that input is in BFF format.
    die "Input format error: Are you sure your input is not already OMOP?\n"
      unless validate_format( $bff, 'bff' );
    $bff = normalize_bff_individual($self, $bff);

    $self->{_omop_ids} ||= { people => [$bff] };
    my $person_id = _omop_id( $self, 'person', $bff->{id} );

    # Create a new OMOP structure.
    # This will be a hash with keys corresponding to OMOP table names.
    my $omop = {};

    # Convert individual components.
    # Pass the precomputed $person_id to each conversion sub.
    _map_person( $self, $bff, $omop, $person_id );
    _map_diseases( $self, $bff, $omop, $person_id );
    _map_exposures( $self, $bff, $omop, $person_id );
    _map_phenotypicFeatures( $self, $bff, $omop, $person_id );
    _map_interventionsOrProcedures( $self, $bff, $omop, $person_id );
    _map_measurements( $self, $bff, $omop, $person_id );
    _map_treatments( $self, $bff, $omop, $person_id );

    check_person( $self->{_report}, $bff, $omop ) if $self->{_report};

    # (Optionally, additional tables such as VISIT_OCCURRENCE or OBSERVATION_PERIOD
    # could be derived from extra info in $bff.)
    #print Dumper $omop;
    return $omop;
}

###############################################################################
# Private conversion subs (each inverts part of the OMOP2BFF mapping)
###############################################################################

sub _date_of_birth {
    my ($bff) = @_;
    my $info = ref( $bff->{info} ) eq 'HASH' ? $bff->{info} : {};
    my $phenopacket_info =
      ref( $info->{phenopacket} ) eq 'HASH' ? $info->{phenopacket} : {};
    return $phenopacket_info->{dateOfBirth} // $info->{dateOfBirth};
}

sub _map_person {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;
    my $person;
    $person->{person_id}           = $person_id;
    my $source_id = $bff->{id};
    $person->{person_source_value} = defined $source_id ? "$source_id" : undef;

    my $date_of_birth = _date_of_birth($bff);
    $person->{birth_datetime} = $date_of_birth // $DEFAULT->{timestamp};
    if ( defined($date_of_birth) ) {
        for (qw/year month day/) {
            $person->{ $_ . '_of_birth' } =
              get_date_component( $date_of_birth, $_ );
        }
    }
    else {
        $person->{year_of_birth} = $DEFAULT->{year};
    }

    # Convert sex: now done via our new generic inverse_map.
    (
        $person->{gender_concept_id},
        $person->{gender_source_value},
        $person->{gender_source_concept_id}
      ) =
      inverse_map( 'gender', $bff->{sex}, 'label', $self );

    ( $person->{race_concept_id}, $person->{race_source_value},
        $person->{race_source_concept_id} ) =
      ( $DEFAULT->{concept_id}, '', $DEFAULT->{concept_id} );
    ( $person->{ethnicity_concept_id}, $person->{ethnicity_source_value},
        $person->{ethnicity_source_concept_id} ) =
      ( $DEFAULT->{concept_id}, '', $DEFAULT->{concept_id} );

    if ( exists $bff->{ethnicity} ) {
        my ( $concept_id, $source_value, $source_concept_id, $resolution ) =
          inverse_map( 'demographic', $bff->{ethnicity}, 'label', $self );
        my $target = $resolution->{target_domain} // 'Race';
        my $prefix = $target eq 'Ethnicity' ? 'ethnicity' : 'race';
        $person->{ $prefix . '_concept_id' }        = $concept_id;
        $person->{ $prefix . '_source_value' }      = $source_value;
        $person->{ $prefix . '_source_concept_id' } = $source_concept_id;
    }

    # Some synthetic OMOP datasets place country of birth in
    # ethnicity_source_value. Retain that established fallback only when BFF
    # did not provide a term that resolves to the OMOP Ethnicity domain.
    if ( exists $bff->{geographicOrigin}
        && !$person->{ethnicity_concept_id} )
    {
        # This is source-text preservation, not an ethnicity correspondence.
        # Do not search geography in the Ethnicity domain or report it as a
        # failed lookup. Both concept identifiers deliberately remain zero.
        $person->{ethnicity_source_value} =
          _source_text( $self, 'geographicOrigin', $bff->{geographicOrigin} );
        $person->{ethnicity_source_concept_id} = $DEFAULT->{concept_id};
    }

    # Save the PERSON record one person per individual)
    $omop_ref->{PERSON} = $person;

}

# Geographic origin and dose units have source columns but no OHDSI lookup.
sub _source_text {
    my ( $self, $field, $term ) = @_;
    my $origin = $field eq 'geographicOrigin';
    my $id = ref($term) eq 'HASH' ? ( $term->{id} // '' ) : '';
    my $label = ref($term) eq 'HASH' ? $term->{label} : $term;
    if ($origin) {
        $label //= '';
        s/^\s+|\s+$//g for ($id, $label);
    }
    my $input = $origin && !length($label) ? $id : $label;
    my ( $output, $note ) = fit_source_value( $self, $field, $input, $id );
    return $output unless $note || ( $origin && length($input) );
    if ( $self->{_report} && !$note ) {
        $self->{_report}->pair( 'field', $field, 'PERSON.ethnicity_source_value',
            $term, $output, 'preserved', 'Source text only, not an ethnicity lookup' );
    }
    my $reason = length($output) ? 'source_value_preserved' : 'source_value_omitted';
    record_term_audit({
        self => $self, source_field => $field,
        source_value => length($id) ? $id : $input, source_label => $label,
        source_value_note => $note, term => {label => $output}, ontology => 'ohdsi',
        match_status => length($output) ? 'preserved' : 'not_searched', decision_reason => $reason,
        lookup_resolution => $reason, match_source => 'source',
        fallback_action => $origin ? 'concept_0' : 'none',
    });
    return $output;
}

sub _onset_age {
    my ($event) = @_;
    my $onset = $event->{ageOfOnset};
    return undef unless ref($onset) eq 'HASH';
    return ref($onset->{age}) eq 'HASH' ? $onset->{age}{iso8601duration} : $onset->{iso8601duration};
}

sub _date_from_age {
    my ( $self, $bff, $year, $duration, $source, $target ) = @_;
    my $date = $duration ? get_date_at_age( $duration, $year ) : $DEFAULT->{date};
    if (my $report = $self->{_report}) {
        $report->pair( 'field', $source, $target, $duration, $date,
            !$duration ? ( 'defaulted', 'Missing onset age' )
          : $duration eq $DEFAULT->{duration} ? ( 'defaulted', 'Unknown onset age' )
          : $duration !~ /^P\d+Y/ ? ( 'defaulted', 'Unsupported age duration' )
          : !defined _date_of_birth($bff) ? ( 'defaulted', 'Age added to the default birth year' )
          : ( 'transformed', 'January 1 of birth year plus age in years' ) );
    }
    return $date;
}

# JSON and YAML booleans stringify as 1/0. A literal "false" is truthy in
# Perl, so test for an explicit positive flag, including legacy negated.
sub _is_excluded {
    my ($event) = @_;
    for my $flag (qw(excluded negated)) {
        my $value = $event->{$flag};
        return 1 if defined $value && $value =~ /\A(?:1|true)\z/i;
    }
    return 0;
}

# Convert BFF diseases into OMOP CONDITION_OCCURRENCE rows.
sub _map_diseases {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;

    my @conditions;
    my $excluded = 0;

    for my $disease ( @{ $bff->{diseases} // [] } ) {
        if ( _is_excluded($disease) ) {
            ++$excluded;
            next;
        }
        my $cond;

        $cond->{condition_occurrence_id} = ++$CONDITION_OCCURRENCE_COUNT;

        # We now call our generic inverse_map:
        (
            $cond->{condition_concept_id},
            $cond->{condition_source_value},
            $cond->{condition_source_concept_id}
          ) =
          inverse_map( 'disease', $disease->{diseaseCode}, 'label', $self );

        $cond->{condition_start_date} = _date_from_age(
            $self, $bff, $omop_ref->{PERSON}{year_of_birth}, _onset_age($disease),
            'diseases.ageOfOnset', 'CONDITION_OCCURRENCE.condition_start_date' );

        # TEMPORARY SOLUTION: Setting defaults
        # mrueda: Apr-2025
        $cond->{condition_type_concept_id} = $DEFAULT->{concept_id};

        _attach_common( $self, $cond, $disease, $person_id );
        check_event( $self->{_report}, 'diseases', $disease, $cond, $omop_ref->{PERSON} )
          if $self->{_report};

        # Optionally map stage to condition_status_concept_id.
        #if ( exists $disease->{stage} ) {
        #}

        push @conditions, $cond;
    }
    $self->{_report}->records( 'diseases', 'CONDITION_OCCURRENCE',
        scalar @{ $bff->{diseases} || [] }, scalar @conditions,
        excluded => $excluded, note => $excluded ? 'Excluded or negated diseases do not produce condition rows' : undef )
      if $self->{_report};
    $omop_ref->{CONDITION_OCCURRENCE} = \@conditions if @conditions;

}

sub _writes_55 {
    my ($self) = @_;
    return ($self->{_omop_output_version} // '') eq '5.5';
}

# Source concepts describe the original code, not necessarily the standard
# concept selected by the vocabulary resolver.
sub _source_columns {
    my ( $event, $table ) = @_;
    my $info = $event->{_info};
    return {} unless ref($info) eq 'HASH' && ref($info->{$table}) eq 'HASH';
    my $columns = $info->{$table}{OMOP_columns};
    return ref($columns) eq 'HASH' ? $columns : {};
}

sub _observation_value {
    my ( $self, $obs, $event, $field ) = @_;
    $obs->{value_as_number} = quantity_value( $event->{value}, "$field.value" ) // $DEFAULT->{value};
    $obs->{value_as_concept_id} = '';
    $obs->{value_as_string} = '';
    my $unit_source;
    ( $obs->{unit_concept_id}, $obs->{unit_source_value}, $unit_source ) =
      inverse_map( 'unit', $event->{unit}, 'label', $self, "$field.unit" );
    return unless _writes_55($self);

    my $source = _source_columns( $event, 'OBSERVATION' );
    my $unit = omop_integer_id($source->{unit_source_concept_id}) // ($unit_source || undef);
    my $value = omop_integer_id($source->{value_as_source_concept_id});
    $obs->{unit_source_concept_id} = $unit if defined $unit;
    $obs->{value_as_source_concept_id} = $value if defined $value;
    # A recorded date value is distinct from the visit date or onset.
    my $date = _calendar_date($source->{value_as_date});
    if ($date) {
        $obs->{value_as_date} = $date;
        delete $obs->{value_as_number} unless defined $event->{value}
          && ( $field ne 'exposures' || $event->{value} ne $DEFAULT->{value} );
    }
}

# Convert BFF exposures into OMOP OBSERVATION rows.
sub _map_exposures {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;

    my @observations;

    for my $exposure ( @{ $bff->{exposures} // [] } ) {
        my $obs;

        $obs->{observation_id} = ++$OBSERVATION_ID_COUNT;

        # e.g., $exposure->{exposureCode} used in a generic mapping:
        (
            $obs->{observation_concept_id},
            $obs->{observation_source_value},
            $obs->{observation_source_concept_id}
          ) =
          inverse_map( 'exposure', $exposure->{exposureCode}, 'label', $self );

        # Date
        $obs->{observation_date} = $exposure->{date};

        _observation_value( $self, $obs, $exposure, 'exposures' );

        # TEMPORARY SOLUTION: Setting defaults
        # mrueda: Apr-2025
        $obs->{observation_type_concept_id} = $DEFAULT->{concept_id};

        _attach_common( $self, $obs, $exposure, $person_id );
        check_event( $self->{_report}, 'exposures', $exposure, $obs, $omop_ref->{PERSON} )
          if $self->{_report};

        push @observations, $obs;
    }
    $omop_ref->{OBSERVATION} = \@observations if @observations;
    $self->{_report}->records( 'exposures', 'OBSERVATION',
        scalar @{ $bff->{exposures} || [] }, scalar @observations ) if $self->{_report};
}

# A Beacon time element may be an age or a range rather than a calendar date.
sub _calendar_date {
    my ($moment) = @_;
    return undef
      unless defined $moment && !ref($moment) && $moment =~ /\A\d{4}-\d{2}-\d{2}(?:T|\s|\z)/;
    return map_iso8601_timestamp2date($moment);
}

# Convert BFF phenotypicFeatures into additional OMOP OBSERVATION rows.
sub _map_phenotypicFeatures {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;

    my @observations;
    my $excluded = 0;

    for my $feature ( @{ $bff->{phenotypicFeatures} // [] } ) {

        my $obs;

        if ( _is_excluded($feature) ) {
            ++$excluded;
            next;
        }

        $obs->{observation_id} = ++$OBSERVATION_ID_COUNT;

        # e.g., $feature->{featureType} used in a generic mapping:
        (
            $obs->{observation_concept_id},
            $obs->{observation_source_value},
            $obs->{observation_source_concept_id}
          ) =
          inverse_map( 'phenotypicFeature', $feature->{featureType},
            'label', $self );

        # Phenopackets can supply either an age object or a timestamp.
        my $onset = $feature->{onset};
        my $source = _writes_55($self) ? _source_columns($feature, 'OBSERVATION') : {};
        my $original = _calendar_date($source->{observation_date});
        my $birth = _calendar_date(_date_of_birth($bff));
        if ( $original && $birth && ref($onset) eq 'HASH'
            && ($onset->{iso8601duration} // '') eq get_age_from_date_and_birthday({date => $original, birth_day => $birth}) ) {
            # OMOP to Beacon expresses onset in whole years. Prefer the
            # original date if it still agrees with the supplied onset.
            $obs->{observation_date} = $original;
            $self->{_report}->copied('phenotypicFeatures._info.OBSERVATION.OMOP_columns.observation_date',
                'OBSERVATION.observation_date', $original, $obs->{observation_date}) if $self->{_report};
        }
        elsif ( ref($onset) eq 'HASH' && $onset->{iso8601duration} ) {
            $obs->{observation_date} = _date_from_age(
                $self, $bff, $omop_ref->{PERSON}{year_of_birth}, $onset->{iso8601duration},
                'phenotypicFeatures.onset', 'OBSERVATION.observation_date' );
        }
        else {
            my $date = _calendar_date($onset);
            $obs->{observation_date} = $date // $DEFAULT->{date};
            $self->{_report}->pair( 'field', 'phenotypicFeatures.onset', 'OBSERVATION.observation_date',
                $onset, $obs->{observation_date},
                defined $date ? ('transformed', 'Calendar date taken from onset')
                  : ('defaulted', defined $onset ? 'No usable calendar date in onset' : 'Missing onset') )
              if $self->{_report};
        }

        _observation_value( $self, $obs, $feature, 'phenotypicFeatures' );

        # TEMPORARY SOLUTION: Setting defaults
        # mrueda: Apr-2025
        $obs->{observation_type_concept_id} = $DEFAULT->{concept_id};

        _attach_common( $self, $obs, $feature, $person_id );
        check_event( $self->{_report}, 'phenotypicFeatures', $feature, $obs, $omop_ref->{PERSON} )
          if $self->{_report};

        push @observations, $obs;
    }

    $self->{_report}->records( 'phenotypicFeatures', 'OBSERVATION',
        scalar @{ $bff->{phenotypicFeatures} || [] }, scalar @observations,
        excluded => $excluded, note => $excluded ? 'Features marked absent do not produce observations' : undef )
      if $self->{_report};

    # Append these observations to any existing ones.
    if (@observations) {
        if ( exists $omop_ref->{OBSERVATION} ) {
            push @{ $omop_ref->{OBSERVATION} }, @observations;
        }
        else {
            $omop_ref->{OBSERVATION} = \@observations;
        }
    }
}

# Convert BFF interventionsOrProcedures into OMOP PROCEDURE_OCCURRENCE rows.
sub _map_interventionsOrProcedures {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;
    my @procedures;

    for my $proc ( @{ $bff->{interventionsOrProcedures} // [] } ) {

        my $procedure;

        $procedure->{procedure_occurrence_id} =
          ++$PROCEDURE_OCCURRENCE_ID_COUNT;

        (
            $procedure->{procedure_concept_id},
            $procedure->{procedure_source_value},
            $procedure->{procedure_source_concept_id}
          )
          = inverse_map( 'procedure', $proc->{procedureCode}, 'label', $self );

        $procedure->{procedure_date} =
          defined $proc->{dateOfProcedure}
          ? $proc->{dateOfProcedure}
          : $DEFAULT->{date};

        $procedure->{procedure_datetime} =
          defined $proc->{dateOfProcedure}
          ? map_iso8601_date2timestamp( $proc->{dateOfProcedure} )
          : $DEFAULT->{timestamp};

        # TEMPORARY SOLUTION: Setting defaults
        # mrueda: Apr-2025
        $procedure->{procedure_type_concept_id} = $DEFAULT->{concept_id};

        _attach_common( $self, $procedure, $proc, $person_id );
        check_event( $self->{_report}, 'interventionsOrProcedures', $proc, $procedure, $omop_ref->{PERSON} )
          if $self->{_report};

        push @procedures, $procedure;
    }
    $omop_ref->{PROCEDURE_OCCURRENCE} = \@procedures if @procedures;
}

# openEHR stores the observation timestamp in timeObserved. Keep the existing
# precedence for BFF producers that supply date or observationMoment.
sub _measurement_date {
    my ( $measure, $report ) = @_;
    my $date = $measure->{date};
    if ( defined $date && $date =~ /\S/ ) {
        $report->pair( 'field', 'measurements.date', 'MEASUREMENT.measurement_date', $date, $date,
            'preserved', 'Date copied' ) if $report;
        return $date;
    }

    for my $field (qw(observationMoment timeObserved)) {
        my $moment = $measure->{$field};
        my $path = "measurements.$field";
        if ( ref($moment) eq 'HASH' ) {
            $moment = $moment->{timestamp};
            $path .= '.timestamp';
        }
        my $calendar_date = _calendar_date($moment);
        next unless defined $calendar_date;
        $report->pair( 'field', $path, 'MEASUREMENT.measurement_date', $moment, $calendar_date,
            'transformed', 'Calendar date taken from timestamp' ) if $report;
        return $calendar_date;
    }
    if ($report) {
        my ($provided) = grep { defined $measure->{$_} && $measure->{$_} =~ /\S/ }
          qw(observationMoment timeObserved);
        $report->pair( 'field', 'measurements.' . ( $provided || 'date' ), 'MEASUREMENT.measurement_date',
            $measure->{ $provided || 'date' }, $DEFAULT->{date},
            'defaulted', $provided ? 'No usable calendar date in time element' : 'Missing date' );
    }
    return $DEFAULT->{date};
}

# Convert BFF measurements into OMOP MEASUREMENT rows.
sub _map_measurements {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;
    my @measurements;

    for my $measure ( @{ $bff->{measurements} // [] } ) {

        my $m;
        $m->{measurement_id} = ++$MEASUREMENT_ID_COUNT;

        (
            $m->{measurement_concept_id},
            $m->{measurement_source_value},
            $m->{measurement_source_concept_id}
          ) =
          inverse_map( 'measurement', $measure->{assayCode}, 'label', $self );
        $m->{measurement_date} = _measurement_date( $measure, $self->{_report} );

        # Determine measurement value. Beacon permits either a quantity or an
        # ontology term; the latter maps to OMOP value_as_concept_id.
        if ( exists $measure->{measurementValue} ) {
            my $value = $measure->{measurementValue};

            if ( ref($value) eq 'HASH' ) {
                my $quantity =
                    exists $value->{quantity} ? $value->{quantity}
                  : exists $value->{value} && exists $value->{unit} ? $value
                  : undef;

                if ( ref($quantity) eq 'HASH' ) {
                    $m->{value_as_number} = quantity_value( $quantity->{value},
                        'measurements.measurementValue.quantity.value' ) // $DEFAULT->{value};
                    if ( ref( $quantity->{referenceRange} ) eq 'HASH' ) {
                        $m->{range_low}  = $quantity->{referenceRange}{low};
                        $m->{range_high} = $quantity->{referenceRange}{high};
                    }
                    if ( ref( $quantity->{unit} ) eq 'HASH' ) {
                        (
                            $m->{unit_concept_id},
                            $m->{unit_source_value},
                            $m->{unit_source_concept_id}
                          ) =
                          inverse_map( 'unit', $quantity->{unit}, 'label', $self,
                              'measurements.measurementValue.quantity.unit' );
                    }
                }
                elsif ( exists $value->{id} ) {
                    my $value_source;
                    ( $m->{value_as_concept_id}, $m->{value_source_value}, $value_source ) =
                      inverse_map( 'measurementValue', $value, 'label', $self );
                    $m->{value_as_source_concept_id} = $value_source
                      if _writes_55($self) && $value_source;
                }
                else {
                    $m->{value_as_number} = -1;
                }
            }
            else {
                $m->{value_as_number} = quantity_value( $value, 'measurements.measurementValue' );
            }
        }
        else {
            $m->{value_as_number} = -1;
        }

        if (_writes_55($self)) {
            my $source = _source_columns( $measure, 'MEASUREMENT' );
            my $id = omop_integer_id($source->{value_as_source_concept_id});
            $m->{value_as_source_concept_id} = $id if defined $id;
        }
        $m->{value_source_value} = $m->{value_as_number}
          unless exists $m->{value_source_value};

        # A BFF measurement procedure describes how the assay was performed;
        # it is not OMOP provenance and must not populate a Type Concept field.
        $m->{measurement_type_concept_id} = $DEFAULT->{concept_id};

        _attach_common( $self, $m, $measure, $person_id );
        check_event( $self->{_report}, 'measurements', $measure, $m, $omop_ref->{PERSON} )
          if $self->{_report};

        push @measurements, $m;
    }
    $omop_ref->{MEASUREMENT} = \@measurements if @measurements;
}

# Convert BFF treatments into OMOP DRUG_EXPOSURE rows.
sub _map_treatments {
    my ( $self, $bff, $omop_ref, $person_id ) = @_;
    my @treatments;

    for my $treatment ( @{ $bff->{treatments} // [] } ) {
        my $drug;

        $drug->{drug_exposure_id} = ++$DRUG_EXPOSURE_ID_COUNT;

        # TEMPORARY
        $drug->{drug_type_concept_id} = 0;

        (
            $drug->{drug_concept_id},
            $drug->{drug_source_value},
            $drug->{drug_source_concept_id}
          ) =
          inverse_map( 'treatment', $treatment->{treatmentCode},
            'label', $self );

        if ( exists $treatment->{doseIntervals}
            and @{ $treatment->{doseIntervals} } )
        {
            my $quantity = $treatment->{doseIntervals}[0]{quantity} // {};
            $drug->{quantity} = quantity_value( $quantity->{value}, 'treatments.doseIntervals.quantity.value' )
              // $DEFAULT->{value};
            $drug->{dose_unit_source_value} = _source_text(
                $self, 'treatments.doseIntervals.quantity.unit', $quantity->{unit} );
        }
        else {
            $drug->{quantity} = -1;
        }

        ( $drug->{route_concept_id}, $drug->{route_source_value} ) =
          inverse_map( 'route', $treatment->{routeOfAdministration},
            'label', $self );

        my ( $interval_start, $interval_end );
        if ( exists $treatment->{doseIntervals}
            and @{ $treatment->{doseIntervals} } )
        {
            my $interval = $treatment->{doseIntervals}[0]{interval} // {};
            $interval_start = $interval->{start};
            $interval_end   = $interval->{end};
        }

        # Prefer explicit dose interval dates. If only one bound is present,
        # reuse it for both OMOP-required date fields.
        if ( $interval_start || $interval_end ) {
            my $resolved_start = $interval_start // $interval_end;
            my $resolved_end   = $interval_end   // $interval_start;

            $drug->{drug_exposure_start_date} =
              map_iso8601_timestamp2date($resolved_start);
            $drug->{drug_exposure_end_date} =
              map_iso8601_timestamp2date($resolved_end);
        }
        else {
            $drug->{drug_exposure_start_date} = _date_from_age(
                $self, $bff, $omop_ref->{PERSON}{year_of_birth}, _onset_age($treatment),
                'treatments.ageOfOnset', 'DRUG_EXPOSURE.drug_exposure_start_date' );
            $drug->{drug_exposure_end_date} = $drug->{drug_exposure_start_date};
        }

        my $cumulative = $treatment->{cumulativeDose} // {};
        my $unit_label = ( $cumulative->{unit} // {} )->{label};
        $drug->{days_supply} = $unit_label
          ? convert_label_to_days( $unit_label, $cumulative->{value} ) : '';

        _attach_common( $self, $drug, $treatment, $person_id );
        check_event( $self->{_report}, 'treatments', $treatment, $drug, $omop_ref->{PERSON} )
          if $self->{_report};

        push @treatments, $drug;
    }
    $omop_ref->{DRUG_EXPOSURE} = \@treatments if @treatments;
}

sub inverse_map {
    my ( $mapping_type, $hashref, $key, $self, $source_field ) = @_;

    $source_field //= $SOURCE_FIELDS{$mapping_type};

    my $config = $INVERSE_CONFIG{$mapping_type};
    unless ($config) {
        warn "Unknown mapping type <$mapping_type>; returning (0,'')\n";
        return ( 0, '', 0 );
    }

    my $term = ref($hashref) eq 'HASH'
      ? $hashref
      : { $key => defined $hashref ? $hashref : q{} };
    my $result = resolve_standard_concept(
        {
            self         => $self,
            term         => $term,
            mapping_type => $mapping_type,
            source_field => $source_field,
            %{$config},
        }
    );

    return (
        $result->{concept_id},
        $result->{source_value},
        $result->{source_concept_id},
        $result,
    );
}

sub _attach_common {

    # Individuals default schema does not provice anything related to visit
    # Taking information if Convert-Pheno set it

    my ( $self, $row, $ent, $pid ) = @_;
    $row->{person_id} = $pid;
    my $v = $ent->{_visit} // undef;
    my $visit_occurrence_id = $v->{occurrence_id} // '';
    if ( length $visit_occurrence_id ) {
        my $visit_key = $v->{composite} // $visit_occurrence_id;
        $visit_occurrence_id = _omop_id( $self, 'visit', $visit_occurrence_id, "$pid:$visit_key" );
    }
    $row->{visit_occurrence_id} = $visit_occurrence_id;
    $row->{visit_detail_id}     = $v->{detail_id} // '';
}

1;
