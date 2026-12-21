#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($Bin);
use File::Path qw(make_path);
use Mojo::Util qw(xml_escape);
use POSIX qw(strftime);
use Text::CSV_XS;
use Time::Local qw(timegm);

# Build both exports from scratch. Never seed the examples with clinical rows.
my $out = shift // die "Usage: perl $0 OUTPUT_DIRECTORY\n";
my $csv = Text::CSV_XS->new({ binary => 1, sep_char => ';', eol => "\n", auto_diag => 2 });
open my $dict, '<:raw', "$Bin/../t/fixtures/redcap/in/redcap_dictionary.csv" or die $!;
$csv->getline($dict);
my (@forms, %fields, %known);
while (my $def = $csv->getline($dict)) {
    my ($name, $form, $type, $choices) = @$def[0,1,3,5];
    next if $type eq 'descriptive';
    push @forms, $form unless exists $fields{$form};
    my @names = $type eq 'checkbox'
        ? map { "${name}___$_" } ($choices =~ /(?:^|\|)\s*(\w+)\s*,/g)
        : ($name);
    die "Missing choices for $name\n" unless @names;
    push @{$fields{$form}}, @names;
}
close $dict;
for my $form (@forms) {
    push @{$fields{$form}}, "${form}_complete";
}
my @columns = map { @{$fields{$_}} } @forms;
die "Expected study_id first\n" unless $columns[0] eq 'study_id';
splice @columns, 1, 0, 'redcap_event_name';
%known = map { $_ => 1 } @columns;

sub visit {
    my ($patient, $index, $week) = @_;
    my $uc = $patient % 2 == 0;
    my $day = timegm(0,0,0,1,0,2024) + (9 * $patient + 7 * $week) * 86400;
    my $date = strftime('%Y-%m-%d', gmtime($day));
    my $scope = !$index || $week == 14;
    my $height = 158 + 3 * $patient;
    my $weight = 52 + 3 * $patient + $index;
    my %row = (
        study_id => sprintf('DEMO-%02d', $patient), redcap_event_name => "week_${week}_arm_1",
        date_visit => $date, height_linked => $height, current_weight => $weight,
        bmi => sprintf('%.1f', $weight / ($height/100)**2),
        clinical_visit_complete => 2, endoscopy_complete => 2,
        endoscopy_performed => $scope ? 1 : 0,
        hemoglobin => 12 + $patient/4, leucocytes => 6 + $patient/4,
        hematokrit => 36 + $patient, mcv => 85 + $patient, mhc => 29,
        thrombocytes => 270 + 4 * $patient, neutrophils => 4, lymphocytes => 1.5,
        eosinophils => 0.2, creatinine => 65 + $patient, gfr => 103 - $patient,
        bilirubin => 9, gpt => 21, ggt => 23, lipase => 35, crp => 10 - 2 * $index,
        iron => 15, il6 => 4, routine_lab_values_complete => 2,
        study_blood_available => 1, study_blood_date => $date, blood_set___3 => 1,
        id_serum => sprintf('DEMO-SERUM-%02d-%02d', $patient, $index), number_serum => 2,
        biosampling_complete => 2,
    );
    if (!$index) {
        my $sex = $patient % 4 < 2 ? 1 : 2;
        %row = (%row,
            ids_complete => 2, diagnosis => $uc ? 2 : 1, diagnosis_year => 2018,
            age => 4, age_first_diagnosis => 3, sex => $sex, gender => $sex,
            height => $height, ethnicity => 1, consents_and_demographics_complete => 2,
            family_history => 2, comorb_asthma => $patient == 3 ? 1 : 0,
            smoking => $patient % 2, alcohol => $patient % 2, diet => 0,
            past_surgery => $patient == 1 ? 1 : 0, prev_endosc_dilatation => $patient == 3 ? 1 : 0,
            asa_oral_status => $uc ? 3 : 1, asa_rectal_status => $patient == 2 ? 3 : 1,
            aza_status => $patient == 5 ? 2 : 1, mtx_status => $patient == 7 ? 2 : 1,
            mp_status => $patient == 3 ? 2 : 1, prednisolone_status => $patient == 1 ? 3 : 1,
            anamnesis_complete => 2,
        );
        $row{"surgery_details___$_"} = 0 for (1..8,99);
        $row{surgery_details___1} = 1 if $patient == 1;
        for my $drug (qw(asa_oral asa_rectal prednisolone)) {
            next unless $row{"${drug}_status"} == 3;
            $row{"${drug}_dose"} = {asa_oral => 2000, asa_rectal => 1000, prednisolone => 20}->{$drug};
            $row{"${drug}_duration"} = 2;
            $row{"${drug}_start"} = strftime('%Y-%m-%d', gmtime($day - 14 * 86400));
        }
    } else {
        $row{intestinal_surgery} = $patient == 5 && $index == 2 ? 1 : 0;
    }
    if ($scope) {
        $row{endoscopy_date} = $date;
        $row{calprotectin} = $index ? 55 : 180;
    }
    if ($uc) {
        my $score = $index < 2 ? 2 - $index : 0;
        @row{qw(stool_frequency rectal_bleeding pga)} = ($score, $score ? 1 : 0, $score);
        $row{partial_mayo} = $row{stool_frequency} + $row{rectal_bleeding} + $row{pga};
        if ($scope) {
            $row{endo_mayo} = $score;
            $row{complete_mayo} = $row{partial_mayo} + $score;
            @row{qw(nancy_index_acute nancy_index_chronic nancy_index_ulceration)}
                = ($score, $score ? 1 : 0, 0);
        }
    }
    die "Unknown dictionary field: $_\n" for grep { !$known{$_} } keys %row;
    return \%row;
}

