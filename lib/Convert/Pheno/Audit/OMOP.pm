package Convert::Pheno::Audit::OMOP;

use strict;
use warnings;
use Exporter 'import';
use Convert::Pheno::OMOP::Definitions qw(omop_integer_id omop_calendar_date measurement_operator);
use Convert::Pheno::Utils::Default qw(get_defaults);

our @EXPORT_OK = qw(check_person check_event check_term check_source_value check_beacon_event
  check_beacon_term check_specimen count_beacon_events skip_beacon_events skip_ungrouped_row);
my $DEFAULT = get_defaults();

my %TABLE = (
    diseases                  => 'CONDITION_OCCURRENCE',
    exposures                 => 'OBSERVATION',
    phenotypicFeatures        => 'OBSERVATION',
    interventionsOrProcedures => 'PROCEDURE_OCCURRENCE',
    measurements              => 'MEASUREMENT',
    treatments                => 'DRUG_EXPOSURE',
);

# OBSERVATION rows can map to several destinations. Count them in the
# respective mappers, or against the individual if the whole group is skipped.
my %EVENT_TARGET = ( reverse(%TABLE), OBSERVATION => 'individuals' );

# Compare scalar copies. Stringifying a numeric hash slot in place can make
# JSON::XS write it as a string when the original row is kept in _info.
sub _same {
    my ( $left, $right ) = @_;
    return defined $left && defined $right && $left eq $right;
}

sub skip_ungrouped_row {
    my ( $report, $table, $duplicate ) = @_;
    my $samples = $table eq 'SPECIMEN';
    my $entity = $samples ? 'biosamples' : 'individuals';
    return unless $report->for_entity($entity);
    my $target = $samples || $table eq 'PERSON' ? $entity : $EVENT_TARGET{$table};
    return unless $target;
    my $reason = $duplicate ? 'Later PERSON row replaced the same person ID' : 'Missing or empty person ID';
    $report->records( $table, $target, 1, 0, skipped => 1, note => $reason );
    $report->check( 'relationship', "$table.person_id", $samples ? 'biosamples.individualId' : 'individuals.id',
        $duplicate ? 'duplicate' : 'missing', $reason );
}

sub count_beacon_events {
    my ( $report, $participant, $individual ) = @_;
    for my $table (keys %EVENT_TARGET) {
        next if $table eq 'OBSERVATION' || !$participant->{$table};
        my $field = $EVENT_TARGET{$table};
        my $input = scalar @{ $participant->{$table} };
        my $output = scalar @{ $individual->{$field} || [] };
        $report->records( $table, $field, $input, $output, skipped => $input - $output,
            note => $table eq 'MEASUREMENT' && $input > $output ? 'Skipped rows without a measurement concept ID' : undef );
    }
}

sub skip_beacon_events {
    my ( $report, $participant, $reason, $repeat ) = @_;
    for my $table (keys %EVENT_TARGET) {
        next unless $participant->{$table};
        my $count = scalar @{ $participant->{$table} };
        next unless $count;
        $report->records( $table, $EVENT_TARGET{$table}, $count, 0,
            ($repeat ? 'excluded' : 'skipped') => $count, note => $reason );
        $report->pair( 'relationship', "$table.person_id", 'individuals.id',
            $participant->{$table}[0]{person_id}, undef,
            $repeat ? 'excluded' : 'missing', $reason, $count );
    }
}

my %CONCEPT = (
    sex                                    => 'PERSON.gender_concept_id',
    'diseases.diseaseCode'                 => 'CONDITION_OCCURRENCE.condition_concept_id',
    'exposures.exposureCode'               => 'OBSERVATION.observation_concept_id',
    'exposures.unit'                       => 'OBSERVATION.unit_concept_id',
    'phenotypicFeatures.featureType'        => 'OBSERVATION.observation_concept_id',
    'phenotypicFeatures.unit'               => 'OBSERVATION.unit_concept_id',
    'interventionsOrProcedures.procedureCode' => 'PROCEDURE_OCCURRENCE.procedure_concept_id',
    'measurements.assayCode'                   => 'MEASUREMENT.measurement_concept_id',
    'measurements.measurementValue'            => 'MEASUREMENT.value_as_concept_id',
    'measurements.measurementValue.quantity.unit' => 'MEASUREMENT.unit_concept_id',
    'treatments.treatmentCode'             => 'DRUG_EXPOSURE.drug_concept_id',
    'treatments.routeOfAdministration'     => 'DRUG_EXPOSURE.route_concept_id',
);

