package Convert::Pheno::Audit::Conversion;

use strict;
use warnings;
use JSON::XS ();
use Scalar::Util qw(looks_like_number refaddr);

# One accumulator per mapping stage. Keys are mapping paths, column names
# and reasons, never source values, patient identifiers or array indices.
sub new {
    my ( $class, $stage, $entities, $examples ) = @_;
    my %requested = map { $_ => 1 } @{ $entities || [] };
    $requested{individuals} = 1 unless %requested;
    return bless { stage => $stage, requested => \%requested, records => {}, checks => {},
        examples => $examples }, $class;
}

# A derived entity can require individuals internally without writing them.
sub for_entity {
    my ( $self, $entity ) = @_;
    return $self->{requested}{$entity} ? $self : undef;
}

my %embedded_field = (
    biosampleStatus => 'materialSample',
    sampleOriginType => 'sampleType',
    sampleOriginDetail => 'sampledTissue',
    'obtentionProcedure.procedureCode' => 'procedure.code',
);

# Match biosample_to_phenopacket in the individuals-only view. Prefer the
# separate collection when requested, so a sample is never counted twice.
sub sample_target {
    my ( $self, $field ) = @_;
    my $base = 'biosamples';
    unless ( $self->for_entity('biosamples') ) {
        return unless $self->for_entity('individuals');
        $base = 'info.phenopacket.biosamples';
        $field = $embedded_field{$field} // $field if defined $field;
    }
    return defined $field ? "$base.$field" : $base;
}

# Record a limit only after seeing another row, not on an exact-size input.
sub truncated {
    my ( $self, $source, $limit ) = @_;
    $self->{truncated}{$source} = 0 + $limit;
}

sub records {
    my ( $self, $source, $target, $input, $written, %arg ) = @_;
    return unless $input || $written;
    my $row = $self->{records}{"$source\t$target"} ||= {
        source => $source, target => $target,
        input => 0, written => 0, excluded => 0, skipped => 0,
    };
    $row->{input}    += $input;
    $row->{written}  += $written;
    $row->{excluded} += $arg{excluded} // 0;
    $row->{skipped}  += $arg{skipped} // 0;
    $row->{notes}{ $arg{note} } = 1 if $arg{note};
}

sub check {
    my ( $self, $kind, $source, $target, $status, $reason, $count ) = @_;
    my $key = join "\t", $kind, $source, $target, $status, $reason;
    my $row = $self->{checks}{$key} ||= {
        kind => $kind, source => $source, target => $target,
        status => $status, reason => $reason, count => 0,
    };
    $row->{count} += $count // 1;
    return $row;
}

