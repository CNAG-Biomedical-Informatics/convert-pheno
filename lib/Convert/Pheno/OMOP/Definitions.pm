package Convert::Pheno::OMOP::Definitions;

use strict;
use warnings;
use Exporter 'import';
use Convert::Pheno::Operations qw(version_option);
our @EXPORT_OK = qw(omop_integer_id omop_calendar_date MAX_OMOP_INTEGER omop_headers_for omop_55_columns
    measurement_operator measurement_operator_id);
our @EXPORT =
  qw(@omop_array_tables @omop_essential_tables @omop_supported_tables @stream_ram_memory_tables);

use constant MAX_OMOP_INTEGER => 2_147_483_647;

# OMOP "Meas Value Operator" concepts qualify the reported result, not
# the laboratory's reference range. Keep a single mapping for both directions.
my %operator = (4171756 => '<', 4171754 => '<=', 4172703 => '=', 4171755 => '>=', 4172704 => '>');
my %operator_id = map { $operator{$_} => 0 + $_ } keys %operator;

sub measurement_operator {
    # Hash keys stringify their argument. Do not change the original OMOP row.
    my ($id) = @_;
    return $operator{$id // ''};
}

sub measurement_operator_id {
    my ($symbol) = @_;
    return $operator_id{$symbol // ''};
}

sub omop_integer_id {
    my ($id) = @_;
    # Only reuse an ID if converting to a signed CDM integer is lossless.
    # For example, "001", "1.0" and "1e0" are distinct from "1".
    return undef unless defined $id && !ref $id && $id =~ /\A(?:0|-?[1-9][0-9]{0,9})\z/;
    return undef if $id > MAX_OMOP_INTEGER || $id < -2_147_483_648;
    return 0 + $id;
}

sub omop_calendar_date {
    my ($moment) = @_;
    return undef unless defined $moment && !ref($moment)
        && $moment =~ /\A(\d{4}-\d{2}-\d{2})(?:T|\s|\z)/;
    return $1;
}

our @omop_array_tables = qw(
  MEASUREMENT
  OBSERVATION
  CONDITION_OCCURRENCE
  PROCEDURE_OCCURRENCE
  DRUG_EXPOSURE
  SPECIMEN
  VISIT_OCCURRENCE
);

our @omop_essential_tables = qw(
  CONCEPT
  CONDITION_OCCURRENCE
  PERSON
  PROCEDURE_OCCURRENCE
  MEASUREMENT
  OBSERVATION
  DRUG_EXPOSURE
  VISIT_OCCURRENCE
);

our @omop_supported_tables = (
    @omop_essential_tables,
    qw(SPECIMEN CDM_SOURCE)
);

my $headers54 = {
    "CDM_SOURCE" => [qw(
        cdm_source_name cdm_source_abbreviation cdm_holder source_description
        source_documentation_reference cdm_etl_reference source_release_date
        cdm_release_date cdm_version cdm_version_concept_id vocabulary_version
    )],
    "CONCEPT" => [
        'concept_id',
        'concept_name',
        'domain_id',
        'vocabulary_id',
        'concept_class_id',
        'standard_concept',
        'concept_code',
        'valid_start_date',
        'valid_end_date',
        'invalid_reason',
    ],
    "CONDITION_OCCURRENCE" => [
        'condition_occurrence_id',
        'person_id',
        'condition_concept_id',
        'condition_start_date',
        'condition_start_datetime',
        'condition_end_date',
        'condition_end_datetime',
        'condition_type_concept_id',
        'condition_status_concept_id',
        'stop_reason',
        'provider_id',
        'visit_occurrence_id',
        'visit_detail_id',
        'condition_source_value',
        'condition_source_concept_id',
        'condition_status_source_value',
    ],
    "DRUG_EXPOSURE" => [
        'drug_exposure_id',
        'person_id',
        'drug_concept_id',
        'drug_exposure_start_date',
        'drug_exposure_start_datetime',
        'drug_exposure_end_date',
        'drug_exposure_end_datetime',
        'verbatim_end_date',
        'drug_type_concept_id',
        'stop_reason',
        'refills',
        'quantity',
        'days_supply',
        'sig',
        'route_concept_id',
        'lot_number',
        'provider_id',
        'visit_occurrence_id',
        'visit_detail_id',
        'drug_source_value',
        'drug_source_concept_id',
        'route_source_value',
        'dose_unit_source_value',
    ],
    "MEASUREMENT" => [
        'measurement_id',
        'person_id',
        'measurement_concept_id',
        'measurement_date',
        'measurement_datetime',
        'measurement_time',
        'measurement_type_concept_id',
        'operator_concept_id',
        'value_as_number',
        'value_as_concept_id',
        'unit_concept_id',
        'range_low',
        'range_high',
        'provider_id',
        'visit_occurrence_id',
        'visit_detail_id',
        'measurement_source_value',
        'measurement_source_concept_id',
        'unit_source_value',
        'unit_source_concept_id',
        'value_source_value',
        'measurement_event_id',
        'meas_event_field_concept_id',
    ],
    "OBSERVATION" => [
        'observation_id',
        'person_id',
        'observation_concept_id',
        'observation_date',
        'observation_datetime',
        'observation_type_concept_id',
        'value_as_number',
        'value_as_string',
        'value_as_concept_id',
        'qualifier_concept_id',
        'unit_concept_id',
        'provider_id',
        'visit_occurrence_id',
        'visit_detail_id',
        'observation_source_value',
        'observation_source_concept_id',
        'unit_source_value',
        'qualifier_source_value',
        'value_source_value',
        'observation_event_id',
        'obs_event_field_concept_id',
    ],
    "PERSON" => [
        'person_id',
        'gender_concept_id',
        'year_of_birth',
        'month_of_birth',
        'day_of_birth',
        'birth_datetime',
        'race_concept_id',
        'ethnicity_concept_id',
        'location_id',
        'provider_id',
        'care_site_id',
        'person_source_value',
        'gender_source_value',
        'gender_source_concept_id',
        'race_source_value',
        'race_source_concept_id',
        'ethnicity_source_value',
        'ethnicity_source_concept_id',
    ],
    "PROCEDURE_OCCURRENCE" => [
        'procedure_occurrence_id',
        'person_id',
        'procedure_concept_id',
        'procedure_date',
        'procedure_datetime',
        'procedure_end_date',
        'procedure_end_datetime',
        'procedure_type_concept_id',
        'modifier_concept_id',
        'quantity',
        'provider_id',
        'visit_occurrence_id',
        'visit_detail_id',
        'procedure_source_value',
        'procedure_source_concept_id',
        'modifier_source_value',
    ],
    "SPECIMEN" => [
        'specimen_id',
        'person_id',
        'specimen_concept_id',
        'specimen_type_concept_id',
        'specimen_date',
        'specimen_datetime',
        'quantity',
        'unit_concept_id',
        'anatomic_site_concept_id',
        'disease_status_concept_id',
        'specimen_source_id',
        'specimen_source_value',
        'unit_source_value',
        'anatomic_site_source_value',
        'disease_status_source_value',
    ],
    "VISIT_OCCURRENCE" => [
        'visit_occurrence_id',
        'person_id',
        'visit_concept_id',
        'visit_start_date',
        'visit_start_datetime',
        'visit_end_date',
        'visit_end_datetime',
        'visit_type_concept_id',
        'provider_id',
        'care_site_id',
        'visit_source_value',
        'visit_source_concept_id',
        'admitted_from_concept_id',
        'admitted_from_source_value',
        'discharged_to_concept_id',
        'discharged_to_source_value',
        'preceding_visit_occurrence_id',
    ],
};

our @stream_ram_memory_tables = qw/CONCEPT PERSON VISIT_OCCURRENCE CDM_SOURCE/;

# OHDSI 5.5 adds optional columns to these four supported tables. Keep the
# insertion points explicit: CSV column order follows the published DDL.
my %after = (
    CDM_SOURCE => { source_release_date => ['cdm_release_identifier'] },
    MEASUREMENT => { value_source_value => ['value_as_source_concept_id'] },
    OBSERVATION => {
        value_as_concept_id => ['value_as_date'],
        unit_source_value   => ['unit_source_concept_id'],
        value_source_value  => ['value_as_source_concept_id'],
    },
    SPECIMEN => { disease_status_source_value => [qw(visit_occurrence_id visit_detail_id)] },
);
my %headers55 = %$headers54;
my %added;
for my $table (keys %after) {
    $headers55{$table} = [ map { $_, @{ $after{$table}{$_} || [] } } @{ $headers54->{$table} } ];
    $added{$table} = [ sort map { @$_ } values %{ $after{$table} } ];
}

sub omop_55_columns {
    return $added{$_[0]} || [];
}

sub omop_headers_for {
    my $version = $_[0] // version_option('omop', 'output_version')->{default};
    return $headers54 if $version eq '5.4';
    return \%headers55 if $version eq '5.5';
    die "Unsupported OMOP output version <$version>\n";
}

1;