# OMOP input: inspect the term actually emitted, whether it came from the
# supplied CONCEPT table or SQLite. This is not a standard-concept test.
sub check_beacon_term {
    my ( $report, $source, $target, $input, $term ) = @_;
    my $id = ref($term) eq 'HASH' ? $term->{id} : undef;
    if ( !defined $input || $input eq '' || $input eq '\N' || $input eq '0' ) {
        $report->pair( 'field', $source, $target, $input, $term,
            $id ? ( 'defaulted', 'No source concept ID' ) : ( 'missing', 'No source concept ID' ) );
        return;
    }
    my $resolved = $id && $id !~ /:NA0000\z/ && $id ne $DEFAULT->{ontology_term}{id};
    $report->pair( 'terminology', $source, $target, $input, $term,
        $resolved ? ( 'resolved', 'Mapped to a Beacon term' ) : ( 'unresolved', 'No usable Beacon term' ) );
}

my %EVENT_TERMS = (
    diseases                  => [qw(condition_concept_id diseaseCode)],
    exposures                 => [qw(observation_concept_id exposureCode)],
    phenotypicFeatures        => [qw(observation_concept_id featureType)],
    interventionsOrProcedures => [qw(procedure_concept_id procedureCode)],
    measurements              => [qw(measurement_concept_id assayCode)],
    treatments                => [qw(drug_concept_id treatmentCode)],
);

sub check_beacon_event {
    my ( $self, $field, $row, $event, $individual ) = @_;
    my $report = $self->{_report};
    my $table = $TABLE{$field};
    $report->pair( 'relationship', "$table.person_id", 'individuals.id', $row->{person_id}, $individual->{id},
        _same( $row->{person_id}, $individual->{id} )
        ? ( 'linked', 'Event belongs to the mapped individual' ) : ( 'mismatch', 'Missing or different person ID' ) );
    my ( $column, $term ) = @{ $EVENT_TERMS{$field} };
    check_beacon_term( $report, "$table.$column", "$field.$term", $row->{$column}, $event->{$term} );
    if ( $field eq 'measurements' ) {
        $report->copied( 'MEASUREMENT.measurement_date', 'measurements.date', $row->{measurement_date}, $event->{date} );
        my $value = $event->{measurementValue} || {};
        my $value_id = $row->{value_as_concept_id};
        if ( $value_id && $value_id ne '\N' ) {
            check_beacon_term( $report, 'MEASUREMENT.value_as_concept_id',
                'measurements.measurementValue', $value_id, $value );
        }
        else {
            my $quantity = $value->{quantity} || {};
            $report->quantity( 'MEASUREMENT.value_as_number', 'measurements.measurementValue.quantity.value',
                $row->{value_as_number}, $quantity->{value}, 'Missing numeric measurement' );
            check_beacon_term( $report, 'MEASUREMENT.unit_concept_id', 'measurements.measurementValue.quantity.unit',
                $row->{unit_concept_id}, $quantity->{unit} );
        }
        _check_measurement_limits($self, $row, $event);
        _source_columns( $report, $row, $event, $field, 'value_as_source_concept_id' );
    }
    elsif ( $field eq 'interventionsOrProcedures' ) {
        $report->copied( 'PROCEDURE_OCCURRENCE.procedure_date', "$field.dateOfProcedure",
            $row->{procedure_date}, $event->{dateOfProcedure} );
    }
    elsif ( $field eq 'exposures' ) {
        $report->copied( 'OBSERVATION.observation_date', 'exposures.date', $row->{observation_date}, $event->{date} );
        $report->quantity( 'OBSERVATION.value_as_number', 'exposures.value',
            $row->{value_as_number}, $event->{value}, 'Missing exposure value' );
        check_beacon_term( $report, 'OBSERVATION.unit_concept_id', 'exposures.unit', $row->{unit_concept_id}, $event->{unit} );
    }
    elsif ( $field eq 'diseases' ) {
        _age_in_years( $report, 'CONDITION_OCCURRENCE.condition_start_date', $row->{condition_start_date},
            'diseases.ageOfOnset.age', ( $event->{ageOfOnset} || {} )->{age} );
        check_beacon_term( $report, 'CONDITION_OCCURRENCE.condition_status_concept_id',
            'diseases.stage', $row->{condition_status_concept_id}, $event->{stage} );
    }
    elsif ( $field eq 'treatments' ) {
        _age_in_years( $report, 'DRUG_EXPOSURE.drug_exposure_start_date', $row->{drug_exposure_start_date},
            'treatments.ageAtOnset.age', ( $event->{ageAtOnset} || {} )->{age} );
        _source_columns( $report, $row, $event, $field, qw(drug_exposure_end_date quantity days_supply route_concept_id) );
    }
    elsif ( $field eq 'phenotypicFeatures' ) {
        _age_in_years( $report, 'OBSERVATION.observation_date', $row->{observation_date},
            'phenotypicFeatures.onset', $event->{onset} );
        _source_columns( $report, $row, $event, $field, qw(value_as_number value_as_string value_as_concept_id) );
    }

    _source_columns( $report, $row, $event, $field, qw(value_as_date unit_source_concept_id value_as_source_concept_id) )
      if $table eq 'OBSERVATION';
    _check_visit($self, $row, $event, $table, $field);
}