# Sample only when both sides are known in the mapper. The optional local
# preview is shared across stages and never becomes part of summary().
sub pair {
    my ( $self, $kind, $source, $target, $input, $output, $status, $reason, $count ) = @_;
    my $row = $self->check( $kind, $source, $target, $status, $reason, $count );
    my $examples = $self->{examples};
    return $row unless $examples && $row->{count} == ($count // 1) && keys(%$examples) < 200;

    # Work on copies: stringifying a numeric input slot can change its JSON type.
    # Never serialize an arbitrary source record as a field example.
    my %pair;
    for my $side (qw(input output)) {
        my $value = $side eq 'input' ? $input : $output;
        if ( ref($value) eq 'HASH' ) {
            return $row unless defined $value->{id} || defined $value->{label};
            my ($id, $label) = @{$value}{qw(id label)};
            return $row if ref $id || ref $label;
            $value = defined $id && length $id ? $id : $label;
            $pair{$side . 'Note'} = "$label"
              if defined $label && $label ne $value && length($label) <= 160;
        }
        $value = $value ? 'true' : 'false' if JSON::XS::is_bool($value);
        return $row if ref $value || (defined $value && length($value) > 160);
        $pair{$side} = defined $value ? "$value" : undef;
    }
    $examples->{refaddr($row)} = \%pair;
    return $row;
}

# Compare the actual fields, including legitimate zeroes and values equal to
# a placeholder. A default is identified by its mapping branch, not its value.
sub copied {
    my ( $self, $source, $target, $input, $output, $fallback ) = @_;
    # JSON booleans can overload eq so that false compares equal to ''.
    my ( $status, $reason ) =
        !defined $input || !length "$input" || "$input" eq '\N'
        ? ( $fallback && defined $output && length $output
            ? ( 'defaulted', $fallback ) : ( 'missing', 'No source value' ) )
      : !defined $output || !length "$output"
        ? ( 'lost', 'Source value absent from output' )
      : "$input" ne "$output"
        ? ( 'changed', 'Copied value differs from source' )
      : ( 'preserved', 'Value copied' );
    $self->pair( 'field', $source, $target, $input, $output, $status, $reason );
}

sub source_term {
    my ( $self, $source, $target, $input, $term, $local ) = @_;
    $self->pair( 'terminology', $source, $target, $input, $term,
        $local ? ('derived_id', 'Local ID from the source value; no lookup')
               : ('source_code', 'Code supplied by the source; no lookup') );
}

sub quantity {
    my ( $self, $source, $target, $input, $output, $fallback ) = @_;
    # Formatting a decimal (e.g. 4.00 -> 4) is not a change in value.
    return $self->copied( $source, $target, $input, $output, $fallback )
      unless defined $input && defined $output && looks_like_number($input) && looks_like_number($output);
    $self->pair( 'field', $source, $target, $input, $output, $input == $output
        ? ( 'preserved', 'Numeric value retained' ) : ( 'changed', 'Numeric value differs from source' ) );
}

sub date {
    my ( $self, $source, $target, $input, $output ) = @_;
    return unless defined $input && length "$input";
    $self->pair( 'field', $source, $target, $input, $output,
        !defined $output ? ( 'unmapped', 'Date not mapped' )
      : "$input" eq "$output" ? ( 'preserved', 'Date copied' )
      : ( 'transformed', 'Converted to the target date format' ) );
}

sub person_link {
    my ( $self, $source, $target, $input, $output ) = @_;
    $self->pair( 'relationship', $source, $target, $input, $output,
        !defined $input || !length "$input" ? ( 'missing', 'No source person ID' )
      : !defined $output || !length "$output" ? ( 'lost', 'Missing person ID in output' )
      : "$input" ne "$output" ? ( 'mismatch', 'Different person IDs' )
      : ( 'linked', 'Person IDs match' ) );
}

sub summary {
    my ($self) = @_;
    my @records;
    # Show the person count before the attached clinical events.
    my $person = qr/^(?:individuals\t|[^\t]+\tindividuals$)/;
    for my $key ( sort { ($b =~ $person) <=> ($a =~ $person) || $a cmp $b } keys %{ $self->{records} } ) {
        my %record = %{ $self->{records}{$key} };
        my $notes = delete $record{notes};
        $record{note} = join '; ', sort keys %$notes if $notes;
        push @records, \%record;
    }
    my @checks = map { $self->{checks}{$_} } sort keys %{ $self->{checks} };
    my %counts;
    for my $check (@checks) {
        $counts{ $check->{kind} }{ $check->{status} } += $check->{count};
    }
    my $stage = {
        stage   => $self->{stage},
        records => \@records,
        checks  => \@checks,
        counts  => \%counts,
    };
    $stage->{truncated} = $self->{truncated} if $self->{truncated};
    # Assigning a reviewed term or deriving an ID from free text does not
    # constitute an attempted vocabulary lookup.
    my $terms = $counts{terminology} || {};
    my $attempted = 0;
    $attempted += $terms->{$_} // 0 for qw(resolved unresolved ambiguous ineligible);
    $stage->{resolution} = { attempted => $attempted, resolved => $terms->{resolved} // 0 }
      if $attempted;
    return $stage;
}

1;
