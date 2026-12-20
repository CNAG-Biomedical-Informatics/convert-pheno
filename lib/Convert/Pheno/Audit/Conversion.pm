package Convert::Pheno::Audit::Conversion;

use strict;
use warnings;
use JSON::XS ();
use Scalar::Util qw(refaddr);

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

sub summary {
    my ($self) = @_;
    my @records;
    # Show the person count before the attached clinical events.
    my $person = qr/^(?:individuals|PERSON|Person fragments|COMPOSITION|Source rows|ODM subjects)\t/;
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