sub _check_visit {
    my ( $self, $row, $event, $table, $field ) = @_;
    my $report = $self->{_report};
    my $id = $row->{visit_occurrence_id};
    return unless defined $id && length $id && $id ne '\N' && $id ne '0';
    my $visit = $event->{_visit} || {};
    my $context = ( $self->{visit_occurrence} || {} )->{$id};
    my $visit_person = $context ? $context->{person_id} : undef;
    $report->pair( 'relationship', "$table.visit_occurrence_id", "$field._visit.occurrence_id",
        $id, $visit->{occurrence_id},
        $field eq 'exposures' ? ( 'unmapped', 'No visit mapping for exposures' )
      : !$self->{visit_occurrence} ? ( 'missing', 'VISIT_OCCURRENCE was not supplied' )
      : !$context ? ( 'missing', 'Visit not in the supplied visit table' )
      : !defined $visit_person || $visit_person eq '' || $visit_person eq '\N'
        ? ( 'missing', 'Visit has no person ID' )
      : !_same( $visit_person, $row->{person_id} )
        ? ( 'mismatch', 'Visit refers to a different person' )
      : !_same( $visit->{occurrence_id}, $id ) ? ( 'lost', 'Visit ID not retained' )
      : ( 'linked', 'Visit ID retained' ) );
}

sub _age_in_years {
    my ( $report, $source, $date, $target, $age ) = @_;
    my $duration = $age && $age->{iso8601duration};
    $report->pair( 'field', $source, "$target.iso8601duration", $date, $duration,
        !defined $date || $date eq '' || $date eq '\N' ? ( 'missing', 'No event date' )
      : !defined $duration ? ( 'lost', 'Could not derive age from event date' )
      : $duration =~ /^P-/ ? ( 'mismatch', 'Event predates birth' )
      : ( 'transformed', 'Date expressed as age in whole years' ) );
}

