package Convert::Pheno::Tabular::Record;

use strict;
use warnings;
use autodie;
use Scalar::Util qw(blessed);

sub new {
    my ( $class, $arg ) = @_;
    my $raw = $arg->{raw} || {};
    my $dict = $arg->{redcap_dict};
    my $self = {
        source      => $arg->{source},
        raw         => { %{$raw} },
        values      => { %{$raw} },
        redcap_dict => $dict,
        decode_choices => lc( $arg->{source} // '' ) eq 'redcap'
          && blessed($dict) && $dict->can('choice_label') ? 1 : 0,
    };
    return bless $self, $class;
}

sub raw_value {
    my ( $self, $field ) = @_;
    return $self->{raw}{$field};
}

sub value {
    my ( $self, $field ) = @_;
    my $value = $self->{values}{$field};
    return undef unless defined $value;

    # choice_label already checks for a missing field or choice list.
    return $value unless $self->{decode_choices};
    return $self->{redcap_dict}->choice_label( $field, $value ) // $value;
}

sub working_value {
    my ( $self, $field ) = @_;
    return $self->{values}{$field};
}

sub set_value {
    my ( $self, $field, $value ) = @_;
    $self->{values}{$field} = $value;
    return 1;
}

sub has_choice_labels {
    my ( $self, $field ) = @_;
    return 0 unless blessed( $self->{redcap_dict} )
      && $self->{redcap_dict}->can('has_choice_labels');
    return $self->{redcap_dict}->has_choice_labels($field);
}

sub field_meta {
    my ( $self, $field ) = @_;
    return unless blessed( $self->{redcap_dict} )
      && $self->{redcap_dict}->can('field_meta');
    return $self->{redcap_dict}->field_meta($field);
}

sub field_note {
    my ( $self, $field ) = @_;
    return unless blessed( $self->{redcap_dict} )
      && $self->{redcap_dict}->can('field_note');
    return $self->{redcap_dict}->field_note($field);
}

sub columns_snapshot {
    my ($self) = @_;
    return { %{ $self->{raw} } };
}

1;
