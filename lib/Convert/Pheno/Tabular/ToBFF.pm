package Convert::Pheno::Tabular::ToBFF;

use strict;
use warnings;
use autodie;

use Exporter 'import';
use JSON::XS;
use Scalar::Util qw(blessed);
use Storable qw(dclone);

use Convert::Pheno::Audit::Conversion;
use Convert::Pheno::Context;
use Convert::Pheno::Mapping::Shared;
use Convert::Pheno::Model::Bundle;
use Convert::Pheno::Tabular::Record;
use Convert::Pheno::Utils::Default qw(get_defaults);
use Convert::Pheno::Utils::Scalar qw(as_number quantity_value);

our @EXPORT_OK = qw(
  map_tabular_biosamples
  map_tabular_individual
  run_tabular_to_bundle
);

my $DEFAULT = get_defaults();
my @REDCAP_META_FIELDS = ( 'Field Label', 'Field Note', 'Field Type' );

sub run_tabular_to_bundle {
    my ( $self, $participant, $context ) = @_;
    my $mapping = _mapping($self);

    $context ||= Convert::Pheno::Context->from_self(
        $self,
        {
            source_format => $mapping->{_compiled}{sourceProfile},
            target_format => 'beacon',
            entities      => $self->{entities} || ['individuals'],
        }
    );

    my $bundle = Convert::Pheno::Model::Bundle->new(
        {
            context  => $context,
            entities => $context->entities,
        }
    );

    # Only the bounded mapping preview needs per-row evidence. Keep the same
    # converter across rows for baseline values and cached terminology.
    my ( $individual, $record );
    if ( my $rows = $self->{_preview_rows} ) {
        my %examples;
        local $self->{_report} = Convert::Pheno::Audit::Conversion->new(
            $self->{method}, ['individuals'], \%examples );
        ( $individual, $record ) = _map_individual( $self, $participant, $mapping );
        push @$rows, { row => $self->{current_row}, written => defined($individual),
            report => $self->{_report}, examples => \%examples };
    }
    else {
        ( $individual, $record ) = _map_individual( $self, $participant, $mapping );
    }
    return $bundle unless defined $individual;

    $bundle->add_entity( individuals => $individual );

    if ( _context_requests_entity( $context, 'biosamples' ) ) {
        for my $biosample (
            @{ _map_biosamples( $self, $record, $mapping, $individual->{id} ) }
          )
        {
            $bundle->add_entity( biosamples => $biosample );
        }
    }

    return $bundle;
}

sub map_tabular_individual {
    my ( $self, $participant ) = @_;
    my ( $individual ) = _map_individual( $self, $participant, _mapping($self), 1 );
    return $individual;
}

sub map_tabular_biosamples {
    my ( $self, $record, $individual_id ) = @_;
    my $mapping = _mapping($self);
    my $tabular_record = blessed($record) && $record->can('value')
      ? $record
      : Convert::Pheno::Tabular::Record->new(
        {
            source => $mapping->{_compiled}{recordProfile},
            raw    => $record,
        }
      );

    return _map_biosamples(
        $self,
        $tabular_record,
        $mapping,
        $individual_id,
        1,
    );
}