make_path($out);
open my $data, '>:raw', "$out/redcap_data.csv" or die $!;
open my $xml, '>:raw', "$out/cdisc_odm_data.xml" or die $!;
$csv->print($data, \@columns);
print $xml <<'XML';
<?xml version="1.0" encoding="UTF-8"?>
<ODM xmlns="http://www.cdisc.org/ns/odm/v1.3" xmlns:redcap="https://projectredcap.org/"
     ODMVersion="1.3.2" FileOID="DEMO" FileType="Snapshot" CreationDateTime="2025-01-01T00:00:00Z" SourceSystem="REDCap">
<ClinicalData StudyOID="DEMO" MetaDataVersionOID="DEMO.V1">
XML
my @weeks = (0, 2, 14, 26, 34, 40);
for my $patient (1..8) {
    my $last = 2 + ($patient - 1) % 4;
    for my $index (0..$last) {
        my $row = visit($patient, $index, $weeks[$index]);
        $csv->print($data, [map { $row->{$_} // '' } @columns]);
        print $xml qq{  <SubjectData SubjectKey="$row->{study_id}" redcap:RecordIdField="study_id">\n} unless $index;
        print $xml qq{    <StudyEventData StudyEventOID="E$index" redcap:UniqueEventName="$row->{redcap_event_name}">\n};
        for my $form (@forms) {
            # The REDCap ODM reader discovers columns from ItemData, including blanks.
            print $xml qq{      <FormData FormOID="$form"><ItemGroupData ItemGroupOID="$form.data">\n};
            for my $item (@{$fields{$form}}) {
                my $value = xml_escape($row->{$item} // '');
                print $xml qq{        <ItemData ItemOID="$item" Value="$value"/>\n};
            }
            print $xml "      </ItemGroupData></FormData>\n";
        }
        print $xml "    </StudyEventData>\n";
    }
    print $xml "  </SubjectData>\n";
}
print $xml "</ClinicalData>\n</ODM>\n";
close $xml or die $!;
close $data or die $!;
