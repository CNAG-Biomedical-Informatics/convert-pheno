package Convert::Pheno::ClinicalCDM::I2B2;

use strict;
use warnings;

use Exporter 'import';
use Storable qw(dclone);

use Convert::Pheno::Audit::ClinicalCDM;
use Convert::Pheno::ClinicalCDM::Util qw(
  coded_term
  date_value
  first_value
  first_named_value
  map_sex
  numeric_value
  row_visit
  source_term
  table_rows
  timestamp_value
);
use Convert::Pheno::Utils::Default qw(get_defaults);

our @EXPORT_OK = qw(map_i2b2_individual);

my $DEFAULT = get_defaults();
my @numbers = qw(NVAL_NUM NUMERIC_VALUE);
my @units = qw(UNITS_CD UNIT);
my @texts = qw(TVAL_CHAR TEXT_VALUE);
my @dates = qw(START_DATE OBS_DATE);

sub map_i2b2_individual {
    my ( $self, $record ) = @_;
    my $patient = $record->{patient};
    my $individual = {
        id  => "$record->{personId}",
        sex => map_sex(
            first_value( $patient, qw(SEX_CD SEX GENDER_CD GENDER) )
        ),
    };

    my $birth = timestamp_value(
        first_value( $patient, qw(BIRTH_DATE BIRTHDATE DATE_OF_BIRTH) )
    );
    $individual->{info}{phenopacket}{dateOfBirth} = $birth
      if defined $birth;

    my $death = timestamp_value(
        first_value( $patient, qw(DEATH_DATE DEATH_DATE_TIME DOD) )
    );
    if ( defined $death ) {
        $individual->{info}{phenopacket}{vitalStatus} = {
            status      => 'DECEASED',
            timeOfDeath => { timestamp => $death },
        };
    }

    my $audit = Convert::Pheno::Audit::ClinicalCDM->new( $self, $record, $individual );
    $audit->date( 'PATIENT_DIMENSION', $patient, 'info.phenopacket.vitalStatus.timeOfDeath.timestamp',
        $death, qw(DEATH_DATE DEATH_DATE_TIME DOD) ) if $audit;
    my ( @diseases, @procedures, @measurements, @treatments, @features );
    my $table = 'OBSERVATION_FACT';
    for my $row ( @{ table_rows( $record, $table ) } ) {
        my ( $field, $code ) = first_named_value( $row, qw(CONCEPT_CD CONCEPT_CODE) );
        if ( !defined $code ) {
            $audit->skipped( $table, 'No event mapping', 'Missing concept code' ) if $audit;
            next;
        }
        my $concept = $record->{concepts}{$code} || {};
        my $label = first_value(
            $concept,
            qw(NAME_CHAR CONCEPT_NAME NAME DESCRIPTION)
        );
        my $term = coded_term(
            model => 'i2b2',
            kind  => 'Concept',
            code  => $code,
            label => $label,
        );
        my $prefix = _concept_prefix($code);
        my $valtype = uc( first_value( $row, qw(VALTYPE_CD VALUETYPE_CD) ) // q{} );
        my $modifier = first_value( $row, qw(MODIFIER_CD) ) // '@';
        my $visit = row_visit( $record, $row, model => 'i2b2' );

        # i2b2 modifier rows describe attributes of the base observation;
        # they are not independent clinical events. Preserve them in source
        # provenance without duplicating the BFF event.
        if ( $modifier ne '@' ) {
            $audit->{report}->records( $table, 'Modifier', 1, 0,
                excluded => 1, note => 'A modifier is not a separate event' ) if $audit;
            next;
        }

        if ( $valtype eq 'N' || $prefix eq 'LOINC' ) {
            my $value = _measurement_value($row);
            if ( !$value ) {
                $audit->skipped( $table, 'measurements', 'No numeric or text result' ) if $audit;
                next;
            }
            my $measure = {
                assayCode        => $term,
                measurementValue => $value,
            };
            my $date = date_value( first_value( $row, @dates ) );
            $measure->{date} = $date if defined $date;
            $measure->{_visit} = $visit if $visit;
            push @measurements, $measure;
            if ( $audit ) {
                $audit->event( $table, $row, 'measurements', $measure, $field, $code, 'assayCode' );
                $audit->measurement( $table, $row, $value, \@numbers, \@units, \@texts );
                $audit->date( $table, $row, 'measurements.date', $date, @dates );
            }
            next;
        }

        if ( _is_medication_prefix($prefix) ) {
            my $treatment = { treatmentCode => $term };
            $treatment->{_visit} = $visit if $visit;
            push @treatments, $treatment;
            $audit->event( $table, $row, 'treatments', $treatment, $field, $code, 'treatmentCode' ) if $audit;
            next;
        }

        if ( _is_procedure_prefix($prefix) ) {
            my $procedure = { procedureCode => $term };
            my $date = date_value( first_value( $row, @dates ) );
            $procedure->{dateOfProcedure} = $date if defined $date;
            $procedure->{_visit} = $visit if $visit;
            push @procedures, $procedure;
            if ( $audit ) {
                $audit->event( $table, $row, 'interventionsOrProcedures', $procedure, $field, $code, 'procedureCode' );
                $audit->date( $table, $row, 'interventionsOrProcedures.dateOfProcedure', $date, @dates );
            }
            next;
        }

        if ( _is_diagnosis_prefix($prefix) ) {
            my $disease = { diseaseCode => $term };
            $disease->{_visit} = $visit if $visit;
            push @diseases, $disease;
            $audit->event( $table, $row, 'diseases', $disease, $field, $code, 'diseaseCode' ) if $audit;
            next;
        }

        my $feature = { featureType => $term };
        $feature->{_visit} = $visit if $visit;
        push @features, $feature;
        $audit->event( $table, $row, 'phenotypicFeatures', $feature, $field, $code, 'featureType' ) if $audit;
    }

    $individual->{diseases}                  = \@diseases   if @diseases;
    $individual->{interventionsOrProcedures} = \@procedures if @procedures;
    $individual->{measurements}              = \@measurements   if @measurements;
    $individual->{treatments}                = \@treatments if @treatments;
    $individual->{phenotypicFeatures}        = \@features   if @features;

    if ( $self->{source_info} // 1 ) {
        $individual->{info}{i2b2} = {
            patient => dclone($patient),
            tables  => dclone( $record->{tables} ),
        };
    }
    $individual->{info}{convertPheno} = $self->{convertPheno}
      if !$self->{test} && defined $self->{convertPheno};
    return $individual;
}

sub _measurement_value {
    my ($row) = @_;
    my $number = numeric_value( $row, @numbers );
    if ( defined $number ) {
        my $unit_label = first_value( $row, @units );
        my $unit = defined $unit_label
          ? source_term( 'i2b2', 'Unit', $unit_label, $unit_label )
          : dclone( $DEFAULT->{ontology_term} );
        return { quantity => { value => $number, unit => $unit } };
    }
    my $text = first_value( $row, @texts );
    return unless defined $text;
    return source_term( 'i2b2', 'Result', $text, $text );
}

sub _concept_prefix {
    my ($code) = @_;
    my ($prefix) = split /:/, $code, 2;
    $prefix = uc( $prefix // q{} );
    $prefix =~ s/[^A-Z0-9]+//g;
    return $prefix;
}

sub _is_diagnosis_prefix {
    my ($prefix) = @_;
    return $prefix =~ /\A(?:ICD9|ICD9CM|ICD10|ICD10CM|ICD11|SNOMED|SNOMEDCT|DX)\z/;
}

sub _is_procedure_prefix {
    my ($prefix) = @_;
    return $prefix =~ /\A(?:CPT|CPT4|HCPCS|ICD10PCS|ICD9PROC|PROC|PX)\z/;
}

sub _is_medication_prefix {
    my ($prefix) = @_;
    return $prefix =~ /\A(?:RXNORM|NDC|MED|MEDICATION|DRUG)\z/;
}

1;