sub _map_individual {
    my ( $self, $participant, $mapping, $augment ) = @_;
    local $self->{_report} = $self->{_report} && $self->{_report}->for_entity('individuals');
    my $report = $self->{_report};
    my $individual_mapping = $mapping->{beacon}{individuals};
    my $record = blessed($participant) && $participant->can('value')
      ? $participant
      : Convert::Pheno::Tabular::Record->new(
        {
            source      => $mapping->{_compiled}{recordProfile},
            raw         => $participant,
            redcap_dict => $self->{data_redcap_dict},
        }
      );

    _apply_baseline( $self, $record, $mapping );

    my $id_mapping = $individual_mapping->{id};
    my $primary_key = $id_mapping->{source}{primaryKey};
    my $sex_field   = $individual_mapping->{sex}{source}{field};
    my $rows = ($self->{method} // '') eq 'cdiscodm2bff' ? 'ODM study events' : 'Source rows';
    for my $field ( $primary_key, $sex_field ) {
        next if _has_value( $record->value($field) );
        if ($report) {
            my $key = $field eq $primary_key ? 'id' : 'sex';
            $report->records( $rows, 'individuals', 1, 0, skipped => 1,
                note => "Missing required value for $key" );
            $report->check( 'field', $field, $key, 'missing', 'Required value missing, no individual written' );
        }
        return;
    }

    my $individual_id = _join_id( $record, $id_mapping );
    my $ctx = {
        self          => $self,
        mapping       => $mapping,
        record        => $record,
        individual_id => $individual_id,
    };

    my $individual = { id => $individual_id };

    _map_diseases( $individual, $individual_mapping->{diseases}, $ctx );
    _map_scalar_term( $individual, 'ethnicity', $individual_mapping->{ethnicity}, $ctx );
    _map_exposures( $individual, $individual_mapping->{exposures}, $ctx );
    _map_scalar_term( $individual, 'geographicOrigin', $individual_mapping->{geographicOrigin}, $ctx );
    _map_info( $individual, $individual_mapping->{info}, $ctx );
    _map_procedures( $individual, $individual_mapping->{interventionsOrProcedures}, $ctx );
    _map_scalar_value( $individual, 'karyotypicSex', $individual_mapping->{karyotypicSex}, $ctx );
    _map_measurements( $individual, $individual_mapping->{measurements}, $ctx );
    _map_phenotypic_features( $individual, $individual_mapping->{phenotypicFeatures}, $ctx );
    _map_scalar_term( $individual, 'sex', $individual_mapping->{sex}, $ctx );
    _map_treatments( $individual, $individual_mapping->{treatments}, $ctx );

    # When augmenting a native record, its source mapper counts the row and
    # checks the final ID. Only the mapping-specific checks belong here.
    if ($report && !$augment) {
        $report->records( $rows, 'individuals', 1, 1 );
        my $fields = $id_mapping->{source}{fields};
        if (@$fields == 1) {
            $report->copied( $fields->[0], 'id', $record->value($fields->[0]), $individual->{id} );
        }
        else {
            for my $key (@$fields) {
                my $part = $record->value($key);
                $report->pair( 'field', $key, 'id', $part, $individual->{id}, _has_value($part)
                    ? ( 'transformed', 'Part of a composite identifier' )
                    : ( 'defaulted', 'Missing part of a composite identifier' ) );
            }
        }
    }
    return ( $individual, $record );
}

sub _mapping {
    my ($self) = @_;
    my $mapping = $self->{data_mapping_file};
    die "The tabular mapping was not compiled\n"
      unless ref($mapping) eq 'HASH'
      && ref( $mapping->{_compiled} ) eq 'HASH';
    return $mapping;
}

sub _apply_baseline {
    my ( $self, $record, $mapping ) = @_;
    my $baseline = $mapping->{records}{baseline} or return 1;
    my $id_field = $mapping->{beacon}{individuals}{id}{source}{primaryKey};
    my $id = $record->value($id_field);
    return 1 unless _has_value($id);

    my $cache = $self->{_mapping_baseline}{ $mapping->{project}{id} }{$id} ||= {};
    for my $field ( @{ $baseline->{sourceFields} } ) {
        my $value = $record->value($field);
        # Propagate the original code so each rule can still read either the
        # code or its dictionary label on later visits.
        $cache->{$field} = $record->working_value($field)
          if _has_value($value) && !exists $cache->{$field};
        $record->set_value( $field, $cache->{$field} )
          if !_has_value($value) && exists $cache->{$field};
    }

    return 1;
}

sub _join_id {
    my ( $record, $mapping ) = @_;
    my $separator = exists $mapping->{separator} ? $mapping->{separator} : ':';
    my $missing = exists $mapping->{missingValue} ? $mapping->{missingValue} : 'NA';
    return join $separator,
      map {
        my $value = $record->value($_);
        _has_value($value) ? $value : $missing;
      } @{ $mapping->{source}{fields} };
}

sub _map_scalar_term {
    my ( $individual, $property, $rule, $ctx ) = @_;
    return 1 unless ref($rule) eq 'HASH';
    return 1 unless _source_matches( $rule->{source}, $ctx->{record} );

    my $term = _map_term( $rule->{target}, $rule->{source}{field}, $ctx, target => $property );
    $individual->{$property} = $term if defined $term;
    return 1;
}

sub _map_scalar_value {
    my ( $individual, $property, $rule, $ctx ) = @_;
    return 1 unless ref($rule) eq 'HASH';
    return 1 unless _source_matches( $rule->{source}, $ctx->{record} );

    my $value = _resolve_value( $rule->{target}, $rule->{source}{field}, $ctx );
    $individual->{$property} = $value if defined $value;
    return 1;
}

sub _map_diseases {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'diseases' ) } ) {
            my $field  = $rule->{source}{field};
            my $target = $rule->{target};
            my $code = _map_term( $target->{diseaseCode}, $field, $item_ctx, target => 'diseases.diseaseCode' );
            next unless defined $code;

            my $disease = {
                diseaseCode => $code,
                ageOfOnset  => exists $target->{ageOfOnset}
                ? _map_age(
                    _resolve_value( $target->{ageOfOnset}, $field, $item_ctx )
                  )
                : _clone( $DEFAULT->{age} ),
                severity => _clone( $DEFAULT->{ontology_term} ),
                stage    => _clone( $DEFAULT->{ontology_term} ),
            };

            if ( exists $target->{familyHistory} ) {
                my $value = _resolve_value(
                    $target->{familyHistory},
                    $field,
                    $item_ctx,
                );
                $disease->{familyHistory} = convert2boolean($value)
                  if defined $value;
            }

            _add_visit( $disease, $item_ctx );
            _append_event( $individual, 'diseases', $disease, $item_ctx );
        }
    }
    return 1;
}

