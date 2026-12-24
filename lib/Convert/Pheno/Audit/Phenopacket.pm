package Convert::Pheno::Audit::Phenopacket;

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(check_phenopacket check_pxf_individual check_pxf_biosample);

# Each of these arrays keeps source order. The two medicalActions groups
# share one output array, with procedures before treatments.
my @events = (
    [qw(phenotypicFeatures phenotypicFeatures featureType type)],
    [qw(diseases diseases diseaseCode term)],
    [qw(measurements measurements assayCode assay)],
    [qw(interventionsOrProcedures medicalActions procedureCode code procedure)],
    [qw(treatments medicalActions treatmentCode agent treatment)],
);

sub check_phenopacket {
    my ( $report, $bff, $pxf ) = @_;
    my $subject = $pxf->{subject};
    $report->records( 'individuals', 'Phenopackets', 1, 1 );
    $report->copied( 'individuals.id', 'subject.id', $bff->{id}, $subject->{id} );
    my $info = ref $bff->{info} eq 'HASH' ? $bff->{info} : {};
    my $nested = ref $info->{phenopacket} eq 'HASH' && exists $info->{phenopacket}{vitalStatus};
    my $vital = $nested ? $info->{phenopacket}{vitalStatus} : $info->{vitalStatus};
    $report->copied( $nested ? 'info.phenopacket.vitalStatus.status' : 'info.vitalStatus.status',
        'subject.vitalStatus.status', ref $vital eq 'HASH' ? $vital->{status} : undef,
        ref $subject->{vitalStatus} eq 'HASH' ? $subject->{vitalStatus}{status} : undef,
        'Used the configured vital status' );

    my $action = 0;
    for my $mapping (@events) {
        my ( $source, $group, $from, $to, $arm ) = @$mapping;
        my $entries = $bff->{$source} || [];
        $entries = [$entries] if ref $entries eq 'HASH';
        my $output = $pxf->{$group} || [];
        my $target = $arm ? "$group.$arm" : $group;
        my $written = 0;
        for my $i ( 0 .. $#$entries ) {
            my $entry = $entries->[$i];
            my $item = $output->[ $arm ? $action++ : $i ];
            $item = $item->{$arm} if $arm && $item;
            ++$written if $item;
            $item ||= {};
            _term( $report, "$source.$from", "$target.$to", $entry->{$from}, $item->{$to} );
            if ( $source eq 'phenotypicFeatures' || $source eq 'diseases' ) {
                my $flag = !defined $entry->{excluded} && defined $entry->{negated} ? 'negated' : 'excluded';
                $report->copied( "$source.$flag", "$target.excluded",
                    $entry->{$flag}, $item->{excluded}, 'Missing exclusion flag defaults to false' )
                  if $source eq 'phenotypicFeatures' || defined $entry->{$flag};
            }
            if ( defined $entry->{_visit} ) {
                $report->check( 'relationship', "$source._visit", $target, 'unmapped',
                    'Encounter link not carried into Phenopackets' );
            }
            _measurement( $report, $entry, $item ) if $source eq 'measurements';
        }
        $report->records( $source, $target, scalar @$entries, $written, skipped => @$entries - $written );
    }

    my $exposures = ref $bff->{exposures} eq 'ARRAY' ? scalar @{ $bff->{exposures} } : 0;
    $report->records( 'exposures', 'No target', $exposures, 0,
        excluded => $exposures, note => 'Phenopackets v2 has no exposures field' );
}

