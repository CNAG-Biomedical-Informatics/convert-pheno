package Convert::Pheno::Utils::Scalar;

use strict;
use warnings;
use Exporter 'import';
use POSIX qw(isfinite);
use Scalar::Util qw(looks_like_number);

our @EXPORT_OK = qw(as_number decimal_number quantity_value);

sub as_number {
    # Only formats that allow a decimal comma use this entry point.
    my ( $value, $field ) = @_;
    return decimal_number($value, $field, 1);
}

sub decimal_number {
    # Work on a copy: even a string comparison on $_[0] can change how
    # JSON::XS encodes the caller's original scalar.
    my ( $value, $field, $allow_comma ) = @_;
    return undef if !defined $value || ref $value;
    unless ( looks_like_number($value) ) {
        return undef unless $allow_comma && $value =~ tr/,/./ && looks_like_number($value);
    }
    my $number = 0 + $value;
    die "Expected a finite number in <$field>.\n" unless isfinite($number);
    return $number;
}

sub quantity_value {
    my ( $value, $field ) = @_;
    return undef if !defined $value || $value eq '' || $value eq '\\N';
    return as_number( $value, $field ) // die "Expected a number in <$field>.\n";
}

1;
