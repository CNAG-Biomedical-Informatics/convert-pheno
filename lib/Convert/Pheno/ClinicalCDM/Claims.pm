package Convert::Pheno::ClinicalCDM::Claims;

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

our @EXPORT_OK = qw(map_claims_individual);

my $DEFAULT = get_defaults();
my @numbers = qw(RESULT_NUM RESULT_NUMERIC RESULT_VALUE_NUM NVAL_NUM NUMERIC_RESULT OBSCLIN_RESULT_NUM OBSCLIN_RESULT_NUMERIC);
my @units = qw(RESULT_UNIT UNITS_CD UNIT NUMERIC_MODIFIER_UNIT OBSCLIN_RESULT_UNIT);
my @texts = qw(RESULT_QUAL RESULT_CHAR RESULT_TEXT TVAL_CHAR RAW_RESULT OBSCLIN_RESULT_TEXT OBSCLIN_RESULT_QUAL);

sub map_claims_individual {
    my ( $self, $record ) = @_;
    my $model = $record->{model};
    die "Claims-CDM mapping supports Sentinel and PCORnet input\n"
      unless $model eq 'sentinel' || $model eq 'pcornet';

    my $patient = $record->{patient};
    my $individual = {
        id  => "$record->{personId}",
        sex => map_sex( first_value( $patient, qw(SEX SEX_AT_BIRTH GENDER) ) ),
    };

    _map_demographics( $individual, $patient, $model );
    my $audit = Convert::Pheno::Audit::ClinicalCDM->new( $self, $record, $individual );
    _map_death( $individual, $record, $audit );
    _map_diagnoses( $individual, $record, $audit );
    _map_procedures( $individual, $record, $audit, $_ ) for qw(PROCEDURE PROCEDURES IMMUNIZATION);
    _map_labs( $individual, $record, $audit, $_ ) for qw(LAB_RESULT LAB_RESULT_CM);
    _map_observation_measures( $individual, $record, $audit );
    _map_vitals( $individual, $record, $audit, $_ ) for qw(VITAL VITAL_SIGNS);
    _map_medications( $individual, $record, $audit );
    _map_observations( $individual, $record, $audit );

    if ( $self->{source_info} // 1 ) {
        $individual->{info}{$model} = {
            patient => dclone($patient),
            tables  => dclone( $record->{tables} ),
        };
    }
    $individual->{info}{convertPheno} = $self->{convertPheno}
      if !$self->{test} && defined $self->{convertPheno};
    return $individual;
}

sub _map_demographics {
    my ( $individual, $patient, $model ) = @_;
    my $birth = timestamp_value(
        first_value( $patient, qw(BIRTH_DATE BIRTHDATE DATE_OF_BIRTH) )
    );
    $individual->{info}{phenopacket}{dateOfBirth} = $birth
      if defined $birth;

    my $ethnicity = first_value( $patient, qw(ETHNICITY ETHNIC HISPANIC) );
    if ( defined $ethnicity ) {
        my %label = (
            Y   => 'Hispanic or Latino',
            N   => 'Not Hispanic or Latino',
            OT  => 'Other',
            UN  => 'Unknown',
            NI  => 'No information',
            R   => 'Refused to answer',
        );
        $individual->{ethnicity} = source_term(
            $model,
            'Ethnicity',
            $ethnicity,
            $label{ uc($ethnicity) } // $ethnicity,
        );
    }
}

sub _map_death {
    my ( $individual, $record, $audit ) = @_;
    my $rows = table_rows( $record, qw(DEATH) );
    return unless @{$rows};

    my $status = { status => 'DECEASED' };
    my @dates = qw(DEATH_DATE DOD DATE_OF_DEATH);
    my $date = timestamp_value( first_value( $rows->[0], @dates ) );
    $status->{timeOfDeath} = { timestamp => $date } if defined $date;
    $individual->{info}{phenopacket}{vitalStatus} = $status;
    if ( $audit ) {
        my $target = 'info.phenopacket.vitalStatus';
        $audit->event( 'DEATH', $rows->[0], $target, $status );
        $audit->date( 'DEATH', $rows->[0], "$target.timeOfDeath.timestamp", $date, @dates );
        $audit->{report}->records( 'DEATH', $target, @$rows - 1, 0,
            excluded => @$rows - 1, note => 'Only the first death row is used' ) if @$rows > 1;
    }
}