sub check_pxf_individual {
    my ( $report, $pxf, $bff ) = @_;
    my $subject = ref $pxf->{subject} eq 'HASH' ? $pxf->{subject} : {};
    $report->records( 'Phenopackets', 'individuals', 1, 1 );
    $report->copied( 'subject.id', 'id', $subject->{id}, $bff->{id} );
    my $info = ( $bff->{info} || {} )->{phenopacket} || {};
    # Both spellings on the subject precede the legacy top-level fields.
    for my $location ( [ $subject, 'subject.' ], [ $pxf, '' ] ) {
        my ( $record, $prefix ) = @$location;
        my $field = exists $record->{dateOfBirth} ? 'dateOfBirth' : 'date_of_birth';
        next unless defined $record->{$field};
        $report->copied( "$prefix$field", 'info.phenopacket.dateOfBirth',
            $record->{$field}, $info->{dateOfBirth} );
        last;
    }

    # Reverse the same field pairs. Each action arm has its own output index.
    for my $mapping ( @events, [qw(exposures exposures exposureCode type)] ) {
        my ( $target, $group, $to, $from, $arm ) = @$mapping;
        my $source = $arm ? "$group.$arm" : $group;
        my $output = $bff->{$target} || [];
        my $n = 0;
        for my $entry ( @{ $pxf->{$group} || [] } ) {
            next if $arm && !exists $entry->{$arm};
            my $input = $arm ? $entry->{$arm} : $entry;
            my $item = $output->[$n++] || {};
            if ( $arm && !exists $input->{$from} ) {
                $report->pair( 'field', "$source.$from", "$target.$to", undef, $item->{$to},
                    'defaulted', 'Action has no code; used the default term' );
            }
            else {
                _term( $report, "$source.$from", "$target.$to", $input->{$from}, $item->{$to} );
            }
            if ( $group eq 'phenotypicFeatures' || $group eq 'diseases' ) {
                my $flag = $group eq 'phenotypicFeatures' && exists $input->{negated} ? 'negated' : 'excluded';
                $report->copied( "$source.$flag", "$target.excluded", $input->{$flag}, $item->{excluded} )
                  if exists $input->{$flag};
            }
            _pxf_measurement( $report, $input, $item ) if $group eq 'measurements';
        }
        $report->records( $source, $target, $n, scalar @$output, skipped => $n - @$output );
    }
    my $other = grep { !exists $_->{treatment} && !exists $_->{procedure} } @{ $pxf->{medicalActions} || [] };
    $report->records( 'Other medicalActions', 'No target', $other, 0,
        excluded => $other, note => 'Only treatments and procedures are mapped' );
}

sub _pxf_measurement {
    my ( $report, $source, $mapped ) = @_;
    if ( ref $source->{procedure} eq 'HASH' && $source->{procedure}{code} ) {
        _term( $report, 'measurements.procedure.code', 'measurements.procedure.procedureCode',
            $source->{procedure}{code}, ( $mapped->{procedure} || {} )->{procedureCode} );
    }
    my $out = $mapped->{measurementValue} || {};
    if ( !exists $source->{value} && !exists $source->{complexValue} ) {
        $report->check( 'field', 'measurements.value', 'measurements.measurementValue',
            'defaulted', 'Measurement has no value; used the default' );
        return;
    }
    return unless ref $out eq 'HASH';
    my $value = $source->{value} || {};
    return unless ref $value eq 'HASH';
    if ( ref $value->{quantity} eq 'HASH' ) {
        my $q = $value->{quantity};
        my $result = $out->{quantity} || {};
        $report->quantity( 'measurements.value.quantity.value', 'measurements.measurementValue.quantity.value',
            $q->{value}, $result->{value} );
        _term( $report, 'measurements.value.quantity.unit', 'measurements.measurementValue.quantity.unit',
            $q->{unit}, $result->{unit} ) if $q->{unit};
    }
    if ( $value->{ontologyClass} ) {
        _term( $report, 'measurements.value.ontologyClass', 'measurements.measurementValue',
            $value->{ontologyClass}, $out );
    }
    if ( !exists $source->{value} && $source->{complexValue} ) {
        my $input = $source->{complexValue}{typedQuantities} || [];
        my $written = $out->{typedQuantities} || [];
        $report->records( 'measurements.complexValue.typedQuantities',
            'measurements.measurementValue.typedQuantities', scalar @$input, scalar @$written );
        for my $i ( 0 .. $#$input ) {
            _term( $report, 'measurements.complexValue.typedQuantities.type',
                'measurements.measurementValue.typedQuantities.quantityType',
                $input->[$i]{type}, ($written->[$i] || {})->{quantityType} );
        }
    }
}

sub check_pxf_biosample {
    my ( $report, $source, $out, $person_id ) = @_;
    $report->records( 'Phenopacket biosamples', 'biosamples', 1, 1 );
    $report->copied( 'biosamples.id', 'biosamples.id', $source->{id}, $out->{id} );
    $report->person_link( 'subject.id', 'biosamples.individualId', $person_id, $out->{individualId} );
    for my $pair ( [qw(materialSample biosampleStatus)], [qw(sampleType sampleOriginType)] ) {
        my ( $from, $to ) = @$pair;
        if ( defined $source->{$from} ) {
            _term( $report, "biosamples.$from", "biosamples.$to", $source->{$from}, $out->{$to} );
        }
        else {
            $report->pair( 'field', "biosamples.$from", "biosamples.$to", undef, $out->{$to},
                'defaulted', 'Used the default biosample term' );
        }
    }
}