# Check the actual provenance copy. A retained column and a discarded one
# have different consequences even if neither became a standard Beacon field.
sub _check_measurement_limits {
    my ($self, $row, $event) = @_;
    my $report = $self->{_report};
    my $quantity = ($event->{measurementValue} || {})->{quantity};
    my $value = $row->{value_as_number};
    # Categorical results and placeholder quantities have no numeric limit.
    unless ($quantity && defined $value && length $value && $value ne '\N') {
        return _source_columns($report, $row, $event, 'measurements', qw(operator_concept_id range_low range_high));
    }

    my $id = $row->{operator_concept_id};
    if (defined measurement_operator($id)) {
        $report->pair('field', 'MEASUREMENT.operator_concept_id', 'measurements._operator',
            $id, $event->{_operator}, _operator_check($id, $event->{_operator}));
    }
    else {
        _source_columns($report, $row, $event, 'measurements', 'operator_concept_id');
    }
    my $range = $quantity->{referenceRange} || {};
    my $key = ($self->{_beacon_version} // '') eq '2.3.0' && !(defined $range->{low} && defined $range->{high})
        ? '_referenceRange' : 'referenceRange';
    for my $bound (qw(low high)) {
        my $input = $row->{"range_$bound"};
        next unless defined $input && length $input && $input ne '\N';
        $report->quantity("MEASUREMENT.range_$bound", "measurements.measurementValue.quantity.$key.$bound",
            $input, $range->{$bound});
    }
}

sub _operator_check {
    my ($id, $symbol) = @_;
    return _same(measurement_operator($id), $symbol)
        ? ('transformed', 'Equivalent measurement operator')
        : ('changed', 'Measurement operator not retained');
}

sub _source_columns {
    my ( $report, $row, $event, $field, @columns ) = @_;
    my $table = $TABLE{$field};
    my $info = ( $event->{_info} || {} )->{$table} || {};
    my $columns = $info->{OMOP_columns} || {};
    for my $column (@columns) {
        my $value = $row->{$column};
        next if !defined $value || !length $value || $value eq '\N';
        next if $column =~ /_concept_id$/ && $value eq '0';
        my $retained = _same( $columns->{$column}, $value );
        $report->pair( 'field', "$table.$column", $retained ? "$field._info.$table.OMOP_columns" : $field,
            $value, $columns->{$column},
            $retained ? ( 'source_only', 'Kept in the original OMOP columns' )
              : ( 'unmapped', 'No mapping and no source copy' ) );
    }
}

sub check_specimen {
    my ( $report, $row, $sample, $self ) = @_;
    _check_visit($self, $row, $sample, 'SPECIMEN', 'biosamples') if $self;
    $report->copied( 'SPECIMEN.specimen_id', 'biosamples.id', $row->{specimen_id}, $sample->{id} );
    $report->copied( 'SPECIMEN.specimen_date', 'biosamples.collectionDate',
        $row->{specimen_date}, $sample->{collectionDate} );
    $report->pair( 'relationship', 'SPECIMEN.person_id', 'biosamples.individualId',
        $row->{person_id}, $sample->{individualId},
        _same( $row->{person_id}, $sample->{individualId} )
        ? ( 'linked', 'Specimen belongs to the mapped person' ) : ( 'mismatch', 'Missing or different person ID' ) );
    check_beacon_term( $report, 'SPECIMEN.specimen_concept_id', 'biosamples.sampleOriginType',
        $row->{specimen_concept_id}, $sample->{sampleOriginType} );
    $report->pair( 'field', 'SPECIMEN', 'biosamples.biosampleStatus', undef, $sample->{biosampleStatus},
        'defaulted', 'No specimen status in the source table' );
    for my $field (
        [ 'anatomic_site_concept_id', 'sampleOriginDetail', $sample->{sampleOriginDetail} ],
        [ 'disease_status_concept_id', 'histologicalDiagnosis', $sample->{histologicalDiagnosis} ],
        [ 'specimen_type_concept_id', 'obtentionProcedure.procedureCode',
            ( $sample->{obtentionProcedure} || {} )->{procedureCode} ],
    ) {
        my ( $column, $target, $term ) = @$field;
        my $concept = $row->{$column};
        next unless $concept && $concept ne '\N';
        check_beacon_term( $report, "SPECIMEN.$column", "biosamples.$target", $concept, $term );
    }
    my ( $amount, $unit_id, $label ) = @$row{qw(quantity unit_concept_id unit_source_value)};
    if ( defined $amount && $amount ne '\N' && length $amount ) {
        my $measurement = ( $sample->{measurements} || [] )->[0] || {};
        my $quantity = ( $measurement->{measurementValue} || {} )->{quantity} || {};
        my $written = $quantity->{value};
        $report->pair( 'field', 'SPECIMEN.quantity', 'biosamples.measurements.measurementValue.quantity.value',
            $amount, $written,
            !defined $written ? ( 'unmapped', 'No numeric specimen quantity' )
          : $written == $amount ? ( 'preserved', 'Numeric quantity preserved' )
          : ( 'changed', 'Numeric quantity differs' ) );
        return unless defined $written;
        my $unit = 'biosamples.measurements.measurementValue.quantity.unit';
        if ( $unit_id && $unit_id ne '\N' ) {
            check_beacon_term( $report, 'SPECIMEN.unit_concept_id', $unit, $unit_id, $quantity->{unit} );
        }
        elsif ( defined $label && length $label && $label ne '\N' ) {
            $report->pair( 'terminology', 'SPECIMEN.unit_source_value', $unit, $label, $quantity->{unit},
                'label_only', 'Source unit text without a concept ID' );
        }
        else {
            $report->pair( 'field', 'SPECIMEN.unit_concept_id', $unit, $unit_id, $quantity->{unit},
                'defaulted', 'No specimen unit' );
        }
    }
}

sub _concept_target {
    my ( $source, $domain ) = @_;
    return unless defined $source;
    return $source eq 'ethnicity'
      ? ( ( $domain // '' ) eq 'Ethnicity'
        ? 'PERSON.ethnicity_concept_id' : 'PERSON.race_concept_id' )
      : $CONCEPT{$source};
}

sub check_source_value {
    my ( $report, $source, $domain, $input, $output, $note ) = @_;
    my $target = $source eq 'geographicOrigin' ? 'PERSON.ethnicity_source_value'
      : $source eq 'treatments.doseIntervals.quantity.unit' ? 'DRUG_EXPOSURE.dose_unit_source_value'
      : _concept_target( $source, $domain );
    return unless $target;
    # value_as_concept_id corresponds to value_source_value.
    $target =~ s/(?:_as)?_concept_id\z/_source_value/;
    $report->pair( 'field', $source, $target, $input, $output,
        length($output) ? 'source_id_used' : 'left_blank', $note );
}

sub check_term {
    my ( $report, $source, $result, $review_reason ) = @_;
    my $target = _concept_target( $source, $result->{target_domain} );
    return unless $target;
    if ( $result->{resolution} eq 'not_searched' ) {
        # Optional absent units/routes are not unsuccessful searches.
        $report->pair( 'field', $source, $target, undef, $result->{concept_id}, 'defaulted', 'No source term' )
          unless $source =~ /\.(?:unit|routeOfAdministration)\z/;
        return;
    }

    my $reason = $review_reason // $result->{decision_reason};
    my $status = $result->{matched} ? 'resolved'
      : $review_reason ? 'ineligible'
      : $reason =~ /ambiguous/ ? 'ambiguous'
      : 'unresolved';
    return $report->pair( 'terminology', $source, $target,
        { id => $result->{source_id}, label => $result->{source_label} // $result->{source_value} },
        $result->{concept_id}, $status, $reason );
}

sub check_person {
    my ( $report, $bff, $omop ) = @_;
    my $person = $omop->{PERSON};
    $report->records( 'individuals', 'PERSON', 1, $person ? 1 : 0 );
    # Disease and observation mappers count their own exclusions before rows merge.
    for my $field (qw(interventionsOrProcedures measurements treatments)) {
        my $table = $TABLE{$field};
        $report->records( $field, $table, scalar @{ $bff->{$field} || [] },
            scalar @{ $omop->{$table} || [] } );
    }
    $report->copied( 'id', 'PERSON.person_source_value', $bff->{id}, $person->{person_source_value} );
    my $info = ref($bff->{info}) eq 'HASH' ? $bff->{info} : {};
    my $pxf = ref($info->{phenopacket}) eq 'HASH' ? $info->{phenopacket} : {};
    my $birth = $pxf->{dateOfBirth} // $info->{dateOfBirth};
    $report->copied( defined $pxf->{dateOfBirth} ? 'info.phenopacket.dateOfBirth' : 'info.dateOfBirth',
        'PERSON.birth_datetime', $birth, $person->{birth_datetime}, 'Missing birth date' );
}

sub check_event {
    my ( $report, $field, $event, $row, $person ) = @_;
    my $table = $TABLE{$field};
    my $linked = _same( $row->{person_id}, $person->{person_id} );
    $report->pair( 'relationship', 'PERSON.person_id', "$table.person_id", $person->{person_id}, $row->{person_id},
        $linked ? ('linked', 'Event belongs to the mapped person') : ('lost', 'Missing or different person ID') );

    my $visit = $event->{_visit} || {};
    for my $id (qw(occurrence_id detail_id)) {
        my $expected = $visit->{$id};
        next unless defined $expected && length $expected;
        my $actual = $row->{"visit_$id"};
        my $remapped = $id eq 'occurrence_id' && !defined omop_integer_id($expected);
        my $ok = defined $actual && length $actual
          && ( $remapped ? defined omop_integer_id($actual) : $actual eq $expected );
        $report->pair( 'relationship', "$field._visit.$id", "$table.visit_$id", $expected, $actual,
            !$ok ? ('lost', 'Visit ID not retained')
          : $remapped ? ('transformed', 'Assigned a numeric visit ID')
          : ('preserved', 'Visit ID copied') );
    }

    if ( $field eq 'measurements' ) {
        _check_measure( $report, $event, $row );
    }
    elsif ( $field eq 'interventionsOrProcedures' ) {
        $report->copied( "$field.dateOfProcedure", "$table.procedure_date",
            $event->{dateOfProcedure}, $row->{procedure_date}, 'Missing procedure date' );
        $report->pair( 'field', "$field.bodySite", $table, $event->{bodySite}, undef,
            'unmapped', 'No body site column in this mapping' )
          if defined $event->{bodySite};
    }
    elsif ( $field eq 'diseases' ) {
        $report->pair( 'field', "$field.stage", $table, $event->{stage}, undef,
            'unmapped', 'Disease stage is not a diagnosis status' )
          if defined $event->{stage};
    }
    elsif ( $field eq 'treatments' ) {
        _check_treatment( $report, $event, $row );
    }
    else {
        if (defined $row->{value_as_date}) {
            $report->copied( "$field._info.OBSERVATION.OMOP_columns.value_as_date", "$table.value_as_date",
                $event->{_info}{OBSERVATION}{OMOP_columns}{value_as_date}, $row->{value_as_date} );
        }
        else {
            $report->quantity( "$field.value", "$table.value_as_number",
                $event->{value}, $row->{value_as_number}, 'Missing observation value' );
        }
        if ( $field eq 'exposures' ) {
            $report->copied( "$field.date", "$table.observation_date",
                $event->{date}, $row->{observation_date}, 'Missing exposure date' );
        }
    }
}

sub _check_measure {
    my ( $report, $measure, $row ) = @_;
    if (defined $measure->{_operator}) {
        my $id = $row->{operator_concept_id};
        $report->pair('field', 'measurements._operator', 'MEASUREMENT.operator_concept_id',
            $measure->{_operator}, $id, _operator_check($id, $measure->{_operator}));
    }
    my $source = 'measurements.measurementValue';
    my $value = $measure->{measurementValue};
    if ( ref($value) eq 'HASH' ) {
        my $quantity = $value->{quantity};
        if ( ref($quantity) eq 'HASH' ) {
            $source .= '.quantity';
        }
        elsif ( exists $value->{value} && exists $value->{unit} ) {
            $quantity = $value;
        }
        elsif ( exists $value->{id} ) {
            return; # Categorical values are counted by check_term.
        }
        else {
            $report->check( 'field', $source, 'MEASUREMENT.value_as_number',
                'unmapped', 'Unsupported measurement value, used numeric fallback' );
            return;
        }
        my $range = $quantity->{referenceRange} || {};
        for my $bound (qw(low high)) {
            next unless defined $range->{$bound};
            $report->quantity( "$source.referenceRange.$bound", "MEASUREMENT.range_$bound",
                $range->{$bound}, $row->{"range_$bound"} );
        }
        $value = $quantity->{value};
        $source .= '.value';
    }
    $report->quantity( $source, 'MEASUREMENT.value_as_number', $value,
        $row->{value_as_number}, 'Missing measurement value' );
}

sub _check_treatment {
    my ( $report, $event, $row ) = @_;
    $report->check( 'field', 'treatments.ageAtOnset', 'DRUG_EXPOSURE.drug_exposure_start_date',
        'unmapped', 'Only dose intervals or ageOfOnset supply a start date' )
      if defined $event->{ageAtOnset};
    my $doses = $event->{doseIntervals} || [];
    my $dose = $doses->[0] || {};
    my $quantity = $dose->{quantity} || {};
    $report->quantity( 'treatments.doseIntervals.quantity.value', 'DRUG_EXPOSURE.quantity',
        $quantity->{value}, $row->{quantity}, 'Missing dose quantity' );
    $report->check( 'field', 'treatments.doseIntervals', 'DRUG_EXPOSURE',
        'unmapped', 'Only the first dose interval is mapped', @$doses - 1 ) if @$doses > 1;
    my $interval = $dose->{interval} || {};
    my %dates = map { $_ => omop_calendar_date($interval->{$_}) } qw(start end);
    if ( $dates{start} || $dates{end} ) {
        for my $bound (qw(start end)) {
            $report->pair( 'field', "treatments.doseIntervals.interval.$bound",
                "DRUG_EXPOSURE.drug_exposure_" . $bound . "_date",
                $interval->{$bound}, $row->{"drug_exposure_${bound}_date"},
                defined $dates{$bound} ? ( 'transformed', 'Date taken from dose interval' )
                  : ( 'defaulted', 'Used the other interval boundary' ) );
        }
    }
    else {
        $report->pair( 'field', 'treatments.doseIntervals.interval.end',
            'DRUG_EXPOSURE.drug_exposure_end_date', $interval->{end}, $row->{drug_exposure_end_date},
            'defaulted', 'Used treatment start date' );
    }
}

1;