sub _map_diagnoses {
    my ( $individual, $record, $audit ) = @_;
    my @diseases;
    for my $table (qw(DIAGNOSIS CONDITION)) {
        for my $row ( @{ table_rows( $record, $table ) } ) {
            my ( $field, $code ) = first_named_value(
                $row,
                $table eq 'DIAGNOSIS'
                  ? qw(DX DIAGNOSIS_CODE CODE)
                  : qw(CONDITION CONDITION_CODE DX CODE)
            );
            if ( !defined $code ) {
                $audit->skipped( $table, 'diseases' ) if $audit;
                next;
            }
            my $type = first_value(
                $row,
                $table eq 'DIAGNOSIS'
                  ? qw(DX_TYPE DX_CODETYPE CODE_TYPE)
                  : qw(CONDITION_TYPE DX_TYPE CODE_TYPE)
            );
            my $label = first_value(
                $row,
                qw(DX_NAME DIAGNOSIS_NAME CONDITION_NAME DESCRIPTION)
            );
            my $term = coded_term(
                model => $record->{model},
                kind  => 'Diagnosis',
                code  => $code,
                type  => $type,
                label => $label,
            );
            next unless $term;
            my $disease = { diseaseCode => $term };
            my $visit = row_visit( $record, $row, model => $record->{model} );
            $disease->{_visit} = $visit if $visit;
            push @diseases, $disease;
            $audit->event( $table, $row, 'diseases', $disease, $field, $code, 'diseaseCode' ) if $audit;
        }
    }
    $individual->{diseases} = \@diseases if @diseases;
}

sub _map_procedures {
    my ( $individual, $record, $audit, $table ) = @_;
    my @dates = qw(PX_DATE PROCEDURE_DATE VX_DATE ADMIN_DATE);
    for my $row ( @{ table_rows( $record, $table ) } ) {
        my ( $field, $code ) = first_named_value( $row, qw(PX PROCEDURE_CODE VX_CODE CODE) );
        if ( !defined $code ) {
            $audit->skipped( $table, 'interventionsOrProcedures' ) if $audit;
            next;
        }
        my $type = first_value(
            $row,
            qw(PX_TYPE PX_CODETYPE PROCEDURE_CODE_TYPE VX_CODE_TYPE CODE_TYPE)
        );
        my $label = first_value(
            $row,
            qw(PX_NAME PROCEDURE_NAME VX_NAME DESCRIPTION)
        );
        my $term = coded_term(
            model => $record->{model},
            kind  => 'Procedure',
            code  => $code,
            type  => $type,
            label => $label,
        );
        next unless $term;
        my $procedure = { procedureCode => $term };
        my $date = date_value( first_value( $row, @dates ) );
        $procedure->{dateOfProcedure} = $date if defined $date;
        my $visit = row_visit( $record, $row, model => $record->{model} );
        $procedure->{_visit} = $visit if $visit;
        push @{ $individual->{interventionsOrProcedures} }, $procedure;
        if ( $audit ) {
            $audit->event( $table, $row, 'interventionsOrProcedures', $procedure, $field, $code, 'procedureCode' );
            $audit->date( $table, $row, 'interventionsOrProcedures.dateOfProcedure', $date, @dates );
        }
    }
}

sub _map_labs {
    my ( $individual, $record, $audit, $table ) = @_;
    my @dates = qw(RESULT_DATE SPECIMEN_DATE LAB_DATE ORDER_DATE);
    for my $row ( @{ table_rows( $record, $table ) } ) {
        my ( $field, $code ) = first_named_value( $row, qw(LAB_LOINC LOINC LAB_NAME TEST_NAME RAW_LAB_NAME LAB_TEST_CODE) );
        if ( !defined $code ) {
            $audit->skipped( $table, 'measurements', 'No test code or name' ) if $audit;
            next;
        }
        my $label = first_value(
            $row,
            qw(RAW_LAB_NAME TEST_NAME LAB_NAME DESCRIPTION)
        );
        my $assay = coded_term(
            model => $record->{model},
            kind  => 'Laboratory',
            code  => $code,
            type  => $field eq 'LAB_LOINC' || $field eq 'LOINC' ? 'LOINC' : undef,
            label => $label,
        );
        my $value = _measurement_value($record, $row);
        if ( !$assay || !$value ) {
            $audit->skipped( $table, 'measurements', 'No usable assay or result' ) if $audit;
            next;
        }

        my $measure = {
            assayCode        => $assay,
            measurementValue => $value,
        };
        my $date = date_value( first_value( $row, @dates ) );
        $measure->{date} = $date if defined $date;
        my $visit = row_visit( $record, $row, model => $record->{model} );
        $measure->{_visit} = $visit if $visit;
        push @{ $individual->{measurements} }, $measure;
        if ( $audit ) {
            $audit->event( $table, $row, 'measurements', $measure, $field, $code, 'assayCode' );
            $audit->measurement( $table, $row, $value, \@numbers, \@units, \@texts );
            $audit->date( $table, $row, 'measurements.date', $date, @dates );
        }
    }
}