sub _map_exposures {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'exposures' ) } ) {
            my $field  = $rule->{source}{field};
            my $target = $rule->{target};
            my $code = _map_term( $target->{exposureCode}, $field, $item_ctx, target => 'exposures.exposureCode' );
            next unless defined $code;

            my $source_value = $item_ctx->{record}->value($field);
            my $value = exists $target->{value}
              ? _resolve_value( $target->{value}, $field, $item_ctx )
              : $source_value;

            my $exposure = {
                exposureCode => $code,
                ageAtExposure => exists $target->{ageAtExposure}
                ? _map_age(
                    _resolve_value(
                        $target->{ageAtExposure}, $field, $item_ctx
                    )
                  )
                : _clone( $DEFAULT->{age} ),
                unit => _map_term( $target->{unit}, $field, $item_ctx, target => 'exposures.unit' ),
                value => as_number( $value, $field ) // $DEFAULT->{value},
                date => exists $target->{date}
                ? _resolve_value( $target->{date}, $field, $item_ctx )
                : $DEFAULT->{date},
                duration => exists $target->{duration}
                ? _resolve_value( $target->{duration}, $field, $item_ctx )
                : $DEFAULT->{duration},
            };
            $exposure->{_info} = $field
              if _source_info_enabled( $item_ctx->{self} );
            _add_visit( $exposure, $item_ctx );
            _append_event( $individual, 'exposures', $exposure, $item_ctx );
        }
    }
    return 1;
}

sub _map_info {
    my ( $individual, $rule, $ctx ) = @_;
    $rule ||= { source => { fields => [] } };
    $individual->{info} ||= {};

    for my $field ( @{ $rule->{source}{fields} || [] } ) {
        next unless defined $ctx->{record}->working_value($field);
        my $value = $ctx->{record}->can('info_value')
          ? $ctx->{record}->info_value($field)
          : $ctx->{record}->value($field);
        $individual->{info}{$field} = $value;

        my $meta = $ctx->{record}->field_meta($field);
        if (
            !ref($value)
            && ref($meta) eq 'HASH'
            && exists $meta->{'Field Label'}
          )
        {
            $individual->{info}{objects}{ $field . '_obj' } = {
                value => $value,
                map { $_ => $meta->{$_} } @REDCAP_META_FIELDS,
            };
        }
    }

    if ( exists $rule->{target}{ageRange} ) {
        my $value = _resolve_value( $rule->{target}{ageRange}, undef, $ctx );
        my $age = _map_age($value);
        $individual->{info}{ageRange} = $age->{ageRange}
          if ref($age) eq 'HASH' && exists $age->{ageRange};
    }

    $individual->{info}{convertPheno} = $ctx->{self}{convertPheno}
      if !$ctx->{self}{test} && defined $ctx->{self}{convertPheno};

    my $mapping = $ctx->{mapping};
    $individual->{info}{project} = {
        id       => $mapping->{project}{id},
        source   => $mapping->{_compiled}{sourceProfile},
        ontology => $mapping->{defaults}{ontology},
        version  => $mapping->{project}{version},
    };
    $individual->{info}{project}{description} = $mapping->{project}{description}
      if defined $mapping->{project}{description};

    _add_source_provenance( $individual->{info}, $ctx )
      if _source_info_enabled( $ctx->{self} );

    return 1;
}

