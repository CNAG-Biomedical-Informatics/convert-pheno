package Convert::Pheno::BFF::Schema;

use strict;
use warnings;
use Encode qw(encode_utf8);
use Exporter 'import';
use Convert::Pheno::Operations qw(version_option);

our @EXPORT_OK = qw(
  DEFAULT_BEACON_VERSION beacon_versions require_beacon_version
  resolve_beacon_version beacon_output_adapter adapt_beacon_bundle adapt_beacon_report normalize_bff_individual
  inspect_beacon_input
);
use constant DEFAULT_BEACON_VERSION => version_option('beacon', 'output_version')->{default};

sub beacon_versions { return @{ version_option('beacon', 'output_version')->{values} } }

sub require_beacon_version {
    my ($version) = @_;
    my $supported = join ', ', beacon_versions();
    die "Missing Beacon target.schemaVersion; supported versions: $supported.\n"
      unless defined $version;
    die "Unsupported Beacon target schema version <$version>; supported versions: $supported.\n"
      if ref($version) || !grep { $_ eq $version } beacon_versions();
    return $version;
}

sub resolve_beacon_version {
    my ( $requested, $mapping ) = @_;
    return $requested // DEFAULT_BEACON_VERSION unless $mapping;
    my $mapped = require_beacon_version( $mapping->{target}{schemaVersion} );
    die "Requested Beacon version <$requested> conflicts with mapping target.schemaVersion <$mapped>.\n"
      if defined $requested && $requested ne $mapped;
    return $mapped;
}

# The internal target model is BFF-derived, not the current public default.
# A compound conversion passes internal records straight to its next stage.
sub beacon_output_adapter {
    my ($version) = @_;
    return undef unless defined $version;
    return \&_record_v200 if $version eq '2.0.0';
    return \&_record_v230 if $version eq '2.3.0';
    die "No Beacon output adapter for <$version>.\n";
}

# Use the same record writer for streamed individuals and entity bundles.
# Datasets and cohorts do not differ between the supported versions.
sub adapt_beacon_bundle {
    my ( $bundle, $adapt ) = @_;
    for my $type (qw(individuals biosamples)) {
        next unless exists $bundle->{$type};
        for my $record ( @{ $bundle->entities($type) } ) {
            $record = $adapt->( $type, $record );
        }
    }
    return $bundle;
}

# Checks run on the internal records. Only the final Beacon stage has
# public field names; keep check references intact for Desktop examples.
sub adapt_beacon_report {
    my ( $stage, $version ) = @_;
    $stage->{beacon} = { outputVersion => $version };
    for my $item ( @{ $stage->{records} }, @{ $stage->{checks} } ) {
        if ( $version eq '2.0.0' ) {
            $item->{target} =~ s/^(?:individuals\.)?\Kmeasurements\b/measures/;
        }
        elsif ( $version eq '2.3.0' ) {
            $item->{target} =~ s/^(?:individuals\.|biosamples\.)?measurements\.measurementValue\K\.quantity\b//;
            $item->{target} =~ s/^(?:diseases\.ageOfOnset|treatments\.ageAtOnset)\K\.age\b//;
        }
    }
}

# Only infer the input version from a field unique to one supported layout.
# Both versions call the collection "measurements" in biosamples.
my %INPUT_FIELD = ('2.0.0' => 'measures', '2.3.0' => 'measurements');
my %FIELD_VERSIONS;
for my $version (@{ version_option('beacon', 'input_version')->{values} }) {
    push @{ $FIELD_VERSIONS{$INPUT_FIELD{$version}} }, $version;
}

sub inspect_beacon_input {
    my ($input, $requested) = @_;
    my $records = ref($input) eq 'ARRAY' ? $input : [$input];
    my %evidence;
    for my $i (0 .. $#$records) {
        my $record = $records->[$i];
        my $number = $i + 1;
        die "Beacon record $number must be an object.\n" unless ref($record) eq 'HASH';
        my $info = $record->{info};
        my $origin = ref($info) eq 'HASH' ? $info->{convertPheno} : undef;
        my $declared = ref($origin) eq 'HASH' ? $origin->{beaconSchemaVersion} : undef;
        if (defined $declared) {
            die "Beacon record $number declares an unsupported beaconSchemaVersion.\n"
              unless !ref($declared) && exists $INPUT_FIELD{$declared};
            die "Beacon record $number declares $declared but the selected input version is $requested.\n"
              if defined $requested && $declared ne $requested;
            $evidence{$declared} = 'metadata';
        }

        my @fields = grep { exists $record->{$_} } keys %FIELD_VERSIONS;
        next unless @fields;
        die "Beacon record $number has both measures and measurements. Supply only one collection.\n"
          if @fields > 1;
        my $field = $fields[0];
        my $expected = $requested // $declared;
        die "Beacon record $number uses $field. Beacon $expected expects $INPUT_FIELD{$expected}.\n"
          if defined $expected && $field ne $INPUT_FIELD{$expected};
        my $versions = $FIELD_VERSIONS{$field};
        $evidence{$versions->[0]} //= $field if @$versions == 1;
    }
    return {inputVersion => $requested, inputVersionSource => 'selected'} if defined $requested;
    return {inputVersionSource => 'undetermined'} unless %evidence;
    return {inputVersionSource => 'mixed'} if keys(%evidence) > 1;
    my ($version) = keys %evidence;
    return {inputVersion => $version, inputVersionSource => $evidence{$version}};
}