sub _measurement_value {
    my ( $record, $row ) = @_;
    my $number = numeric_value( $row, @numbers );
    if ( defined $number ) {
        my $unit_label = first_value( $row, @units );
        my $unit = defined $unit_label
          ? source_term( $record->{model}, 'Unit', $unit_label, $unit_label )
          : dclone( $DEFAULT->{ontology_term} );
        my $quantity = { value => $number, unit => $unit };
        my $low = numeric_value( $row, qw(NORM_RANGE_LOW NORMAL_LOW_C RANGE_LOW) );
        my $high = numeric_value( $row, qw(NORM_RANGE_HIGH NORMAL_HIGH_C RANGE_HIGH) );
        if ( defined $low || defined $high ) {
            my $range = { unit => dclone($unit) };
            $range->{low}  = $low  if defined $low;
            $range->{high} = $high if defined $high;
            $quantity->{referenceRange} = $range;
        }
        return { quantity => $quantity };
    }

    my $text = first_value( $row, @texts );
    return unless defined $text;
    return source_term( $record->{model}, 'Result', $text, $text );
}

sub _map_vitals {
    my ( $individual, $record, $audit, $table ) = @_;
    my @dates = qw(MEASURE_DATE VITAL_DATE OBS_DATE);
    my @definition = (
        [ [qw(HT HEIGHT)],          'LOINC:8302-2',  'Body height',             qw(HT_UNIT HEIGHT_UNIT) ],
        [ [qw(WT WEIGHT)],          'LOINC:29463-7', 'Body weight',             qw(WT_UNIT WEIGHT_UNIT) ],
        [ [qw(BMI)],                'LOINC:39156-5', 'Body mass index',          qw(BMI_UNIT) ],
        [ [qw(SYSTOLIC SBP)],       'LOINC:8480-6',  'Systolic blood pressure', qw(BP_UNIT) ],
        [ [qw(DIASTOLIC DBP)],      'LOINC:8462-4',  'Diastolic blood pressure', qw(BP_UNIT) ],
    );

    for my $row ( @{ table_rows( $record, $table ) } ) {
        my $written = 0;
        for my $definition (@definition) {
            my ( $fields, $code, $label, @unit_fields ) = @{$definition};
            my $value = numeric_value( $row, @{$fields} );
            next unless defined $value;
            my $unit_label = first_value( $row, @unit_fields );
            my $unit = defined $unit_label
              ? source_term( $record->{model}, 'Unit', $unit_label, $unit_label )
              : dclone( $DEFAULT->{ontology_term} );
            my $measure = {
                assayCode        => coded_term(
                    model => $record->{model}, kind => 'Vital',
                    code => $code, label => $label,
                ),
                measurementValue => { quantity => { value => $value, unit => $unit } },
            };
            my $date = date_value( first_value( $row, @dates ) );
            $measure->{date} = $date if defined $date;
            my $visit = row_visit( $record, $row, model => $record->{model} );
            $measure->{_visit} = $visit if $visit;
            push @{ $individual->{measurements} }, $measure;
            if ( $audit ) {
                ++$written;
                my ( $field ) = first_named_value( $row, @$fields );
                $audit->event( $table, $row, 'measurements', $measure, $field, $code, 'assayCode' );
                $audit->measurement( $table, $row, $measure->{measurementValue}, $fields, \@unit_fields );
                $audit->date( $table, $row, 'measurements.date', $date, @dates );
            }
        }
        $audit->{report}->records( $table, 'measurements', 1, $written,
            skipped => $written ? 0 : 1, note => $written ? 'One measurement per numeric vital sign'
                                                            : 'No numeric vital signs' ) if $audit;
    }
}