sub _map_procedures {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'interventionsOrProcedures' ) } ) {
            my $field  = $rule->{source}{field};
            my $target = $rule->{target};
            my $code = _map_term( $target->{procedureCode}, $field, $item_ctx,
                target => 'interventionsOrProcedures.procedureCode' );
            next unless defined $code;

            my $procedure = {
                procedureCode => $code,
                ageAtProcedure => exists $target->{ageAtProcedure}
                ? _map_age(
                    _resolve_value(
                        $target->{ageAtProcedure}, $field, $item_ctx
                    )
                  )
                : _clone( $DEFAULT->{age} ),
                bodySite => exists $target->{bodySite}
                ? _map_term( $target->{bodySite}, $field, $item_ctx, target => 'interventionsOrProcedures.bodySite' )
                : _clone( $DEFAULT->{ontology_term} ),
                dateOfProcedure => _mapped_date(
                    $target->{dateOfProcedure}, $field, $item_ctx
                ),
            };
            $procedure->{_info} = $field
              if _source_info_enabled( $item_ctx->{self} );
            _add_visit( $procedure, $item_ctx );
            _append_event( $individual, 'interventionsOrProcedures', $procedure, $item_ctx );
        }
    }
    return 1;
}

sub _map_measurements {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'measurements' ) } ) {
            my $measure = _map_measure_rule( $rule, $item_ctx );
            _append_event( $individual, 'measurements', $measure, $item_ctx );
        }
    }
    return 1;
}

sub _map_measure_rule {
    my ( $rule, $ctx, $path ) = @_;
    $path //= 'measurements';
    return unless _source_matches( $rule->{source}, $ctx->{record} );
    my $embedded = $path eq 'info.phenopacket.biosamples.measurements';
    my $value_path = $embedded ? "$path.value" : "$path.measurementValue";
    my $field  = $rule->{source}{field};
    my $target = $rule->{target};
    my $value  = $ctx->{record}->working_value($field);
    my $field_note = $ctx->{record}->field_note($field);

    if ( defined $value && $value =~ / \- / ) {
        ( $value, $field_note ) = split / \- /, $value, 2;
    }

    my $quantity_rule = $target->{measurementValue}{quantity};
    my $unit = _map_term(
        $quantity_rule->{unit},
        $field,
        $ctx,
        target => "$value_path.quantity.unit",
        field_note => $field_note,
    );
    my $mapped_value = exists $quantity_rule->{value}
      ? _resolve_value( $quantity_rule->{value}, $field, $ctx )
      : $value;
    my $rule_value = $quantity_rule->{value} || {};
    my $source = exists $rule_value->{literal} ? 'Mapping constant' : $rule_value->{sourceField} // $field;

    my $reference_range = _reference_range(
        $quantity_rule->{referenceRange}, $unit, $field, $ctx
    );

    my $measure = {
        assayCode => _map_term( $target->{assayCode}, $field, $ctx,
            target => $embedded ? "$path.assay" : "$path.assayCode" ),
        date      => $DEFAULT->{date},
        measurementValue => {
            quantity => {
                unit           => $unit,
                value          => quantity_value( $mapped_value, $source ),
                referenceRange => $reference_range,
            },
        },
    };
    return unless defined $measure->{assayCode};
    if ( my $report = $ctx->{self}{_report} ) {
        my $result = $measure->{measurementValue}{quantity}{value};
        my $destination = "$value_path.quantity.value";
        if ( defined $mapped_value && defined $result && $mapped_value ne $result ) {
            $report->pair( 'field', $source, $destination, $mapped_value, $result,
                'transformed', 'Numeric format changed' );
        }
        else {
            $report->copied( $source, $destination, $mapped_value, $result );
        }
        my $date_path = $embedded ? "$path.timeObserved.timestamp" : "$path.date";
        $report->pair( 'field', $field, $date_path, undef,
            $embedded ? $measure->{date} . 'T00:00:00Z' : $measure->{date},
            'defaulted', 'Measurement rule uses the default date' );
    }

    if ( exists $target->{procedure} ) {
        $measure->{procedure} = {
            procedureCode => _map_term(
                $target->{procedure}{procedureCode}, $field, $ctx,
                target => $embedded ? undef : "$path.procedure.procedureCode"
            ),
        };
    }

    if ( $ctx->{mapping}{_compiled}{recordProfile} eq 'redcap' ) {
        my $meta = $ctx->{record}->field_meta($field) || {};
        $measure->{notes} = join ' /// ', $field,
          map { qq/$_=$meta->{$_}/ } @REDCAP_META_FIELDS;
    }

    _add_visit( $measure, $ctx );
    return $measure;
}

