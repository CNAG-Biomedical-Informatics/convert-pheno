package Convert::Pheno::OMOP::ToBFF::Biosamples;

use strict;
use warnings;
use autodie;

use Exporter 'import';
use Convert::Pheno::Mapping::Shared qw(get_age_from_date_and_birthday map2ohdsi map_omop_visit_occurrence);
use Convert::Pheno::Utils::Default qw(get_defaults);
use Convert::Pheno::Utils::Scalar qw(as_number);
use Convert::Pheno::Audit::OMOP qw(check_specimen);

our @EXPORT_OK = qw(extract_participant_biosamples map_specimen_to_biosample);

my $DEFAULT = get_defaults();

sub extract_participant_biosamples {
    my ( $self, $participant, $individual ) = @_;
    my $table = 'SPECIMEN';

    return []
      unless exists $participant->{$table}
      && ref( $participant->{$table} ) eq 'ARRAY';

    my $individual_id =
        defined $individual
      && ref($individual) eq 'HASH'
      && defined $individual->{id}
      ? $individual->{id}
      : _stringify_if_defined( $participant->{PERSON}{person_id} );

    my @biosamples;
    for my $specimen ( @{ $participant->{$table} } ) {
        push @biosamples,
          map_specimen_to_biosample( $self, $specimen, $participant->{PERSON}, $individual_id );
        check_specimen( $self->{_report}, $specimen, $biosamples[-1], $self ) if $self->{_report};
    }
    $self->{_report}->records( 'SPECIMEN', 'biosamples', scalar @{ $participant->{$table} },
        scalar @biosamples ) if $self->{_report};

    return \@biosamples;
}

sub map_specimen_to_biosample {
    my ( $self, $specimen, $person, $individual_id ) = @_;
    my $ohdsi_dict = $self->{data_ohdsi_dict};

    my $biosample = {
        id               => _stringify_if_defined( $specimen->{specimen_id} ),
        biosampleStatus  => $DEFAULT->{ontology_term},
        sampleOriginType => _map_concept_or_default(
            $self,
            $ohdsi_dict,
            $specimen->{specimen_concept_id},
        ),
    };
    $biosample->{info}{SPECIMEN}{OMOP_columns} = $specimen if _source_info_enabled($self);
    $biosample->{individualId} = $individual_id if defined $individual_id;

    if ( $self->{visit_occurrence} && _has_value($specimen->{visit_occurrence_id}) ) {
        my $visit = map_omop_visit_occurrence({
            self => $self, ohdsi_dict => $ohdsi_dict,
            person_id => $specimen->{person_id},
            visit_occurrence_id => $specimen->{visit_occurrence_id},
        });
        if ($visit) {
            $visit->{detail_id} = $specimen->{visit_detail_id}
              if _has_value($specimen->{visit_detail_id}) && $specimen->{visit_detail_id};
            $biosample->{_visit} = $visit;
        }
    }

    if ( _has_value( $specimen->{specimen_date} ) ) {
        $biosample->{collectionDate} = $specimen->{specimen_date};

        my $collection_moment = get_age_from_date_and_birthday(
            {
                date      => $specimen->{specimen_date},
                birth_day => $person->{birth_datetime},
            }
        );
        $biosample->{collectionMoment} = $collection_moment
          if defined $collection_moment;
    }

    my $sample_origin_detail = _map_concept(
        $self,
        $ohdsi_dict,
        $specimen->{anatomic_site_concept_id},
    );
    $biosample->{sampleOriginDetail} = $sample_origin_detail
      if defined $sample_origin_detail;

    my $obtention_procedure = _map_concept(
        $self,
        $ohdsi_dict,
        $specimen->{specimen_type_concept_id},
    );
    if ( defined $obtention_procedure ) {
        $biosample->{obtentionProcedure} = {
            procedureCode => $obtention_procedure,
        };
    }

    my $histological_diagnosis = _map_concept(
        $self,
        $ohdsi_dict,
        $specimen->{disease_status_concept_id},
    );
    $biosample->{histologicalDiagnosis} = $histological_diagnosis
      if defined $histological_diagnosis;

    my $measurement = _map_specimen_quantity_measurement( $self, $ohdsi_dict, $specimen );
    $biosample->{measurements} = [$measurement] if defined $measurement;

    unless ( $self->{test} ) {
        $biosample->{info}{convertPheno} = $self->{convertPheno};
    }

    return $biosample;
}

sub _map_specimen_quantity_measurement {
    my ( $self, $ohdsi_dict, $specimen ) = @_;
    my $quantity = as_number( $specimen->{quantity}, 'SPECIMEN.quantity' );
    return unless defined $quantity;

    my $unit = _map_concept( $self, $ohdsi_dict, $specimen->{unit_concept_id} )
      || _unit_from_source_value( $specimen->{unit_source_value} )
      || $DEFAULT->{ontology_term};

    # OMOP SPECIMEN has quantity and unit fields but no measurement_concept_id.
    # Use a valid CURIE that explicitly identifies the OMOP source field instead
    # of pretending that specimen_concept_id or specimen_type_concept_id is an assay.
    return {
        assayCode => {
            id    => 'OMOP:SPECIMEN.quantity',
            label => 'Specimen quantity',
        },
        measurementValue => {
            quantity => {
                value => $quantity,
                unit  => $unit,
            },
        },
    };
}

sub _map_concept_or_default {
    my ( $self, $ohdsi_dict, $concept_id ) = @_;
    my $mapped = _map_concept( $self, $ohdsi_dict, $concept_id );
    return defined $mapped ? $mapped : $DEFAULT->{ontology_term};
}

sub _source_info_enabled {
    my ($self) = @_;
    return !exists $self->{source_info} || $self->{source_info};
}

sub _map_concept {
    my ( $self, $ohdsi_dict, $concept_id ) = @_;
    return unless _has_concept_id($concept_id);

    return map2ohdsi(
        {
            ohdsi_dict => $ohdsi_dict,
            concept_id => $concept_id,
            self       => $self,
        }
    );
}

sub _has_concept_id {
    my ($value) = @_;
    return 0 unless _has_value($value);
    return 0 if $value =~ /\A0+\z/;
    return 1;
}

sub _has_value {
    my ($value) = @_;
    return 0 unless defined $value;
    return 0 if ref $value;
    return 0 if $value eq q{};
    return 0 if $value eq '\\N';
    return 1;
}

sub _unit_from_source_value {
    my ($value) = @_;
    return unless _has_value($value);
    return {
        id    => $DEFAULT->{ontology_term}{id},
        label => $value,
    };
}

sub _stringify_if_defined {
    my ($value) = @_;
    return unless defined $value;
    return qq{$value};
}

1;
