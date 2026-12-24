use strict;
use warnings;

use lib qw(./lib ../lib t/lib);

use File::Temp qw(tempdir);
use IO::Compress::Zip qw($ZipError);
use JSON::XS qw(decode_json);
use Path::Tiny qw(path);
use Test::More;

use Convert::Pheno;
use Test::ConvertPheno qw(test_ohdsi_db_dir);

my @profiles = (
    { source => 'i2b2',     fixture => 't/fixtures/i2b2',        first => '101' },
    { source => 'pcornet',  fixture => 't/fixtures/pcornet/7.0', first => 'P001' },
    { source => 'sentinel', fixture => 't/fixtures/sentinel',    first => 'S001' },
);

sub convert_fixture {
    my ( $profile, $target, %extra ) = @_;
    my $method = $profile->{source} . '2' . $target;
    return Convert::Pheno->new(
        {
            method   => $method,
            in_files => [ "$profile->{fixture}/in" ],
            test     => 1,
            %extra,
        }
    )->$method;
}

for my $case ( [pcornet => 'LAB_RESULT_CM'], [sentinel => 'LAB_RESULT'] ) {
    my ($source, $table) = @$case;
    my $method = $source . '2bff';
    my %lab = ( PATID => 'P1', LOINC => '2345-7', RESULT_NUM => 85, RESULT_UNIT => 'mg/dL' );
    my $people = Convert::Pheno->new({
        method => $method, test => 1,
        data => {
            DEMOGRAPHIC => [{ PATID => 'P1', SEX => 'F' }],
            $table => [
                { %lab, NORM_RANGE_LOW => '0' },
                { %lab, NORM_RANGE_HIGH => '100', NORM_RANGE_LOW => '' },
            ],
        },
    })->$method;
    my @q = map { $_->{measurementValue} } @{ $people->[0]{measurements} };
    is_deeply( $q[0]{_referenceRange}, {low => 0, unit => $q[0]{unit}}, "$source keeps a zero lower limit" );
    is_deeply( $q[1]{_referenceRange}, {high => 100, unit => $q[1]{unit}}, "$source keeps an upper limit alone" );
}

for my $profile (@profiles) {
    my $actual = convert_fixture( $profile, 'bff' );
    my $expected = decode_json(
        path( "$profile->{fixture}/out/bff/2.3.0/individuals.json" )->slurp_raw
    );
    is_deeply(
        $actual,
        $expected,
        "$profile->{source} tables reproduce the BFF reference fixture",
    );
    is( scalar @{$actual}, 2, "$profile->{source} groups rows into two people" );
    is( $actual->[0]{id}, $profile->{first}, "$profile->{source} retains the patient identifier" );

    if ( $profile->{source} eq 'i2b2' ) {
        is(
            scalar @{ $actual->[0]{treatments} || [] },
            1,
            'i2b2 base observations map once rather than duplicating modifier rows',
        );
    }

    my $pxf = convert_fixture( $profile, 'pxf' );
    is( scalar @{$pxf}, 2, "$profile->{source} to PXF reuses the complete BFF pipeline" );
    is( $pxf->[0]{subject}{id}, $profile->{first}, "$profile->{source} PXF retains the patient identifier" );

    my $omop = convert_fixture(
        $profile,
        'omop',
        ohdsi_db         => 1,
        path_to_ohdsi_db => test_ohdsi_db_dir(),
    );
    is( scalar @{ $omop->{PERSON} }, 2, "$profile->{source} to OMOP emits one PERSON row per patient" );
    ok( @{ $omop->{CONDITION_OCCURRENCE} || [] }, "$profile->{source} to OMOP emits conditions" );
}

{
    my $actual = convert_fixture( $profiles[1], 'bff', source_info => 0 );
    ok(
        !exists $actual->[0]{info}{pcornet},
        '--no-source-info semantics omit raw PCORnet tables',
    );
    ok(
        exists $actual->[0]{info}{phenopacket}{dateOfBirth},
        'derived Phenopackets metadata remains available without raw source provenance',
    );
}

{
    my $input = {
        PATIENT_DIMENSION => [
            { PATIENT_NUM => 'M001', SEX_CD => 'F' },
        ],
        OBSERVATION_FACT => [],
    };
    my $before = JSON::XS->new->canonical->encode($input);
    my $actual = Convert::Pheno->new(
        {
            method => 'i2b22bff',
            data   => $input,
            test   => 1,
        }
    )->i2b22bff;
    is( $actual->[0]{id}, 'M001', 'i2b2 accepts an in-memory table object' );
    is(
        JSON::XS->new->canonical->encode($input),
        $before,
        'clinical CDM conversion does not modify caller-owned tables',
    );
}