sub _reference_range {
    my ( $rule, $unit, $field, $ctx ) = @_;
    return _clone( $DEFAULT->{referenceRange} ) unless ref($rule) eq 'HASH';

    if ( ( $rule->{from} || q{} ) eq 'redcapDictionary' ) {
        return map_reference_range(
            {
                unit        => $unit,
                redcap_dict => $ctx->{self}{data_redcap_dict},
                field       => $field,
                source      => 'redcap',
            }
        );
    }

    return map_reference_range_csv(
        $unit,
        { low => $rule->{low}, high => $rule->{high} },
    );
}

sub _map_phenotypic_features {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'phenotypicFeatures' ) } ) {
            my $field = $rule->{source}{field};
            my $raw = $item_ctx->{record}->working_value($field);
            unless ( defined $raw && $raw ne q{} ) {
                _append_event( $individual, 'phenotypicFeatures', undef, $item_ctx );
                next;
            }

            my $flag = as_number( $raw, $field );
            my $feature = {
                excluded_ori => $flag // $raw,
                excluded => defined $flag && $flag == 0 ? JSON::XS::true : JSON::XS::false,
                featureType => _map_term(
                    $rule->{target}{featureType},
                    $field,
                    $item_ctx,
                    target => 'phenotypicFeatures.featureType',
                ),
            };
            next unless defined $feature->{featureType};

            if ( $item_ctx->{mapping}{_compiled}{recordProfile} eq 'redcap' ) {
                ( my $dictionary_field = $field ) =~ s/___\w+\z//;
                my $meta =
                  $item_ctx->{record}->field_meta($dictionary_field) || {};
                $feature->{notes} = join ' /// ', $dictionary_field,
                  map { qq/$_=$meta->{$_}/ } @REDCAP_META_FIELDS;
            }

            _add_visit( $feature, $item_ctx );
            _append_event( $individual, 'phenotypicFeatures', $feature, $item_ctx );
        }
    }
    return 1;
}

sub _map_treatments {
    my ( $individual, $rules, $ctx ) = @_;
    for my $rule ( @{ $rules || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, 'treatments' ) } ) {
            my $field  = $rule->{source}{field};
            my $target = $rule->{target};
            my $code = _map_term( $target->{treatmentCode}, $field, $item_ctx, target => 'treatments.treatmentCode' );
            next unless defined $code;

            my $treatment = {
                treatmentCode => $code,
                ageAtOnset => exists $target->{ageAtOnset}
                ? _map_age(
                    _resolve_value( $target->{ageAtOnset}, $field, $item_ctx )
                  )
                : _clone( $DEFAULT->{age} ),
            };

            $treatment->{routeOfAdministration} = _map_term(
                $target->{routeOfAdministration}, $field, $item_ctx, target => 'treatments.routeOfAdministration'
              )
              if exists $target->{routeOfAdministration};

            $treatment->{cumulativeDose} = _map_quantity(
                $target->{cumulativeDose}, $field, $item_ctx, 0
              )
              if exists $target->{cumulativeDose};

            if ( exists $target->{doseIntervals} ) {
                my $quantity = _map_quantity(
                    $target->{doseIntervals}{quantity}, $field, $item_ctx, 1
                );
                $treatment->{doseIntervals} = [
                    {
                        interval          => _clone( $DEFAULT->{interval} ),
                        quantity          => $quantity,
                        scheduleFrequency => _clone( $DEFAULT->{ontology_term} ),
                    }
                ];
            }

            if ( _source_info_enabled( $item_ctx->{self} ) ) {
                $treatment->{_info} = {
                    field => $field,
                    value => $item_ctx->{record}->value($field),
                    drug_name => $code->{label},
                    route => exists $treatment->{routeOfAdministration}
                    ? $treatment->{routeOfAdministration}{label}
                    : undef,
                };
            }

            _add_visit( $treatment, $item_ctx );
            _append_event( $individual, 'treatments', $treatment, $item_ctx );
        }
    }
    return 1;
}

sub _map_quantity {
    my ( $rule, $field, $ctx, $with_range ) = @_;
    my $value = exists $rule->{value}
      ? _resolve_value( $rule->{value}, $field, $ctx )
      : $ctx->{record}->value($field);
    my $source = ( $rule->{value} || {} )->{sourceField} // $field;
    $value = as_number( $value, $source ) // $DEFAULT->{value};

    my $unit = _map_term( $rule->{unit}, $field, $ctx,
        target => $with_range ? 'treatments.doseIntervals.quantity.unit' : 'treatments.cumulativeDose.unit' );
    my $quantity = { value => $value, unit => $unit };
    $quantity->{referenceRange} = _clone( $DEFAULT->{referenceRange} )
      if $with_range;
    return $quantity;
}