sub _term {
    my ( $report, $source, $target, $input, $output ) = @_;
    $input = {} unless ref $input eq 'HASH';
    $output = {} unless ref $output eq 'HASH';
    for my $part (qw(id label)) {
        $report->copied( "$source.$part", "$target.$part", $input->{$part}, $output->{$part} );
    }
}

sub _measurement {
    my ( $report, $entry, $item ) = @_;
    if ( ref $entry->{procedure} eq 'HASH' && $entry->{procedure}{procedureCode} ) {
        _term( $report, 'measurements.procedure.procedureCode', 'measurements.procedure.code',
            $entry->{procedure}{procedureCode}, ( $item->{procedure} || {} )->{code} );
    }
    my $time = $item->{timeObserved};
    if ( defined $entry->{observationMoment} ) {
        $report->check( 'field', 'measurements.observationMoment', 'measurements.timeObserved',
            defined $time ? ( 'transformed', 'Mapped to a time element' )
              : ( 'lost', 'Observation time absent from output' ) );
    }
    elsif ( defined $entry->{date} ) {
        my $timestamp = ( $time || {} )->{timestamp};
        $report->pair( 'field', 'measurements.date', 'measurements.timeObserved.timestamp', $entry->{date}, $timestamp,
            !defined $timestamp ? ( 'lost', 'Measurement date absent from output' )
          : substr( $timestamp, 0, 10 ) eq substr( $entry->{date}, 0, 10 )
            ? ( 'transformed', 'Date expressed as a timestamp' )
          : ( 'changed', 'Calendar date differs from source' ) );
    }
    elsif ( ref($entry->{timeObserved}) eq 'HASH' && defined $time ) {
        my $input = $entry->{timeObserved}{timestamp};
        my $output = $time->{timestamp};
        $report->pair( 'field', 'measurements.timeObserved.timestamp', 'measurements.timeObserved.timestamp',
            $input, $output, $input eq $output ? ( 'preserved', 'Timestamp copied' )
              : ( 'transformed', 'No time zone supplied; only the date was used' ) );
    }
    elsif ( defined $entry->{timeObserved} && !defined $time ) {
        $report->check( 'field', 'measurements.timeObserved', 'measurements.timeObserved',
            'unmapped', 'No usable measurement timestamp' );
    }
    my $value = $entry->{measurementValue};
    return unless ref $value eq 'HASH';
    my $result = ref $item->{value} eq 'HASH' ? $item->{value} : {};
    if ( ref $value->{quantity} eq 'HASH' ) {
        my $quantity = $result->{quantity} || {};
        $report->quantity( 'measurements.measurementValue.quantity.value', 'measurements.value.quantity.value',
            $value->{quantity}{value}, $quantity->{value} );
        _term( $report, 'measurements.measurementValue.quantity.unit', 'measurements.value.quantity.unit',
            $value->{quantity}{unit}, $quantity->{unit} );
    }
    elsif ( exists $value->{id} ) {
        _term( $report, 'measurements.measurementValue', 'measurements.value.ontologyClass',
            $value, $result->{ontologyClass} );
    }
    elsif ( ref $value->{typedQuantities} eq 'ARRAY' ) {
        my $inputs = $value->{typedQuantities};
        my $outputs = ( $item->{complexValue} || {} )->{typedQuantities} || [];
        $report->records( 'measurements.measurementValue.typedQuantities',
            'measurements.complexValue.typedQuantities', scalar @$inputs, scalar @$outputs );
        for my $i ( 0 .. $#$inputs ) {
            next unless ref $inputs->[$i] eq 'HASH' && exists $inputs->[$i]{quantityType};
            _term( $report, 'measurements.measurementValue.typedQuantities.quantityType',
                'measurements.complexValue.typedQuantities.type',
                $inputs->[$i]{quantityType}, ( $outputs->[$i] || {} )->{type} );
        }
    }
}

1;
