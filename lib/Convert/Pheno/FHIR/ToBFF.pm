package Convert::Pheno::FHIR::ToBFF;

use strict;
use warnings;

use Exporter 'import';
use JSON::PP ();
use Scalar::Util qw(refaddr);
use Convert::Pheno::Utils::Scalar qw(decimal_number);
use Storable qw(dclone);

use Convert::Pheno::BFF::Biosample qw(biosample_to_phenopacket);
use Convert::Pheno::Context;
use Convert::Pheno::FHIR::Util qw(
  canonical_reference
  codeable_concept_to_term
  is_specimen_observation
  mapped_resource_type
  quantity_unit_to_term
  resolve_reference
  source_term
);
use Convert::Pheno::FHIR::Profile::MCode qw(
  condition_stage
  detected_profile_metadata
);
use Convert::Pheno::Mapping::Shared qw(get_age_from_date_and_birthday);
use Convert::Pheno::Model::Bundle;
use Convert::Pheno::Utils::Default qw(get_defaults);

our @EXPORT_OK = qw(run_fhir_to_bundle);

my $DEFAULT = get_defaults();
my %SPECIMEN_STATUS_DISPLAY = (
    available          => 'Available',
    unavailable        => 'Unavailable',
    unsatisfactory     => 'Unsatisfactory',
    'entered-in-error' => 'Entered in Error',
);