sub _map_biosamples {
    my ( $self, $record, $mapping, $individual_id, $augment ) = @_;
    my $config = $mapping->{beacon}{biosamples};
    return [] unless ref($config) eq 'HASH';

    my $ctx = {
        self          => $self,
        mapping       => $mapping,
        record        => $record,
        individual_id => $individual_id,
    };
    my @biosamples;
    my $audit = $self->{_report};
    my $report = !$augment && $audit;
    my $target_entity = $augment ? undef : 'biosamples';
    my $sample_path = $audit ? $audit->sample_target : 'biosamples';
    my $measurements = "$sample_path.measurements";

    for my $rule ( @{ $config->{mappings} || [] } ) {
        for my $item_ctx ( @{ _matching_contexts( $rule->{source}, $ctx, $target_entity ) } ) {
            my $field  = $rule->{source}{field};
            my $target = $rule->{target};
            my $id = _resolve_value( $target->{id}, $field, $item_ctx );
            unless ( _has_value($id) ) {
                $report->records( $field, 'biosamples', 1, 0, skipped => 1, note => 'Missing sample ID' )
                  if $report;
                next;
            }

            my $biosample = {
                id              => "$id",
                biosampleStatus => _map_term(
                    $target->{biosampleStatus}, $field, $item_ctx, target => $audit && $audit->sample_target('biosampleStatus')
                ),
                sampleOriginType => _map_term(
                    $target->{sampleOriginType}, $field, $item_ctx, target => $audit && $audit->sample_target('sampleOriginType')
                ),
            };
            $biosample->{individualId} = exists $target->{individualId}
              ? _resolve_value( $target->{individualId}, $field, $item_ctx )
              : $individual_id;

            for my $property (qw(collectionDate notes)) {
                next unless exists $target->{$property};
                my $value = _resolve_value(
                    $target->{$property},
                    $field,
                    $item_ctx,
                );
                next unless defined $value;
                $biosample->{$property} = $property eq 'collectionDate'
                  ? convert_date_to_iso8601($value)
                  : $value;
            }

            for my $property (qw(sampleOriginDetail)) {
                $biosample->{$property} = _map_term(
                    $target->{$property}, $field, $item_ctx, target => $audit && $audit->sample_target($property)
                  )
                  if exists $target->{$property};
            }

            if ( exists $target->{obtentionProcedure} ) {
                $biosample->{obtentionProcedure} = {
                    procedureCode => _map_term(
                        $target->{obtentionProcedure}{procedureCode},
                        $field,
                        $item_ctx,
                        target => $sample_path eq 'biosamples' ? 'biosamples.obtentionProcedure.procedureCode' : undef,
                    ),
                };
            }

            for my $measure_rule ( @{ $target->{measurements} || [] } ) {
                for my $measure_ctx (
                    @{ _matching_contexts( $measure_rule->{source}, $item_ctx, $measurements ) }
                  )
                {
                    my $measure = _map_measure_rule( $measure_rule, $measure_ctx, $measurements );
                    _append_event( $biosample, 'measurements', $measure, $measure_ctx, $measurements );
                }
            }

            if ( exists $target->{info} ) {
                for my $info_field ( @{ $target->{info}{sourceFields} } ) {
                    my $item_record = $item_ctx->{record};
                    $biosample->{info}{$info_field} = $item_record->can('info_value')
                      ? $item_record->info_value($info_field)
                      : $item_record->value($info_field)
                      if defined $item_record->raw_value($info_field);
                }
            }

            if ( _source_info_enabled($self) ) {
                $biosample->{info} ||= {};
                _add_source_provenance( $biosample->{info}, $item_ctx );
            }
            $biosample->{info}{convertPheno} = $self->{convertPheno}
              if !$self->{test} && defined $self->{convertPheno};

            push @biosamples, $biosample;
            if ($report) {
                my $linked_id = $biosample->{individualId};
                $report->records( $field, 'biosamples', 1, 1 );
                $report->pair( 'relationship', 'individuals.id', 'biosamples.individualId', $individual_id, $linked_id,
                    !defined $linked_id ? ('missing', 'No individual ID')
                  : $linked_id eq $individual_id ? ('linked', 'Sample belongs to the mapped individual')
                  : ('mismatch', 'Sample refers to a different individual') );
            }
        }
    }

    return \@biosamples;
}