{
    my $workspace = tempdir( CLEANUP => 1 );
    my $zip_file = path($workspace)->child('i2b2.zip')->stringify;
    my @files = sort glob 't/fixtures/i2b2/in/*.csv';
    my $zip;
    for my $file (@files) {
        my $name = path($file)->basename;
        if ($zip) {
            $zip->newStream( Name => $name ) or die $ZipError;
        }
        else {
            $zip = IO::Compress::Zip->new( $zip_file, Name => $name )
              or die $ZipError;
        }
        $zip->print( path($file)->slurp_raw );
    }
    $zip->close;

    my $actual = Convert::Pheno->new(
        {
            method   => 'i2b22bff',
            in_files => [$zip_file],
            test     => 1,
        }
    )->i2b22bff;
    is( scalar @{$actual}, 2, 'i2b2 accepts a ZIP package of exported tables' );
}

{
    my $error;
    eval {
        Convert::Pheno->new(
            {
                method => 'pcornet2bff',
                data   => {
                    DEMOGRAPHIC => [ { PATID => 'P001', SEX => 'F' } ],
                    DIAGNOSIS   => [ { PATID => 'P999', DX => 'I10', DX_TYPE => '10' } ],
                },
                test => 1,
            }
        )->pcornet2bff;
        1;
    } or $error = $@;
    like(
        $error,
        qr/references unknown patient <P999>/,
        'cross-table references to unknown patients fail before conversion',
    );
}

{
    my $error;
    eval {
        Convert::Pheno->new(
            {
                method => 'sentinel2bff',
                data   => {
                    DEMOGRAPHIC => [ { PATID => 'S001', SEX => 'F' } ],
                    DIAGNOSIS   => [ { DX => 'J45.909', DX_TYPE => '10' } ],
                },
                test => 1,
            }
        )->sentinel2bff;
        1;
    } or $error = $@;
    like(
        $error,
        qr/table <DIAGNOSIS> row is missing a patient identifier/,
        'patient-scoped rows without a patient identifier are rejected',
    );
}

subtest 'claims exports distinguish coded events, results and incomplete rows' => sub {
    my %patient = (PATID => '001');
    my %visit = (%patient, ENCOUNTERID => '09', ADMIT_DATE => '2025-01-02 09:00:00+0100');
    my $input = {
        DEMOGRAPHIC => [{%patient, SEX => 'female', BIRTH_DATE => '06/07/1980', HISPANIC => 'LOCAL'}],
        DEATH => [{%patient, DOD => 'unknown'}, {%patient, DOD => '20260101'}],
        CONDITION => [{%patient, CONDITION => 'J40', CONDITION_TYPE => '10'}, \%patient],
        PROCEDURES => [{%patient, PX => '0W9G30Z', PX_TYPE => '10'}, \%patient],
        IMMUNIZATION => [{%patient, VX_CODE => '10', VX_CODE_TYPE => 'CV', VX_DATE => '20250515'}],
        MED_ADMIN => [{%patient, MEDADMIN_CODE => 'RX:123', MEDADMIN_TYPE => 'ND'}, \%patient],
        LAB_RESULT_CM => [\%patient, {%patient, LAB_NAME => 'Panel', RESULT_NUM => 'pending'},
            {%patient, LAB_NAME => 'Screen', RESULT_TEXT => 'Negative'}],
        OBS_CLIN => [\%patient, {%patient, CODE => 'A'},
            {%visit, OBSCLIN_CODE => 'B', OBSCLIN_RESULT_NUM => '0', OBSCLIN_START_DATE => '20250102'},
            {%patient, CODE => 'C', OBSCLIN_RESULT_QUAL => 'Trace'}],
        OBS_GEN => [\%patient, {%visit, OBSGEN_CODE => 'LOCAL:01'}, {%patient, CODE => 'finding'}],
        VITAL => [{%patient, HT => '150'}],
    };
    my $engine = Convert::Pheno->new({method => 'pcornet2bff', data => $input, test => 1, collect_report => 1});
    my $out = $engine->pcornet2bff->[0];
    is( $out->{info}{phenopacket}{dateOfBirth}, '1980-06-07T00:00:00Z', 'US date normalized' );
    is_deeply( $out->{info}{phenopacket}{vitalStatus}, {status => 'DECEASED'}, 'no date guessed from a duplicate row' );
    is( $out->{ethnicity}{label}, 'LOCAL', 'keeps unrecognized ethnicity as supplied' );
    is( $out->{diseases}[0]{diseaseCode}{id}, 'ICD10CM:J40', 'diagnosis uses clinical modification' );
    my ($px, $vx) = @{ $out->{interventionsOrProcedures} };
    is( $px->{procedureCode}{id}, 'ICD10PCS:0W9G30Z', 'same type code in a procedure uses PCS' );
    is( $vx->{procedureCode}{id}, 'CVX:10', 'vaccine code' );
    is( $vx->{dateOfProcedure}, '2025-05-15', 'compact vaccine date' );
    is( $out->{treatments}[0]{treatmentCode}{id}, 'RxNorm:123', 'qualified drug code takes precedence' );
    my ($lab, $num, $qual) = @{ $out->{measurements} };
    is( $lab->{measurementValue}{label}, 'Negative', 'qualitative lab result' );
    is( $num->{measurementValue}{value}, 0, 'numeric zero is a result' );
    is( $num->{_visit}{start_date}, '2025-01-02T09:00:00+0100', 'event retains offset without an encounter table' );
    is( $qual->{measurementValue}{label}, 'Trace', 'qualitative clinical observation' );
    is( $out->{phenotypicFeatures}[0]{_visit}{id}, '09', 'visit ID is not a number' );
    ok( !exists $out->{phenotypicFeatures}[1]{_visit}, 'only explicitly linked observations get a visit' );

    my %skipped;
    for my $record (@{ $engine->conversion_report->{stages}[0]{records} }) {
        $skipped{$record->{source}} += $record->{skipped} if $record->{skipped};
    }
    is_deeply( \%skipped, {CONDITION => 1, PROCEDURES => 1, MED_ADMIN => 1, LAB_RESULT_CM => 2,
        OBS_CLIN => 2, OBS_GEN => 1}, 'skipped rows counted by source, not including excluded duplicates' );
    my $plain = Convert::Pheno->new({method => 'pcornet2bff', data => $input, test => 1})->pcornet2bff;
    is_deeply( $plain->[0], $out, 'collecting a report does not change the clinical record' );
};