sub run_fhir_to_bundle {
    my ( $self, $record, $context ) = @_;

    $context ||= Convert::Pheno::Context->from_self(
        $self,
        {
            source_format => 'fhir',
            target_format => 'beacon',
            entities      => $self->{entities} || ['individuals'],
        }
    );

    die "Normalized FHIR input must contain a patient-scoped object\n"
      unless ref($record) eq 'HASH';
    die "Normalized FHIR input is missing its Patient resource\n"
      unless ref( $record->{patient} ) eq 'HASH'
      && ( $record->{patient}{resourceType} || q{} ) eq 'Patient';

    my $bundle = Convert::Pheno::Model::Bundle->new(
        {
            context  => $context,
            entities => $context->entities,
        }
    );

    my $patient    = $record->{patient};
    my $resources  = $record->{resources} || [];
    my $index      = $record->{resourceIndex} || {};
    my $report     = $self->{_report} && $self->{_report}->for_entity('individuals');
    my $sample_path = $self->{_report} && $self->{_report}->sample_target;
    my $individual = _map_patient( $patient, $record->{id}, $report );

    my ( @specimens, @specimen_observations );
    for my $resource ( @{$resources} ) {
        next unless ref($resource) eq 'HASH';
        my $type = $resource->{resourceType} || q{};

        if ( $type eq 'Condition' ) {
            my $event = _map_condition( $resource, $patient, $index, $report );
            _push_event( $individual, 'diseases', $event, $report, $type, $record->{id} );
            next;
        }

        if ( $type eq 'Observation' ) {
            if ( is_specimen_observation($resource) )
            {
                push @specimen_observations, $resource;
                next;
            }

            my $feature = _map_hpo_observation( $resource, $patient, $report );
            if ($feature) {
                _push_event( $individual, 'phenotypicFeatures', $feature, $report, $type, $record->{id} );
            }
            else {
                my $measurements = _map_observation_measurements( $resource, $report, 'measurements' );
                for my $item (@$measurements) {
                    push @{ $individual->{measurements} }, $item;
                    $report->person_link( 'Observation patient ID', 'individuals.id',
                        $record->{id}, $individual->{id} ) if $report;
                }
            }
            next;
        }

        if ( $type eq 'Procedure' ) {
            my $event = _map_procedure( $resource, $report );
            _push_event( $individual, 'interventionsOrProcedures', $event, $report, $type, $record->{id} );
            next;
        }

        if ( $type eq 'MedicationRequest'
            || $type eq 'MedicationAdministration'
            || $type eq 'MedicationStatement' )
        {
            my $event = _map_medication( $resource, $index, $patient, $report );
            _push_event( $individual, 'treatments', $event, $report, $type, $record->{id} );
            next;
        }

        push @specimens, $resource if $type eq 'Specimen';
        $report->records( 'Other patient resources', 'No event mapping', 1, 0,
            excluded => 1, note => ($self->{source_info} // 1) ? 'Retained in source fields only' : 'Source fields disabled' )
          if $report && !mapped_resource_type($type);
    }

    my $matched = 0;
    my @biosamples = grep { defined } map {
        _map_specimen(
            $self,
            $_,
            $individual->{id},
            \@specimen_observations,
            $index,
            $sample_path,
            \$matched,
        )
    } @specimens;
    if ( $sample_path ) {
        my $audit = $self->{_report};
        $audit->records( 'Specimen', $sample_path, scalar @specimens, scalar @biosamples,
            skipped => @specimens - @biosamples, note => @specimens > @biosamples ? 'Missing Specimen ID' : undef );
        my $unmatched = @specimen_observations - $matched;
        $audit->records( 'Observation (specimen)', "$sample_path.measurements", $unmatched, 0,
            skipped => $unmatched, note => 'No matching specimen for this patient' ) if $unmatched;
    }

    # The primary BFF view contains individuals only. Preserve a semantic
    # Phenopackets biosample representation so the fhir2pxf pipeline does not
    # lose specimens when the first-class Beacon biosamples collection is not
    # carried between pipeline stages.
    if (@biosamples) {
        $individual->{info}{phenopacket}{biosamples} = [
            map { biosample_to_phenopacket($_) } @biosamples
        ];
    }

    if ( $self->{source_info} // 1 ) {
        my @unmapped_types = _unmapped_resource_types($resources);
        $individual->{info}{fhir} = {
            version   => 'R4',
            patient   => dclone($patient),
            resources => dclone($resources),
            bundles   => dclone( $record->{bundleMetadata} || [] ),
        };
        $individual->{info}{fhir}{unmappedResourceTypes} = \@unmapped_types
          if @unmapped_types;
        my $mcode = detected_profile_metadata(
            @{ $record->{bundleMetadata} || [] },
            $patient,
            @{$resources},
        );
        $individual->{info}{fhir}{profiles}{mcode} = $mcode if $mcode;
    }

    unless ( $self->{test} ) {
        $individual->{info}{convertPheno} = $self->{convertPheno}
          if defined $self->{convertPheno};
    }

    $bundle->add_entity( individuals => $individual );
    if ( _context_requests_entity( $context, 'biosamples' ) ) {
        $bundle->add_entity( biosamples => $_ ) for @biosamples;
    }

    return $bundle;
}

sub _map_patient {
    my ( $patient, $fallback_id, $report ) = @_;
    my $has_id = defined $patient->{id} && !ref( $patient->{id} ) && length $patient->{id};
    my $id = $has_id ? $patient->{id} : $fallback_id;
    die "FHIR Patient cannot be mapped without an identifier\n"
      unless defined $id && !ref($id) && length $id;

    my $gender = lc( $patient->{gender} // 'unknown' );
    $gender = 'unknown' unless exists $DEFAULT->{sex}{$gender};
    my $individual = {
        id  => $id,
        sex => dclone( $DEFAULT->{sex}{$gender} ),
    };

    if ( defined $patient->{birthDate} && !ref( $patient->{birthDate} ) ) {
        my $date_of_birth = $patient->{birthDate};
        $date_of_birth .= 'T00:00:00Z'
          if $date_of_birth =~ /^\d{4}-\d{2}-\d{2}\z/;
        $individual->{info}{phenopacket}{dateOfBirth} = $date_of_birth;
    }

    my $vital_status = _map_vital_status($patient);
    $individual->{info}{phenopacket}{vitalStatus} = $vital_status
      if $vital_status;

    my $ethnicity = _patient_ethnicity($patient);
    $individual->{ethnicity} = $ethnicity if $ethnicity;

    my $origin = _patient_geographic_origin($patient);
    $individual->{geographicOrigin} = $origin if $origin;

    if ( $report ) {
        $report->records( 'Patient', 'individuals', 1, 1 );
        $report->copied( $has_id ? 'Patient.id' : 'Patient.identifier.value',
            'id', $fallback_id, $individual->{id} );
        $report->pair( 'field', 'Patient.gender', 'sex', $patient->{gender}, $individual->{sex},
            defined $patient->{gender} && exists $DEFAULT->{sex}{lc $patient->{gender}}
            ? ('transformed', 'Mapped to a Beacon sex term') : ('defaulted', 'No recognized gender; used unknown') );
        my $info = ( $individual->{info} || {} )->{phenopacket} || {};
        $report->date( 'Patient.birthDate', 'info.phenopacket.dateOfBirth',
            $patient->{birthDate}, $info->{dateOfBirth} );
        if ($vital_status) {
            my $field = $vital_status->{timeOfDeath} ? 'deceasedDateTime' : 'deceasedBoolean';
            $report->pair( 'field', "Patient.$field", 'info.phenopacket.vitalStatus.status',
                $patient->{$field}, $vital_status->{status}, 'transformed', 'Mapped to vital status' );
        }
    }
    return $individual;
}

sub _boolean {
    my ( $value, $field ) = @_;
    # Accept JSON booleans and their 0/1 equivalents in the Perl API.
    # In particular, never interpret the text "false" as a positive finding.
    die "FHIR $field must be a boolean\n"
      unless JSON::PP::is_bool($value) || ( !ref($value) && $value =~ /\A[01]\z/ );
    return $value ? 1 : 0;
}

sub _map_vital_status {
    my ($patient) = @_;

    my $death = $patient->{deceasedDateTime};
    if ( defined $death ) {
        die "FHIR Patient cannot specify both deceasedBoolean and deceasedDateTime\n"
          if defined $patient->{deceasedBoolean};
        die "FHIR Patient.deceasedDateTime must be a date, partial date or timestamp with a time zone\n"
          unless _valid_death_date($death);
        return {
            status      => 'DECEASED',
            timeOfDeath => { timestamp => $death },
        };
    }

    if ( defined $patient->{deceasedBoolean} ) {
        return {
            status => _boolean($patient->{deceasedBoolean}, 'Patient.deceasedBoolean') ? 'DECEASED' : 'ALIVE',
        };
    }

    return;
}

sub _valid_death_date {
    my ($value) = @_;
    # FHIR allows partial dates, but a time requires a full date and zone.
    # Validate without inventing missing components in the output.
    return 0 if ref($value) || $value =~ /\A0000/;
    return 0 unless $value =~ m{
        \A [0-9]{4} (?:
            (?: -[0-9]{2} ){0,2}
          | -[0-9]{2}-[0-9]{2} T[0-9]{2}:[0-9]{2}:[0-9]{2} (?:\.[0-9]+)?
            (?: Z | [+-](?:(?:0[0-9]|1[0-3]):[0-5][0-9]|14:00) )
        ) \z
    }x;
    require DateTime::Format::ISO8601;
    return eval { DateTime::Format::ISO8601->parse_datetime($value); 1 };
}

sub _patient_ethnicity {
    my ($patient) = @_;

    for my $extension ( @{ $patient->{extension} || [] } ) {
        next unless ref($extension) eq 'HASH';
        next unless ( $extension->{url} || q{} ) =~ /us-core-ethnicity\z/;

        my $label;
        for my $part ( @{ $extension->{extension} || [] } ) {
            next unless ref($part) eq 'HASH';
            $label = $part->{valueString}
              if ( $part->{url} || q{} ) eq 'text'
              && defined $part->{valueString};
        }

        for my $part ( @{ $extension->{extension} || [] } ) {
            next unless ref($part) eq 'HASH';
            next unless ref( $part->{valueCoding} ) eq 'HASH';
            my $term = codeable_concept_to_term(
                {
                    coding => [ $part->{valueCoding} ],
                    text   => $label,
                },
                'Ethnicity',
            );
            return $term if $term;
        }

        return source_term( 'Ethnicity', $label, $label )
          if defined $label && length $label;
    }

    return;
}

sub _patient_geographic_origin {
    my ($patient) = @_;

    for my $extension ( @{ $patient->{extension} || [] } ) {
        next unless ref($extension) eq 'HASH';
        next unless ( $extension->{url} || q{} ) =~ /patient-birthPlace\z/;
        next unless ref( $extension->{valueAddress} ) eq 'HASH';

        my $address = $extension->{valueAddress};
        my $country = $address->{country};
        if ( defined $country && !ref($country) && length $country ) {
            my $code = uc $country;
            return $code =~ /^[A-Z]{2,3}\z/
              ? { id => "ISO3166-1:$code", label => $country }
              : source_term( 'BirthPlace', $country, $country );
        }

        my $label = join ', ', grep { defined && length }
          map { $address->{$_} } qw(city state);
        return source_term( 'BirthPlace', $label, $label ) if length $label;
    }

    return;
}

sub _map_condition {
    my ( $condition, $patient, $resource_index, $report ) = @_;
    my $selected;
    my $code = codeable_concept_to_term( $condition->{code}, 'Condition', $report && \$selected );
    return unless $code;

    my $disease = { diseaseCode => $code };
    my $onset = _time_at_date(
        $condition->{onsetDateTime},
        $patient->{birthDate},
    );
    $disease->{ageOfOnset} = $onset if $onset;

    my $resolution = _time_at_date(
        $condition->{abatementDateTime},
        $patient->{birthDate},
    );
    $disease->{resolution} = $resolution if $resolution;

    my $verification = codeable_concept_to_term(
        $condition->{verificationStatus},
        'ConditionVerificationStatus',
    );
    if ( $verification && $verification->{id} =~ /:(?:refuted|entered-in-error)\z/i ) {
        $disease->{excluded} = JSON::PP::true();
    }

    # mCODE identifies the cancer stage through an explicit profile contract.
    # Generic FHIR Conditions remain unchanged because arbitrary stage content
    # cannot be interpreted safely without knowing the governing profile.
    my $stage = condition_stage( $condition, $resource_index );
    $disease->{stage} = $stage if $stage;
    if ($report) {
        _check_code( $report, 'Condition.code', 'diseases.diseaseCode', $selected, $code );
        $report->check( 'field', 'Condition.stage', 'diseases.stage',
            'transformed', 'Cancer stage from the mCODE summary or assessment' ) if $stage;
        $report->pair( 'field', 'Condition.verificationStatus', 'diseases.excluded',
            $verification, $disease->{excluded}, 'transformed', 'Refuted or entered in error' )
          if exists $disease->{excluded};
    }

    return $disease;
}

sub _map_hpo_observation {
    my ( $observation, $patient, $report ) = @_;
    return if defined $observation->{dataAbsentReason};
    my ( $field, $selected ) = ('code');
    my $feature_type = codeable_concept_to_term( $observation->{code}, 'Observation', $report && \$selected );

    if ( !$feature_type || $feature_type->{id} !~ /^HP:/ ) {
        $field = 'valueCodeableConcept';
        my $value = codeable_concept_to_term(
            $observation->{valueCodeableConcept},
            'ObservationValue',
            $report && \$selected,
        );
        $feature_type = $value if $value && $value->{id} =~ /^HP:/;
    }

    return unless $feature_type && $feature_type->{id} =~ /^HP:/;

    my $excluded = defined $observation->{valueBoolean}
      && !_boolean($observation->{valueBoolean}, 'Observation.valueBoolean');
    my $feature = {
        featureType => $feature_type,
        excluded    => $excluded ? JSON::PP::true() : JSON::PP::false(),
    };

    my $onset = _time_at_date(
        _observation_datetime($observation),
        $patient->{birthDate},
    );
    $feature->{onset} = $onset if $onset;
    if ($report) {
        _check_code( $report, "Observation.$field", 'phenotypicFeatures.featureType', $selected, $feature_type );
        $report->pair( 'field', 'Observation.valueBoolean', 'phenotypicFeatures.excluded',
            $observation->{valueBoolean}, $feature->{excluded}, 'transformed', 'False means the finding was absent' )
          if defined $observation->{valueBoolean};
    }

    return $feature;
}

sub _map_observation_measurements {
    my ( $observation, $report, $path ) = @_;
    my @measurements;

    my $measure = _map_measurement_part(
        $observation->{code},
        $observation,
        $observation,
        $report, $path, 'Observation',
    );
    push @measurements, $measure if $measure;

    my $components = $observation->{component} || [];
    for my $component ( @$components ) {
        next unless ref($component) eq 'HASH';
        my $component_measure = _map_measurement_part(
            $component->{code},
            $component,
            $observation,
            $report, $path, 'Observation.component',
        );
        push @measurements, $component_measure if $component_measure;
    }

    if ($report) {
        my $source = $path eq 'measurements' ? 'Observation' : 'Observation (specimen)';
        my $n = scalar @measurements;
        $report->records( $source, $path, 1, $n, skipped => $n ? 0 : 1,
            note => !$n ? 'No usable code or result' : $n > 1 ? 'One measurement per result' : undef );
        my $skipped = @$components - ( $n - ($measure ? 1 : 0) );
        $report->check( 'field', 'Observation.component', $path, 'unmapped',
            'Component has no usable code or result', $skipped ) if $skipped;
    }
    return \@measurements;
}

sub _map_measurement_part {
    my ( $codeable, $value_holder, $observation, $report, $path, $source ) = @_;
    my $selected;
    my $assay = codeable_concept_to_term( $codeable, 'Observation', $report && \$selected );
    return unless $assay;

    my $embedded = $path =~ /^info\./;
    my $target = $embedded ? "$path.value" : "$path.measurementValue";
    my $value = _measurement_value( $value_holder, $report, $source, $target );
    return unless $value;

    my $measure = {
        assayCode        => $assay,
        measurementValue => $value,
    };
    if (exists $value->{quantity} && ref($value_holder->{valueQuantity}) eq 'HASH') {
        my $operator = $value_holder->{valueQuantity}{comparator};
        if (defined $operator) {
            die "Unsupported FHIR Quantity.comparator. Use <, <=, >= or >.\n"
                unless $operator =~ /\A[<>]=?\z/;
            $measure->{_operator} = $operator;
            $report->check('field', "$source.valueQuantity.comparator", "$path.description",
                'transformed', 'Comparison in result description')
                if $report && $embedded;
            $report->copied("$source.valueQuantity.comparator", "$path._operator", $operator, $measure->{_operator})
                if $report && !$embedded;
        }
    }

    my $observed = _observation_datetime($observation);
    my $date = _date($observed);
    $measure->{date} = $date if $date;
    if ($report) {
        _check_code( $report, "$source.code", $embedded ? "$path.assay" : "$path.assayCode", $selected, $assay );
        $report->date( 'Observation time', "$path.date", $observed, $date ) unless $embedded;
    }

    my $procedure = codeable_concept_to_term( $observation->{method}, 'ObservationMethod', $report && \$selected );
    if ($procedure) {
        $measure->{procedure} = { procedureCode => $procedure };
        _check_code( $report, 'Observation.method', $embedded ? "$path.procedure.code" : "$path.procedure.procedureCode",
            $selected, $procedure ) if $report;
    }

    return $measure;
}

sub _measurement_value {
    my ( $holder, $report, $from, $to ) = @_;

    my $source = $holder->{valueQuantity};
    if ( ref($source) eq 'HASH'
        && defined( my $number = decimal_number($source->{value}, "$from.valueQuantity.value") ) ) {
        my $unit = quantity_unit_to_term($source)
          || dclone( $DEFAULT->{ontology_term} );
        my $quantity = {
            value => $number,
            unit  => $unit,
        };

        my $range = _measurement_reference_range( $holder, $unit );
        $quantity->{referenceRange} = $range if $range;
        if ($report) {
            $report->quantity( "$from.valueQuantity.value", "$to.quantity.value", $source->{value}, $quantity->{value} );
            my $unit_field = defined $source->{code} && $source->{code} =~ /\S/ ? 'code' : 'unit';
            if ( defined $source->{$unit_field} && $source->{$unit_field} =~ /\S/ ) {
                _check_code( $report, "$from.valueQuantity.$unit_field", "$to.quantity.unit", $source->{$unit_field}, $unit );
            }
            else {
                $report->pair( 'field', "$from.valueQuantity.unit", "$to.quantity.unit",
                    undef, $unit, 'defaulted', 'No measurement unit supplied' );
            }
        }
        return { quantity => $quantity };
    }

    my $selected;
    my $categorical = codeable_concept_to_term(
        $holder->{valueCodeableConcept},
        'ObservationValue',
        $report && \$selected,
    );
    _check_code( $report, "$from.valueCodeableConcept", $to, $selected, $categorical )
      if $categorical && $report;
    return $categorical if $categorical;

    for my $field (qw(valueInteger valueDecimal)) {
        my $number = decimal_number($holder->{$field}, "$from.$field");
        next unless defined $number;
        my $value = {
            quantity => {
                value => $number,
                unit  => dclone( $DEFAULT->{ontology_term} ),
            }
        };
        if ($report) {
            $report->quantity( "$from.$field", "$to.quantity.value", $holder->{$field}, $value->{quantity}{value} );
            $report->pair( 'field', "$from.$field", "$to.quantity.unit", undef, $value->{quantity}{unit},
                'defaulted', 'No measurement unit supplied' );
        }
        return $value;
    }

    if ( defined $holder->{valueBoolean} ) {
        my $label = _boolean($holder->{valueBoolean}, "$from.valueBoolean") ? 'true' : 'false';
        my $term = source_term( 'Boolean', $label, $label );
        $report->source_term( "$from.valueBoolean", $to, $holder->{valueBoolean}, $term, 1 ) if $report;
        return $term;
    }

    for my $field (qw(valueString valueCode valueDateTime valueDate)) {
        next unless defined $holder->{$field}
          && !ref( $holder->{$field} )
          && length $holder->{$field};
        my $term = source_term( 'ObservationValue', $holder->{$field}, $holder->{$field} );
        $report->source_term( "$from.$field", $to, $holder->{$field}, $term, 1 ) if $term && $report;
        return $term;
    }

    return;
}

sub _measurement_reference_range {
    my ( $observation, $fallback_unit ) = @_;

    for my $range ( @{ $observation->{referenceRange} || [] } ) {
        next unless ref($range) eq 'HASH';
        next unless ref( $range->{low} ) eq 'HASH'
          && ref( $range->{high} ) eq 'HASH';
        my $low  = decimal_number($range->{low}{value},  'Observation.referenceRange.low.value');
        my $high = decimal_number($range->{high}{value}, 'Observation.referenceRange.high.value');
        next unless defined $low && defined $high;

        my $unit = quantity_unit_to_term( $range->{low} )
          || quantity_unit_to_term( $range->{high} )
          || dclone($fallback_unit);
        return {
            low  => $low,
            high => $high,
            unit => $unit,
        };
    }

    return;
}

sub _map_procedure {
    my ( $resource, $report ) = @_;
    my $selected;
    my $code = codeable_concept_to_term( $resource->{code}, 'Procedure', $report && \$selected );
    return unless $code;

    my $procedure = { procedureCode => $code };
    my $performed = $resource->{performedDateTime};
    $performed = $resource->{performedPeriod}{start}
      if !defined $performed && ref( $resource->{performedPeriod} ) eq 'HASH';
    my $date = _date($performed);
    $procedure->{dateOfProcedure} = $date if $date;
    if ($report) {
        _check_code( $report, 'Procedure.code', 'interventionsOrProcedures.procedureCode', $selected, $code );
        $report->date( defined $resource->{performedDateTime} ? 'Procedure.performedDateTime' : 'Procedure.performedPeriod.start',
            'interventionsOrProcedures.dateOfProcedure', $performed, $date );
    }

    if ( ref( $resource->{bodySite} ) eq 'ARRAY'
        && @{ $resource->{bodySite} } )
    {
        my $body_site = codeable_concept_to_term(
            $resource->{bodySite}[0],
            'BodySite',
        );
        $procedure->{bodySite} = $body_site if $body_site;
    }

    return $procedure;
}

sub _map_medication {
    my ( $resource, $index, $patient, $report ) = @_;
    my ( $field, $selected ) = ('medicationCodeableConcept');
    my $code = codeable_concept_to_term(
        $resource->{medicationCodeableConcept},
        'Medication',
        $report && \$selected,
    );

    if ( !$code && ref( $resource->{medicationReference} ) eq 'HASH' ) {
        my $reference = $resource->{medicationReference}{reference};
        my $medication = _resolve_local_or_bundle_reference(
            $resource,
            $index,
            $reference,
        );
        $field = 'medicationReference';
        $code = codeable_concept_to_term( $medication->{code}, 'Medication', $report && \$selected )
          if $medication;
    }
    return unless $code;

    my $treatment = { treatmentCode => $code };
    _check_code( $report, "$resource->{resourceType}.$field", 'treatments.treatmentCode', $selected, $code ) if $report;
    my $dosage = _first_dosage($resource);
    if ($dosage) {
        my $route = codeable_concept_to_term(
            $dosage->{route},
            'RouteOfAdministration',
            $report && \$selected,
        );
        $treatment->{routeOfAdministration} = $route if $route;
        _check_code( $report, "$resource->{resourceType} dosage route", 'treatments.routeOfAdministration', $selected, $route )
          if $route && $report;
    }

    my $start = $resource->{authoredOn};
    $start = $resource->{effectiveDateTime}
      if !defined $start && defined $resource->{effectiveDateTime};
    $start = $resource->{effectivePeriod}{start}
      if !defined $start && ref( $resource->{effectivePeriod} ) eq 'HASH';
    my $age = _time_at_date( $start, $patient->{birthDate} );
    $treatment->{ageOfOnset} = $age if $age;

    return $treatment;
}

sub _first_dosage {
    my ($resource) = @_;

    return $resource->{dosage}
      if ref( $resource->{dosage} ) eq 'HASH';
    return $resource->{dosage}[0]
      if ref( $resource->{dosage} ) eq 'ARRAY'
      && @{ $resource->{dosage} }
      && ref( $resource->{dosage}[0] ) eq 'HASH';
    return $resource->{dosageInstruction}[0]
      if ref( $resource->{dosageInstruction} ) eq 'ARRAY'
      && @{ $resource->{dosageInstruction} }
      && ref( $resource->{dosageInstruction}[0] ) eq 'HASH';

    return;
}

sub _resolve_local_or_bundle_reference {
    my ( $owner, $index, $reference ) = @_;
    return unless defined $reference && !ref($reference);

    if ( $reference =~ /^#(.+)/ ) {
        my $id = $1;
        for my $contained ( @{ $owner->{contained} || [] } ) {
            next unless ref($contained) eq 'HASH';
            return $contained
              if defined $contained->{id} && $contained->{id} eq $id;
        }
        return;
    }

    return resolve_reference( $index, $reference );
}

sub _map_specimen {
    my ( $self, $specimen, $individual_id, $observations, $index, $path, $matched ) = @_;
    my $report = $path && $self->{_report};
    my $id = $specimen->{id};
    return unless defined $id && !ref($id) && length $id;

    my $status_code = lc( $specimen->{status} // 'unknown' );
    # Specimen.status is a required FHIR code: preserve that source identity
    # instead of inferring a cross-ontology term, but use its canonical display.
    my $status = source_term(
        'SpecimenStatus',
        $status_code,
        $SPECIMEN_STATUS_DISPLAY{$status_code} // $status_code,
    );
    my $selected;
    my $origin = codeable_concept_to_term( $specimen->{type}, 'SpecimenType', $report && \$selected )
      || dclone( $DEFAULT->{ontology_term} );

    my $biosample = {
        id               => $id,
        individualId     => $individual_id,
        biosampleStatus  => $status,
        sampleOriginType => $origin,
    };
    if ($report) {
        $report->copied( 'Specimen.id', "$path.id", $id, $biosample->{id} );
        $report->person_link( 'Specimen patient ID', "$path.individualId", $individual_id, $biosample->{individualId} );
        my $status_path = $report->sample_target('biosampleStatus');
        my $type_path = $report->sample_target('sampleOriginType');
        if ( defined $specimen->{status} ) {
            $report->source_term( 'Specimen.status', $status_path, $specimen->{status}, $status, 1 );
        }
        else {
            $report->pair( 'field', 'Specimen.status', $status_path, undef, $status, 'defaulted', 'No status supplied; used unknown' );
        }
        if ( defined $selected ) {
            _check_code( $report, 'Specimen.type', $type_path, $selected, $origin );
        }
        else {
            $report->pair( 'field', 'Specimen.type', $type_path, undef, $origin, 'defaulted', 'No specimen type supplied' );
        }
    }

    if ( ref( $specimen->{collection} ) eq 'HASH' ) {
        my $collection = $specimen->{collection};
        my $date = _date( $collection->{collectedDateTime} );
        $biosample->{collectionDate} = $date if $date;

        my $body_site = codeable_concept_to_term(
            $collection->{bodySite},
            'BodySite',
        );
        $biosample->{sampleOriginDetail} = $body_site if $body_site;

        my $method = codeable_concept_to_term( $collection->{method}, 'SpecimenCollectionMethod', $report && \$selected );
        if ($method) {
            $biosample->{obtentionProcedure} = { procedureCode => $method };
            _check_code( $report, 'Specimen.collection.method', $report->sample_target('obtentionProcedure.procedureCode'),
                $selected, $method ) if $report;
        }
    }

    my @notes = map { $_->{text} }
      grep { ref($_) eq 'HASH' && defined $_->{text} && !ref( $_->{text} ) }
      @{ $specimen->{note} || [] };
    $biosample->{notes} = join( "\n", @notes ) if @notes;

    my @measurements;
    my @source_observations;
    for my $observation ( @{$observations} ) {
        my $reference = $observation->{specimen}{reference};
        my $resolved  = resolve_reference( $index, $reference );
        my $matches = $resolved
          ? refaddr($resolved) == refaddr($specimen)
          : ( canonical_reference($reference) || q{} ) eq "Specimen/$id";
        next unless $matches;

        push @source_observations, $observation;
        ++$$matched if $report;
        push @measurements, @{ _map_observation_measurements( $observation, $report,
            $path ? "$path.measurements" : 'measurements' ) };
    }
    $biosample->{measurements} = \@measurements if @measurements;

    if ( $self->{source_info} // 1 ) {
        # FHIR Observation.specimen is the provenance for deciding that these
        # measurements belong to this biosample rather than to the individual.
        $biosample->{info}{fhir} = {
            version  => 'R4',
            specimen => dclone($specimen),
        };
        $biosample->{info}{fhir}{observations} = dclone(\@source_observations)
          if @source_observations;
    }

    return $biosample;
}

sub _observation_datetime {
    my ($observation) = @_;
    return $observation->{effectiveDateTime}
      if defined $observation->{effectiveDateTime};
    return $observation->{effectivePeriod}{start}
      if ref( $observation->{effectivePeriod} ) eq 'HASH'
      && defined $observation->{effectivePeriod}{start};
    return $observation->{issued} if defined $observation->{issued};
    return;
}

sub _time_at_date {
    my ( $timestamp, $birth_date ) = @_;
    return unless defined $timestamp && !ref($timestamp);

    my $date = _date($timestamp);
    return unless $date;

    if ( _date($birth_date) ) {
        my $duration = get_age_from_date_and_birthday(
            {
                date      => $date,
                birth_day => $birth_date,
            }
        );
        return { age => { iso8601duration => $duration } }
          if defined $duration && $duration =~ /^P\d+Y\z/;
    }

    return $timestamp =~ /^\d{4}-\d{2}-\d{2}T/
      ? $timestamp
      : $date . 'T00:00:00Z';
}

sub _date {
    my ($value) = @_;
    return unless defined $value && !ref($value);
    return $1 if $value =~ /^(\d{4}-\d{2}-\d{2})/;
    return;
}

sub _check_code {
    my ( $report, $source, $target, $selected, $term ) = @_;
    my $local = $term->{id} =~ /^FHIR:/;
    $report->source_term( $source, $target, $selected, $term, $local );
}

sub _push_event {
    my ( $individual, $field, $value, $report, $type, $patient_id ) = @_;
    push @{ $individual->{$field} }, $value if defined $value;
    return unless $report;
    $report->records( $type, $field, 1, $value ? 1 : 0, skipped => $value ? 0 : 1,
        note => $value ? undef : 'No usable code, text or referenced concept' );
    $report->person_link( "$type patient ID", 'individuals.id', $patient_id, $individual->{id} ) if $value;
}

sub _unmapped_resource_types {
    my ($resources) = @_;
    my %seen;
    return sort grep { !mapped_resource_type($_) && !$seen{$_}++ }
      map { ref($_) eq 'HASH' ? ( $_->{resourceType} || 'Unknown' ) : 'Unknown' }
      @{$resources};
}

sub _context_requests_entity {
    my ( $context, $entity ) = @_;
    return scalar grep { $_ eq $entity } @{ $context->entities };
}

1;