sub _map_term {
    my ( $rule, $source_field, $ctx, %arg ) = @_;
    return unless ref($rule) eq 'HASH';
    my $source_value = $ctx->{record}->raw_value($source_field);
    my $source_label = $ctx->{record}->value($source_field);
    my $ontology = $rule->{ontology} || $ctx->{mapping}{defaults}{ontology};
    if ( exists $rule->{term} ) {
        my $term = _clone( $rule->{term} );
        record_term_audit(
            {
                self              => $ctx->{self},
                source_field      => $source_field,
                report_target     => $arg{target},
                source_value      => $source_value,
                source_label      => $source_label,
                ontology          => $ontology,
                term              => $term,
                match_status      => 'configured',
                match_source      => 'mapping',
                lookup_resolution => 'direct_term',
                fallback_action   => 'none',
            }
        );
        return $term;
    }

    my $query_rule = $rule->{query};
    my $query = $source_label;
    if ( ref($query_rule) eq 'HASH' ) {
        if ( exists $query_rule->{literal} ) {
            $query = $query_rule->{literal};
        }
        elsif ( ( $query_rule->{from} // q{} ) eq 'field' ) {
            $query = $source_field;
        }
        elsif ( ( $query_rule->{from} // q{} ) eq 'fieldNote' ) {
            $query = exists $arg{field_note}
              ? $arg{field_note}
              : $ctx->{record}->field_note($source_field);
        }
    }

    my $direct_key;
    if ( ref( $rule->{terms} ) eq 'HASH' ) {
        my %seen;
        for my $candidate ( $query, $source_label, $source_value ) {
            next if !defined $candidate || ref($candidate) || $seen{$candidate}++;
            if ( exists $rule->{terms}{$candidate} ) {
                $direct_key = $candidate;
                last;
            }
        }
    }
    if ( defined $direct_key ) {
        my $term = _clone( $rule->{terms}{$direct_key} );
        record_term_audit(
            {
                self              => $ctx->{self},
                source_field      => $source_field,
                report_target     => $arg{target},
                source_value      => $source_value,
                source_label      => $source_label,
                ontology          => $ontology,
                term              => $term,
                match_status      => 'configured',
                match_source      => 'mapping',
                lookup_resolution => 'direct_term',
                fallback_action   => 'none',
            }
        );
        return $term;
    }

    unless ( ref($query_rule) eq 'HASH' && defined $query && !ref($query) ) {
        my $term = _clone( $DEFAULT->{ontology_term} );
        record_term_audit(
            {
                self              => $ctx->{self},
                source_field      => $source_field,
                report_target     => $arg{target},
                source_value      => $source_value,
                source_label      => $source_label,
                ontology          => $ontology,
                term              => $term,
                match_status      => 'not_found',
                match_source      => 'fallback_na',
                lookup_resolution => 'fallback_na',
                fallback_action   => 'na',
            }
        );
        return $term;
    }

    my $column = $query_rule->{column} // 'label';
    my $aliases = $query_rule->{aliases} || {};
    if ( exists $aliases->{$query} ) {
        $query = $aliases->{$query};
    }
    elsif ( $column eq 'id' && ( $query_rule->{from} // q{} ) eq 'value' ) {
        # A REDCap choice can display a label even when its stored value
        # is the code. Keep baseline propagation, but skip label decoding.
        my $code = $ctx->{record}->working_value($source_field);
        $query = $aliases->{$code} // $code;
    }

    return map_ontology_term(
        {
            query    => $query,
            column   => $column,
            ontology => $ontology,
            self     => $ctx->{self},
            source_field => $source_field,
            report_target => $arg{target},
            source_value => $source_value,
            source_label => $source_label,
        }
    );
}

sub _resolve_value {
    my ( $rule, $source_field, $ctx ) = @_;
    return unless ref($rule) eq 'HASH';
    return $rule->{literal} if exists $rule->{literal};
    return $ctx->{record}->value( $rule->{sourceField} )
      if exists $rule->{sourceField};
    return $ctx->{individual_id}
      if ( $rule->{from} || q{} ) eq 'individualId';
    return $ctx->{record}->value($source_field);
}

sub _source_matches {
    my ( $source, $record ) = @_;
    my $field = $source->{field};
    my $working = $record->working_value($field);
    return 0 unless defined $working;

    my $when = $source->{when};
    return 1 unless ref($when) eq 'HASH';
    my $value = $record->value($field);
    return 0 if $when->{nonEmpty} && !_has_value($value);
    return 0
      if exists $when->{values}
      && !_value_in( $value, $when->{values} );
    return 0
      if exists $when->{notValues}
      && _value_in( $value, $when->{notValues} );
    return 1;
}

sub _matching_contexts {
    my ( $source, $ctx, $target ) = @_;
    my $record = $ctx->{record};
    my $views = blessed($record) && $record->can('views_for')
      ? $record->views_for( $source->{field} )
      : [$record];

    my $report = $target && $ctx->{self}{_report};
    my $field = $source->{field};
    my @contexts;
    for my $view ( @{$views} ) {
        if ( _source_matches( $source, $view ) ) {
            push @contexts, { %{$ctx}, record => $view, source_column => $field };
        }
        elsif ($report) {
            my $missing = !defined $view->working_value($field);
            $report->records( $field, $target, 1, 0,
                ($missing ? 'skipped' : 'excluded') => 1,
                note => $missing ? 'No source value' : 'Mapping condition not met' );
        }
    }
    return \@contexts;
}

sub _append_event {
    my ( $parent, $key, $item, $ctx, $target ) = @_;
    push @{ $parent->{$key} }, $item if defined $item;
    my $report = $ctx->{self}{_report} or return;
    $target //= $key;
    my $field = $ctx->{source_column};
    $report->records( $field, $target, 1, defined $item ? 1 : 0,
        skipped => defined $item ? 0 : 1, note => defined $item ? undef : 'No usable value' );
    return unless defined $item;
    if (my $visit = $ctx->{mapping}{records}{visitId}) {
        my $column = $visit->{sourceField};
        $report->pair( 'relationship', $column, "$target._visit.occurrence_id",
            $ctx->{record}->value($column), ($item->{_visit} || {})->{occurrence_id},
            defined( ($item->{_visit} || {})->{occurrence_id} )
              ? ('linked', 'Visit ID assigned from the individual and visit')
              : ('missing', 'No visit value') );
    }
}

sub _add_source_provenance {
    my ( $info, $ctx ) = @_;
    my $mapping = $ctx->{mapping};
    my $record = $ctx->{record};
    my $record_profile = $mapping->{_compiled}{recordProfile};
    my $source_profile = $mapping->{_compiled}{sourceProfile};

    if ( $record_profile eq 'redcap' ) {
        $info->{REDCap_columns} = $record->columns_snapshot;
    }
    elsif ( $source_profile eq 'csv' ) {
        $info->{CSV_columns} = $record->columns_snapshot;
    }

    if (
        $source_profile eq 'cdisc-odm'
        && blessed($record)
        && $record->can('odm_provenance')
        && (
            $record_profile ne 'redcap'
            || ( $record->can('has_repeated_fields')
                && $record->has_repeated_fields )
        )
      )
    {
        $info->{CDISC_ODM} = $record->odm_provenance;
    }
    return 1;
}

sub _value_in {
    my ( $value, $values ) = @_;
    return 0 unless defined $value;
    return scalar grep { defined $_ && "$value" eq "$_" } @{$values};
}

sub _map_age {
    my ($value) = @_;
    return _clone( $DEFAULT->{age} ) unless _has_value($value);
    return map_age_range($value);
}

sub _mapped_date {
    my ( $rule, $field, $ctx ) = @_;
    return $DEFAULT->{date} unless ref($rule) eq 'HASH';
    my $value = _resolve_value( $rule, $field, $ctx );
    return $DEFAULT->{date} unless _has_value($value);
    return convert_date_to_iso8601($value);
}

sub _add_visit {
    my ( $item, $ctx ) = @_;
    my $visit = $ctx->{mapping}{records}{visitId} or return 1;
    my $value = $ctx->{record}->value( $visit->{sourceField} );
    return 1 unless defined $value;

    $item->{_visit}{id} = "$value";
    my $composite = join '.', grep { length } $ctx->{individual_id}, $value;
    $item->{_visit}{composite} = $composite;
    $item->{_visit}{occurrence_id} = allocate_surrogate_integer(
        $ctx->{self},
        'bff_visit_occurrence_id',
        $composite,
    );
    return 1;
}

sub _context_requests_entity {
    my ( $context, $entity ) = @_;
    return scalar grep { $_ eq $entity } @{ $context->entities };
}

sub _source_info_enabled {
    my ($self) = @_;
    return !exists $self->{source_info} || $self->{source_info};
}

sub _has_value {
    my ($value) = @_;
    return defined $value && !ref($value) && length "$value";
}

sub _clone {
    my ($value) = @_;
    return ref($value) ? dclone($value) : $value;
}

1;
