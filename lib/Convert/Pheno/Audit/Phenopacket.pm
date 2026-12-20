package Convert::Pheno::Audit::Phenopacket;

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(check_phenopacket);

# Each of these arrays keeps source order. The two medicalActions groups
# share one output array, with procedures before treatments.
my @events = (
    [qw(phenotypicFeatures phenotypicFeatures featureType type)],
    [qw(diseases diseases diseaseCode term)],
    [qw(measures measurements assayCode assay)],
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
            if ( $source eq 'phenotypicFeatures' || ( $source eq 'diseases' && exists $entry->{excluded} ) ) {
                $report->copied( "$source.excluded", "$target.excluded",
                    $entry->{excluded}, $item->{excluded}, 'Missing exclusion flag defaults to false' );
            }
            if ( defined $entry->{_visit} ) {
                $report->check( 'relationship', "$source._visit", $target, 'unmapped',
                    'Encounter link not carried into Phenopackets' );
            }
            _measurement( $report, $entry, $item ) if $source eq 'measures';
        }
        $report->records( $source, $target, scalar @$entries, $written, skipped => @$entries - $written );
    }

    my $exposures = ref $bff->{exposures} eq 'ARRAY' ? scalar @{ $bff->{exposures} } : 0;
    $report->records( 'exposures', 'No target', $exposures, 0,
        excluded => $exposures, note => 'Phenopackets v2 has no exposures field' );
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
    my $time = $item->{timeObserved};
    if ( defined $entry->{observationMoment} ) {
        $report->check( 'field', 'measures.observationMoment', 'measurements.timeObserved',
            defined $time ? ( 'transformed', 'Mapped to a time element' )
              : ( 'lost', 'Observation time absent from output' ) );
    }
    elsif ( defined $entry->{date} ) {
        my $timestamp = ( $time || {} )->{timestamp};
        $report->pair( 'field', 'measures.date', 'measurements.timeObserved.timestamp', $entry->{date}, $timestamp,
            !defined $timestamp ? ( 'lost', 'Measurement date absent from output' )
          : substr( $timestamp, 0, 10 ) eq substr( $entry->{date}, 0, 10 )
            ? ( 'transformed', 'Date expressed as a timestamp' )
          : ( 'changed', 'Calendar date differs from source' ) );
    }
    elsif ( defined $entry->{timeObserved} && !defined $time ) {
        $report->check( 'field', 'measures.timeObserved', 'measurements.timeObserved',
            'unmapped', 'Only observationMoment or date supplies the measurement time' );
    }
    my $value = $entry->{measurementValue};
    return unless ref $value eq 'HASH';
    my $result = ref $item->{value} eq 'HASH' ? $item->{value} : {};
    if ( ref $value->{quantity} eq 'HASH' ) {
        my $quantity = $result->{quantity} || {};
        $report->copied( 'measures.measurementValue.quantity.value', 'measurements.value.quantity.value',
            $value->{quantity}{value}, $quantity->{value} );
        _term( $report, 'measures.measurementValue.quantity.unit', 'measurements.value.quantity.unit',
            $value->{quantity}{unit}, $quantity->{unit} );
    }
    elsif ( exists $value->{id} ) {
        _term( $report, 'measures.measurementValue', 'measurements.value.ontologyClass',
            $value, $result->{ontologyClass} );
    }
    elsif ( ref $value->{typedQuantities} eq 'ARRAY' ) {
        my $inputs = $value->{typedQuantities};
        my $outputs = ( $item->{complexValue} || {} )->{typedQuantities} || [];
        $report->records( 'measures.measurementValue.typedQuantities',
            'measurements.complexValue.typedQuantities', scalar @$inputs, scalar @$outputs );
        for my $i ( 0 .. $#$inputs ) {
            next unless ref $inputs->[$i] eq 'HASH' && exists $inputs->[$i]{quantityType};
            _term( $report, 'measures.measurementValue.typedQuantities.quantityType',
                'measurements.complexValue.typedQuantities.type',
                $inputs->[$i]{quantityType}, ( $outputs->[$i] || {} )->{type} );
        }
    }
}

1;