subtest 'claims demographics preserve identity and distinguish other from unknown' => sub {
    my @cases = (
        ['MALE', 'Male'], ['1', 'Male'], ['2', 'Female'], ['FEMALE', 'Female'],
        (map { [$_, 'Other'] } qw(A AMBIGUOUS OTHER OT)), [undef, 'Unknown'], ['unknown', 'Unknown'],
    );
    my @rows = map { +{PATID => "S$_", SEX => $cases[$_][0]} } 0 .. $#cases;
    my $people = Convert::Pheno->new({method => 'sentinel2bff', test => 1, collect_report => 1,
        data => {DEMOGRAPHIC => \@rows}})->sentinel2bff;
    is_deeply( [map { [$_->{id}, $_->{sex}{label}] } @$people],
        [map { ["S$_", $cases[$_][1]] } 0 .. $#cases], 'normalizes each code on the correct person' );
};

subtest 'i2b2 observations without encounters' => sub {
    my @facts = (
        {}, {CONCEPT_CD => 'LOINC:123'}, {CONCEPT_CD => 'LOINC:123', TVAL_CHAR => 'Negative'},
        {CONCEPT_CD => 'LOCAL:score', VALTYPE_CD => 'N', NVAL_NUM => 0},
        map { +{CONCEPT_CD => $_} } qw(ICD9:401.9 RXNORM:123 CPT:456 LOCAL:finding)
    );
    my $tables = { PATIENT_DIMENSION => [{PATIENT_NUM => 'p'}],
        OBSERVATION_FACT => [map { +{PATIENT_NUM => 'p', %$_} } @facts] };
    my $engine = Convert::Pheno->new({method => 'i2b22bff', data => $tables, collect_report => 1, source_info => 0});
    my $person = $engine->i2b22bff->[0];
    is( scalar @{ $person->{measurements} }, 2, 'missing result is not a measurement' );
    is( $person->{measurements}[0]{measurementValue}{label}, 'Negative', 'LOINC text value' );
    is( $person->{measurements}[1]{measurementValue}{value}, 0, 'numeric result without unit' );
    is( $person->{diseases}[0]{diseaseCode}{id}, 'ICD9CM:401.9', 'ICD-9 code normalized' );
    for my $field (qw(measurements diseases treatments interventionsOrProcedures phenotypicFeatures)) {
        ok( @{$person->{$field}} && !exists $person->{$field}[0]{_visit}, "no visit inferred for $field" );
    }
    ok( !exists $person->{info}{i2b2}, 'source tables omitted' );
    my $plain = Convert::Pheno->new({method => 'i2b22bff', data => $tables, source_info => 0})->i2b22bff;
    is_deeply( $plain->[0]{measurements}, $person->{measurements}, 'same measurements without reporting' );
};

subtest 'qualified source codes retain their vocabulary' => sub {
    for my $case (
        ['ICD10PCS:0W9G30Z', 'Diagnosis', 'ICD10PCS:0W9G30Z'],
        ['ICD10CM:J40', 'Procedure', 'ICD10CM:J40'],
        ['ICD11:A', 'Diagnosis', 'ICD11:A'], ['ND:123', 'Drug', 'NDC:123'],
        ['PCS:X', 'Procedure', 'ICD10PCS:X'], ['HCPCS:001', 'Procedure', 'HCPCS:001'],
        ['LOCAL:012', 'Test', 'LOCAL:012'], ['ICD10:J40', undef, 'ICD10CM:J40'],
    ) {
        my ($code, $kind, $expected) = @$case;
        my $term = Convert::Pheno::ClinicalCDM::Util::coded_term(code => $code, kind => $kind, label => ' ');
        is_deeply($term, {id => $expected, label => $code}, "preserve $code without inventing a label");
    }
};

subtest 'source rows distinguish missing, unknown and zero' => sub {
    use Convert::Pheno::ClinicalCDM::Util qw(coded_term date_value first_value map_sex numeric_value row_visit source_term timestamp_value);
    for my $missing (undef, '', []) {
        ok(!defined coded_term(code => $missing), 'no identifier inferred from an empty code');
        ok(!defined source_term('i2b2', 'Result', $missing), 'no term inferred from a missing result');
    }
    is(source_term('i2b2', 'Result', '0')->{label}, '0', 'a result can be its own label');
    ok(!defined first_value(undef, 'CODE'), 'no field from an absent row');
    is(first_value({A => [], B => '0'}, 'A', 'B'), '0', 'skip structured values');
    is_deeply(map_sex({}), map_sex(undef), 'structure is not a sex code');
    ok(!defined date_value(' ') && !defined timestamp_value(''), 'blank dates stay absent');
    is(timestamp_value('2024-12-01T04:05:06'), '2024-12-01T04:05:06Z', 'default zone');
    is(timestamp_value('2024-12-01T04:05:06+01:00'), '2024-12-01T04:05:06+01:00', 'explicit zone');
    my $visit = row_visit({personId => '001'}, {VISIT_ID => '0', VISIT_TYPE_CD => 'ACT'}, model => 'i2b2');
    is($visit->{concept}{label}, 'ACT', 'type on an undated event');
    ok(!exists $visit->{start_date}, 'no invented visit date');
    eval { numeric_value({LAB => 'NaN'}, 'LAB') };
    like($@, qr/finite number.*LAB/, 'a non-finite value is not a JSON number');
};

subtest 'ambiguous table joins are rejected' => sub {
    my $p = { PATIENT_NUM => '001' };
    my $visit = {%$p, ENCOUNTER_NUM => '002'};
    my $base = {PATIENT_DIMENSION => [$p], OBSERVATION_FACT => []};
    for my $case (
        [{}, qr/requires table/],
        [{PATIENT_DIMENSION => []}, qr/requires table/],
        [{%$base, PATIENT_DIMENSION => []}, qr/contains no patients/],
        [{%$base, PATIENT_DIMENSION => [ $p, $p ]}, qr/duplicate patient/],
        [{%$base, PATIENT_DIMENSION => [{PATIENT_NUM => 'NULL', PATID => '', PATIENT_ID => undef}]}, qr/missing a patient/],
        [{%$base, VISIT_DIMENSION => [{ENCOUNTER_NUM => 'v'}]}, qr/missing a patient/],
        [{%$base, VISIT_DIMENSION => [$visit, $visit]}, qr/duplicate (?:visit|encounter)/],
        [{%$base, CONCEPT_DIMENSION => [{}, {CONCEPT_CD => 'c'}, {CONCEPT_CD => 'c'}]}, qr/duplicate concept/],
    ) {
        eval { Convert::Pheno->new({method => 'i2b22bff', data => $case->[0], test => 1})->i2b22bff };
        like( $@, $case->[1], 'diagnoses the invalid export' );
    }
};

done_testing;
