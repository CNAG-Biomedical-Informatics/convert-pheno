package Convert::Pheno::Audit::ClinicalCDM;

use strict;
use warnings;

use Convert::Pheno::ClinicalCDM::Util qw(first_named_value);

# One patient at a time. The mapper supplies the actual table, code column
# and event; the report need not classify the source rows a second time.
sub new {
    my ( $class, $converter, $record, $individual ) = @_;
    my $report = $converter->{_report} && $converter->{_report}->for_entity('individuals');
    return unless $report;
    my $i2b2 = $record->{model} eq 'i2b2';
    my $table = $i2b2 ? 'PATIENT_DIMENSION' : 'DEMOGRAPHIC';
    my $keys = $i2b2 ? [qw(PATIENT_NUM PATID PATIENT_ID)] : [qw(PATID PATIENT_ID PATIENT_NUM)];
    my $patient = $record->{patient};
    my ( $id, $person ) = first_named_value( $patient, @$keys );
    $report->records( $table, 'individuals', 1, 1 );
    $report->copied( "$table.$id", 'id', $person, $individual->{id} );
    my ( $field, $sex ) = first_named_value( $patient, $i2b2
        ? qw(SEX_CD SEX GENDER_CD GENDER) : qw(SEX SEX_AT_BIRTH GENDER) );
    $field //= $i2b2 ? 'SEX_CD' : 'SEX';
    $report->pair( 'field', "$table.$field", 'sex', $sex, $individual->{sex},
        defined $sex ? ('transformed', 'Mapped to a Beacon sex term')
                     : ('defaulted', 'No sex supplied; used unknown') );
    my ( $birth, $value ) = first_named_value( $patient, qw(BIRTH_DATE BIRTHDATE DATE_OF_BIRTH) );
    my $info = ( $individual->{info} || {} )->{phenopacket} || {};
    $report->date( "$table.$birth", 'info.phenopacket.dateOfBirth', $value, $info->{dateOfBirth} ) if $birth;
    if ( $individual->{ethnicity} ) {
        my ( $key, $code ) = first_named_value( $patient, qw(ETHNICITY ETHNIC HISPANIC) );
        $report->source_term( "$table.$key", 'ethnicity', $code, $individual->{ethnicity}, 1 );
    }
    return bless {
        report => $report, person => $individual->{id}, keys => $keys, visits => $record->{visits},
    }, $class;
}

sub skipped {
    my ( $self, $table, $target, $reason ) = @_;
    $self->{report}->records( $table, $target, 1, 0, skipped => 1, note => $reason || 'Missing code' );
}

sub event {
    my ( $self, $table, $row, $target, $item, $code_field, $code, $key ) = @_;
    my $report = $self->{report};
    # Vitals have several values per source row. The caller counts those rows.
    my $vital = $table eq 'VITAL' || $table eq 'VITAL_SIGNS';
    $report->records( $table, $target, 1, 1 ) unless $vital;
    my ( $id, $person ) = first_named_value( $row, @{ $self->{keys} } );
    $report->person_link( "$table.$id", 'individuals.id', $person, $self->{person} );
    return unless $key; # Vital status belongs to the person, not a visit.
    my ( $visit_field, $visit ) = first_named_value( $row, qw(ENCOUNTERID ENCOUNTER_NUM VISIT_ID) );
    if ( defined $visit ) {
        my $actual = ($item->{_visit} || {})->{occurrence_id};
        $report->pair( 'relationship', "$table.$visit_field", "$target._visit.occurrence_id", $visit, $actual,
            !defined $actual ? ('lost', 'Visit ID not retained')
          : "$visit" ne "$actual" ? ('mismatch', 'Different visit IDs')
          : !$self->{visits}{$visit} ? ('missing', 'Visit ID retained without a matching encounter row')
          : ('linked', 'Visit ID matches an encounter for this person') );
    }
    my $term = $item->{$key};
    if ( $vital ) {
        $report->pair( 'terminology', "$table.$code_field", "$target.$key",
            $code_field, $term, 'assigned', 'LOINC code assigned by the vital sign mapping' );
    }
    else {
        my $local = $term->{id} =~ /^(?:i2b2|Sentinel|PCORnet):/;
        $report->source_term( "$table.$code_field", "$target.$key", $code, $term, $local );
    }
}

sub measurement {
    my ( $self, $table, $row, $result, $numbers, $units, $texts ) = @_;
    my $report = $self->{report};
    my $target = 'measurements.measurementValue';
    if ( my $quantity = $result->{quantity} ) {
        my ( $field, $number ) = first_named_value( $row, @$numbers );
        $report->quantity( "$table.$field", "$target.quantity.value", $number, $quantity->{value} );
        my ( $key, $unit ) = first_named_value( $row, @$units );
        if ( defined $unit ) {
            $report->source_term( "$table.$key", "$target.quantity.unit", $unit, $quantity->{unit}, 1 );
        }
        else {
            $report->pair( 'field', "$table.$units->[0]", "$target.quantity.unit",
                undef, $quantity->{unit}, 'defaulted', 'No measurement unit supplied' );
        }
    }
    else {
        my ( $field, $text ) = first_named_value( $row, @$texts );
        $report->source_term( "$table.$field", $target, $text, $result, 1 );
    }
}

sub date {
    my ( $self, $table, $row, $target, $date, @fields ) = @_;
    my ( $key, $value ) = first_named_value( $row, @fields );
    $self->{report}->date( "$table.$key", $target, $value, $date ) if $key;
}

1;