sub normalize_bff_individual {
    my ($self, $record) = @_;
    return $record if $self->{method_ori} && $self->{method_ori} ne $self->{method};
    return $record unless ref($record) eq 'HASH';
    die "Beacon individual has both measures and measurements. Supply only one collection.\n"
      if exists $record->{measures} && exists $record->{measurements};
    return $record unless exists $record->{measures} || exists $record->{measurements};
    my $items = $record->{measurements} // $record->{measures};
    die "Beacon measurements must be an array.\n" unless ref($items) eq 'ARRAY';
    my $normalized;
    for my $i (0 .. $#$items) {
        my $item = $items->[$i];
        die "Expected a Beacon measurement object.\n" unless ref($item) eq 'HASH';
        my $value = $item->{measurementValue};
        next unless ref($value) eq 'HASH' && exists $value->{value} && exists $value->{unit}
          && !exists $value->{quantity} && !exists $value->{typedQuantities};
        if (exists $value->{_referenceRange}) {
            die "Beacon measurement has both referenceRange and _referenceRange.\n"
              if exists $value->{referenceRange};
            my %copy = %$value;
            $copy{referenceRange} = delete $copy{_referenceRange};
            $value = \%copy;
        }
        $normalized //= [@$items];
        $normalized->[$i] = { %$item, measurementValue => { quantity => $value } };
    }
    return $record unless $normalized || exists $record->{measures};
    my %copy = (%$record, measurements => $normalized // $items);
    delete $copy{measures};
    return \%copy;
}

# Only the old individual schema uses "measures". Both biosample schemas
# call this collection "measurements".
sub _record_v200 {
    my ( $entity, $record ) = @_;
    return $record unless $entity eq 'individuals' && exists $record->{measurements};
    my %copy = %$record;
    $copy{measures} = delete $copy{measurements};
    return \%copy;
}

# Only visit schema fields. In particular, do not rename a key inside info,
# a copy of the input record, or a complex value's typedQuantities.
my %TIME_FIELDS = (
    diseases                  => ['ageOfOnset'],
    exposures                 => ['ageAtExposure'],
    interventionsOrProcedures => ['ageAtProcedure'],
    measurements              => ['observationMoment'],
    phenotypicFeatures        => [qw(onset resolution)],
    treatments                => ['ageAtOnset'],
);
my %TIME_WRAPPER = map { $_ => 1 } qw(age ageRange gestationalAge timestamp interval ontologyClass);

sub _time {
    my ($time) = @_;
    return $time unless ref($time) eq 'HASH' && keys %$time == 1;
    my ($key) = keys %$time;
    return $TIME_WRAPPER{$key} ? $time->{$key} : $time;
}

sub _procedure {
    my ($procedure) = @_;
    return $procedure unless ref($procedure) eq 'HASH' && exists $procedure->{ageAtProcedure};
    return { %$procedure, ageAtProcedure => _time( $procedure->{ageAtProcedure} ) };
}

sub _unit {
    my ($unit) = @_;
    return $unit unless ref($unit) eq 'HASH' && !defined $unit->{id}
      && defined $unit->{label} && length $unit->{label};
    # A source label alone does not establish a UCUM code.
    require Mojo::Util;
    return { %$unit, id => 'LOCAL:unit.' . Mojo::Util::url_escape(encode_utf8($unit->{label})) };
}

sub _measurement_value {
    my ($value) = @_;
    return $value unless ref($value) eq 'HASH' && keys %$value == 1
      && ref($value->{quantity}) eq 'HASH';
    my %quantity = %{ $value->{quantity} };
    $quantity{unit} = _unit($quantity{unit}) if exists $quantity{unit};
    my $range = $quantity{referenceRange};
    return \%quantity unless ref($range) eq 'HASH';
    if ( defined $range->{low} && defined $range->{high} && defined $range->{unit} ) {
        $quantity{referenceRange} = { %$range, unit => _unit($range->{unit}) };
    }
    else {
        # Beacon 2.3 requires both bounds and a unit. Keep partial source
        # intervals separately; a unit-only placeholder is not an interval.
        delete $quantity{referenceRange};
        $quantity{_referenceRange} = $range if defined $range->{low} || defined $range->{high};
    }
    return \%quantity;
}

sub _event {
    my ( $collection, $event ) = @_;
    my %copy = %$event;
    for my $field ( @{ $TIME_FIELDS{$collection} } ) {
        $copy{$field} = _time( $copy{$field} ) if exists $copy{$field};
    }
    if ( $collection eq 'measurements' ) {
        $copy{measurementValue} = _measurement_value( $copy{measurementValue} )
          if exists $copy{measurementValue};
        $copy{procedure} = _procedure( $copy{procedure} ) if exists $copy{procedure};
    }
    return \%copy;
}

sub _record_v230 {
    my ( $entity, $record ) = @_;
    my %copy = %$record;
    $copy{obtentionProcedure} = _procedure( $copy{obtentionProcedure} )
      if $entity eq 'biosamples' && exists $copy{obtentionProcedure};
    for my $key (keys %TIME_FIELDS) {
        next unless ref($copy{$key}) eq 'ARRAY';
        $copy{$key} = [ map { _event( $key, $_ ) } @{ $copy{$key} } ];
    }
    return \%copy;
}

1;