sub _map_medications {
    my ( $individual, $record, $audit ) = @_;
    my @treatments;
    for my $table (qw(PRESCRIBING DISPENSING MED_ADMIN INPATIENT_PHARMACY EXTERNAL_MEDS)) {
        for my $row ( @{ table_rows( $record, $table ) } ) {
            my ( $field, $code ) = first_named_value( $row, qw(RXNORM_CUI RXCUI NDC RX MEDADMIN_CODE DRUG_CODE) );
            if ( !defined $code ) {
                $audit->skipped( $table, 'treatments' ) if $audit;
                next;
            }
            my $type;
            if ( $field eq 'RXNORM_CUI' || $field eq 'RXCUI' ) {
                $type = 'RxNorm';
            }
            elsif ( $field eq 'NDC' ) {
                $type = 'NDC';
            }
            else {
                $type = first_value(
                    $row,
                    qw(RX_CODETYPE RX_TYPE MEDADMIN_TYPE DRUG_CODE_TYPE)
                );
            }
            my $label = first_value(
                $row,
                qw(RAW_RX_MED_NAME RX_NAME MEDICATION_NAME DRUG_NAME DESCRIPTION)
            );
            my $term = coded_term(
                model => $record->{model},
                kind  => 'Medication',
                code  => $code,
                type  => $type,
                label => $label,
            );
            next unless $term;
            my $treatment = { treatmentCode => $term };
            my ( $route_field, $route ) = first_named_value(
                $row,
                qw(RX_ROUTE DISPENSE_ROUTE MEDADMIN_ROUTE ROUTE)
            );
            $treatment->{routeOfAdministration} = source_term(
                $record->{model}, 'Route', $route, $route,
            ) if defined $route;
            my $visit = row_visit( $record, $row, model => $record->{model} );
            $treatment->{_visit} = $visit if $visit;
            push @treatments, $treatment;
            if ( $audit ) {
                $audit->event( $table, $row, 'treatments', $treatment, $field, $code, 'treatmentCode' );
                $audit->{report}->source_term( "$table.$route_field", 'treatments.routeOfAdministration',
                    $route, $treatment->{routeOfAdministration}, 1 ) if defined $route;
            }
        }
    }
    $individual->{treatments} = \@treatments if @treatments;
}

sub _map_observations {
    my ( $individual, $record, $audit ) = @_;
    my @features;
    for my $table (qw(OBS_GEN FEATURE_ENGINEERING)) {
        for my $row ( @{ table_rows( $record, $table ) } ) {
            my ( $field, $code ) = first_named_value(
                $row,
                qw(OBSGEN_CODE FEATURE_CODE FEATURE CODE)
            );
            if ( !defined $code ) {
                $audit->skipped( $table, 'phenotypicFeatures' ) if $audit;
                next;
            }
            my $type = first_value(
                $row,
                qw(OBSGEN_TYPE FE_CODETYPE FEATURE_CODE_TYPE CODE_TYPE)
            );
            my $label = first_value(
                $row,
                qw(OBSGEN_NAME FEATURE_NAME DESCRIPTION)
            );
            my $feature = {
                featureType => coded_term(
                    model => $record->{model}, kind => 'Observation',
                    code => $code, type => $type, label => $label,
                ),
            };
            my $visit = row_visit( $record, $row, model => $record->{model} );
            $feature->{_visit} = $visit if $visit;
            push @features, $feature;
            $audit->event( $table, $row, 'phenotypicFeatures', $feature, $field, $code, 'featureType' ) if $audit;
        }
    }
    $individual->{phenotypicFeatures} = \@features if @features;
}

sub _map_observation_measures {
    my ( $individual, $record, $audit ) = @_;
    my @dates = qw(OBSCLIN_START_DATE OBS_DATE);
    my $table = 'OBS_CLIN';
    for my $row ( @{ table_rows( $record, $table ) } ) {
        my ( $field, $code ) = first_named_value( $row, qw(OBSCLIN_CODE CODE) );
        if ( !defined $code ) {
            $audit->skipped( $table, 'measurements' ) if $audit;
            next;
        }
        my $value = _measurement_value($record, $row);
        if ( !$value ) {
            $audit->skipped( $table, 'measurements', 'No numeric or text result' ) if $audit;
            next;
        }
        my $measure = {
            assayCode => coded_term(
                model => $record->{model}, kind => 'ClinicalObservation',
                code  => $code,
                type  => first_value( $row, qw(OBSCLIN_TYPE CODE_TYPE) ),
                label => first_value( $row, qw(OBSCLIN_NAME DESCRIPTION) ),
            ),
            measurementValue => $value,
        };
        my $date = date_value( first_value( $row, @dates ) );
        $measure->{date} = $date if defined $date;
        my $visit = row_visit( $record, $row, model => $record->{model} );
        $measure->{_visit} = $visit if $visit;
        push @{ $individual->{measurements} }, $measure;
        if ( $audit ) {
            $audit->event( $table, $row, 'measurements', $measure, $field, $code, 'assayCode' );
            $audit->measurement( $table, $row, $value, \@numbers, \@units, \@texts );
            $audit->date( $table, $row, 'measurements.date', $date, @dates );
        }
    }
}

1;
