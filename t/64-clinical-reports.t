use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use JSON::XS qw(decode_json);
use Path::Tiny qw(path);
use Convert::Pheno::Operations qw(conversion_spec public_conversions);
use Convert::Pheno::HTTP::Service qw(execute_files);
use Test::ConvertPheno qw(build_convert cli_script_path load_json_file test_ohdsi_db_dir);

my $json = JSON::XS->new->canonical;
my $db = test_ohdsi_db_dir();
my $dir = tempdir(CLEANUP => 1);
my $xml = 't/fixtures/dataset-xml/1.0/in';
my $study = 't/fixtures/cbioportal/in/acyc_mgh_2016';
my $mapping = 't/fixtures/dataset-json/1.1/in/sdtm_terminology.yaml';
my %source = (
    pxf         => { in_file => 't/fixtures/pxf/2.0.0/in/pxf.json' },
    cbioportal  => { in_file => $study },
    fhir        => { in_files => ['t/fixtures/fhir/r4/in/patient-bundle.json'] },
    datasetjson => { in_files => [sort glob 't/fixtures/dataset-json/1.1/in/*.json'], mapping_file => $mapping },
    datasetxml  => { in_files => [map { "$xml/$_.xml" } qw(dm mh lb ts)], define_xml => "$xml/define.xml" },
    i2b2        => { in_files => ['t/fixtures/i2b2/in'] },
    pcornet     => { in_files => ['t/fixtures/pcornet/7.0/in'] },
    sentinel    => { in_files => ['t/fixtures/sentinel/in'] },
);

sub counts {
    my ( $stage, $source, $target ) = @_;
    my ($row) = grep { $_->{source} eq $source && $_->{target} eq $target } @{ $stage->{records} };
    return $row && [ @$row{qw(input written excluded skipped)} ];
}

sub check_count {
    my ( $stage, $source, $status ) = @_;
    my $count = 0;
    for ( @{ $stage->{checks} } ) {
        $count += $_->{count} if $_->{source} eq $source && $_->{status} eq $status;
    }
    return $count;
}

sub reported {
    my ($method, %args) = @_;
    my $engine = build_convert( method => $method, collect_report => 1, %args );
    $engine->$method;
    return $engine->conversion_report->{stages}[0];
}

my %stages;
subtest 'report coverage follows the whole pipeline' => sub {
    my @incomplete = grep {
        my $spec = conversion_spec($_);
        $spec->{operation} eq 'pipeline' && ( !$spec->{conversion_report}
            || grep { !conversion_spec($_)->{conversion_report} } @{ $spec->{pipeline} } );
    } @{ public_conversions() };
    is_deeply( \@incomplete, [], 'each clinical pipeline has reports at both ends' );
    ok( !conversion_spec('bff2csv')->{conversion_report}, 'flat file export is not a clinical mapping' );

    for my $input ( sort keys %source ) {
        my $method = $input . '2bff';
        my %args = ( method => $method, %{ $source{$input} } );
        my $plain = build_convert(%args);
        my $baseline = $json->encode( $plain->$method );
        my $engine = build_convert(%args, collect_report => 1);
        $engine->{_report_examples} = {};
        my $written = $engine->$method;
        ok( $json->encode($written) eq $baseline, "$method preserves JSON types and values" );
        my $s = $engine->conversion_report->{stages}[0];
        is_deeply( $s->{beacon}, {outputVersion => '2.3.0'}, "$method reports the exported schema" );
        # A pipeline runs the same checks but does not export its intermediate records.
        $stages{$input} = {%$s};
        delete $stages{$input}{beacon};
        is( $s->{stage}, $method, "$method stage" );
        is( $s->{records}[0]{written}, scalar @$written, "$method person count first" );
        ok( $s->{counts}{field}{preserved} && keys %{ $engine->{_report_examples} }, "$method includes field checks and local examples" );
        ok( !defined $plain->conversion_report, "$method still opt-in" );
    }
};

subtest 'Phenopacket events, terminology and biosample links' => sub {
    my $s = $stages{pxf};
    is_deeply( counts($s, 'Phenopackets', 'individuals'), [13,13,0,0], 'one individual per packet' );
    is_deeply( counts($s, 'medicalActions.treatment', 'treatments'), [13,13,0,0], 'treatments counted separately' );
    is_deeply( counts($s, 'medicalActions.procedure', 'interventionsOrProcedures'), [6,6,0,0], 'procedures counted separately' );
    is_deeply( counts($s, 'Other medicalActions', 'No target'), [1,0,1,0], 'unsupported action excluded' );
    is_deeply( $s->{resolution}, { attempted => 13, resolved => 13 }, 'only sex lookups, including cache hits' );
    my $engine = build_convert( method => 'pxf2bff', collect_report => 1, in_textfile => 0,
        entities => ['biosamples'], data => {
            id => 'example', subject => {id => 'private-subject-01', sex => 'FEMALE'},
            metaData => {}, biosamples => [{id => 'sample-A'}, {id => 'sample-B', individualId => 'another'}],
        } );
    $engine->_run_bundle_view;
    my $sample = $engine->conversion_report->{stages}[0];
    is_deeply( $sample->{counts}{relationship}, {linked => 1, mismatch => 1}, 'missing sample parent inherited, conflicting parent reported' );
    ok( !exists $sample->{resolution} && !counts($sample,'Phenopackets','individuals'), 'no internal person or lookup counted' );
    unlike( $json->encode($sample), qr/private-subject|sample-[AB]/, 'aggregate contains no sample or patient IDs' );
};

subtest 'SDTM mappings distinguish assignments from searches' => sub {
    my $s = $stages{datasetjson};
    is_deeply( $s->{resolution}, { attempted => 7, resolved => 7 }, 'only attempted vocabulary lookups' );
    is( check_count( $s, 'AE.AESEV', 'assigned' ), 2, 'curated severities' );
    is( check_count( $s, 'AE.AEDECOD', 'derived_id' ), 2, 'local CDISC terms are not failed searches' );
    is_deeply( counts( $s, 'Other subject domains', 'No event mapping' ), [1,0,1,0], 'unmapped subject row' );
    for my $type (qw(datasetjson datasetxml)) {
        my $stage = $stages{$type};
        is_deeply( counts($stage,'LB','measurements'), [3,3,0,0], "$type lab rows" );
        is( check_count($stage, 'LB.USUBJID', 'linked'), 3, "$type lab links" );
        is( check_count($stage, 'LB.LBSTRESN', 'preserved'), 2, "$type numeric results" );
    }
    my $defined = reported( 'datasetxml2bff', define_xml => "$xml/terminology/define.xml",
        in_files => ["$xml/terminology/dm.xml"] );
    is( check_count($defined, 'DM.ETHNIC (ncit.id)', 'resolved'), 1, 'Define-XML identifier lookup' );
    my $plain = reported('datasetjson2bff', in_files => $source{datasetjson}{in_files});
    ok( !$plain->{resolution}, 'no terminology rules, no database search' );
};

subtest 'a successful assay lookup does not mean a measurement was written' => sub {
    my @data = map { load_json_file($_) } @{ $source{datasetjson}{in_files} };
    my ($lb) = grep { $_->{name} eq 'LB' } @data;
    for my $i ( 0 .. $#{ $lb->{columns} } ) {
        $lb->{rows}[0][$i] = '' if $lb->{columns}[$i]{name} =~ /^LBSTRES[CN]$/;
    }
    my $s = reported( 'datasetjson2bff', in_textfile => 0, data => \@data,
        mapping_file => $mapping, term_audit_file => "$dir/lab.tsv" );
    is_deeply( counts($s,'LB','measurements'), [3,2,0,1], 'lab row without a result skipped' );
    is( check_count($s,'LB.LBTESTCD (ncit.label)','resolved'), 2, 'two assay codes in the output' );
    is( scalar(grep { /LB\.LBTESTCD/ } path("$dir/lab.tsv")->lines), 3, 'audit retains all three lookups' );
};

subtest 'clinical table rows and measurements are different units' => sub {
    is_deeply( counts( $stages{i2b2}, 'OBSERVATION_FACT', 'Modifier' ), [1,0,1,0], 'a modifier is not an event' );
    is_deeply( counts( $stages{pcornet}, 'VITAL', 'measurements' ), [1,4,0,0], 'PCORnet vital signs' );
    is_deeply( counts( $stages{sentinel}, 'VITAL_SIGNS', 'measurements' ), [1,4,0,0], 'Sentinel vital signs' );
    my $s = reported( 'pcornet2bff', in_textfile => 0, data => {
        DEMOGRAPHIC => [{PATID => '00001', SEX => 'F'}],
        LAB_RESULT_CM => [
            {PATID => '00001', LAB_LOINC => '2345-7', RESULT_NUM => '0.00', ENCOUNTERID => 'other'},
            {PATID => '00001', LAB_LOINC => '2345-7'},
        ],
        VITAL => [{PATID => '00001', HT => '.'}],
        DIAGNOSIS => [{PATID => '00001', DX => ''}],
        DEATH => [{PATID => '00001', DEATH_DATE => '2025-01-03', ENCOUNTERID => 'other'}],
    });
    is_deeply( counts( $s, 'LAB_RESULT_CM', 'measurements' ), [2,1,0,1], 'no result skipped, zero mapped' );
    is_deeply( counts( $s, 'VITAL', 'measurements' ), [1,0,0,1], 'empty vital row' );
    is_deeply( counts( $s, 'DIAGNOSIS', 'diseases' ), [1,0,0,1], 'missing diagnosis code' );
    is( check_count($s, 'LAB_RESULT_CM.RESULT_NUM', 'preserved'), 1, 'decimal formatting is not a changed value' );
    is( check_count($s, 'LAB_RESULT_CM.ENCOUNTERID', 'missing'), 1, 'no encounter row for the copied visit ID' );
    is( check_count($s, 'DEATH.ENCOUNTERID', 'lost'), 0, 'vital status is not a visit event' );
};

subtest 'native study collections are not inferred from people' => sub {
    for my $options ( {}, { mapping_file => 't/fixtures/cbioportal/in/cbioportal_mapping.yaml' } ) {
        my $engine = build_convert( method => 'cbioportal2bff', in_file => $study, %$options,
            entities => [qw(individuals biosamples datasets cohorts)], collect_report => 1 );
        $engine->_run_bundle_view;
        my $s = $engine->conversion_report->{stages}[0];
        is_deeply( counts($s,'Study','datasets'), [1,1,0,0], 'one study' );
        is_deeply( counts($s,'Case lists','cohorts'), [1,1,0,0], 'one case list' );
        is( $s->{counts}{relationship}{linked}, 10, 'each sample linked once' );
        is( scalar(grep { $_->{target} =~ /^(?:individuals|biosamples|datasets|cohorts)$/ } @{$s->{records}}),
            4, 'no duplicate record counts from rules or derived entities' );
        my $embedded = reported('cbioportal2bff', in_file => $study, %$options);
        for my $pair ( [qw(biosampleStatus materialSample)], [qw(sampleOriginType sampleType)] ) {
            my ($separate, $nested) = @$pair;
            ok( (grep { $_->{target} eq "biosamples.$separate" } @{$s->{checks}}), "separate $separate" );
            ok( (grep { $_->{target} eq "info.phenopacket.biosamples.$nested" } @{$embedded->{checks}}),
                "embedded $nested" );
        }
        ok( !(grep { $_->{target} =~ /^biosamples\./ } @{$embedded->{checks}}), 'no standalone sample paths' );
    }
    is_deeply( counts($stages{cbioportal},'Clinical samples','info.phenopacket.biosamples'),
        [10,10,0,0], 'individuals-only output still carries samples' );
};

subtest 'FHIR distinguishes a patient result, a panel and a specimen result' => sub {
    my $stage = $stages{fhir};
    is_deeply( counts($stage,'Observation','measurements'), [2,2,0,0], 'only patient measurements' );
    is_deeply( counts($stage,'Observation (specimen)','info.phenopacket.biosamples.measurements'),
        [1,1,0,0], 'specimen result is attached to the embedded sample' );
    my $mcode = reported( 'fhir2bff', in_file => 't/fixtures/fhir/r4/in/mcode-patient-bundle-jenny-m.json' );
    ok( check_count($mcode, 'Condition.stage', 'transformed'), 'mCODE cancer stage included' );

    my $subject = {reference => 'Patient/participant-07'};
    my $bundle = {resourceType => 'Bundle', type => 'collection', entry => [map { +{resource => $_} } (
        {resourceType => 'Patient', id => 'participant-07', deceasedBoolean => JSON::XS::false},
        {resourceType => 'Observation', subject => $subject, component => [
            {code => {text => 'zero'}, valueInteger => 0},
            {code => {text => 'negative'}, valueBoolean => JSON::XS::false},
            {code => {text => 'missing'}},
        ]},
        {resourceType => 'Observation', subject => {reference => 'Patient/absent'}},
        {resourceType => 'Observation', subject => $subject, specimen => {reference => 'Specimen/missing'}},
        {resourceType => 'Procedure', subject => $subject},
        {resourceType => 'Medication', id => 'reference-only'},
        {resourceType => 'UntrustedResourceName', subject => $subject},
    )]};
    my $s = reported( 'fhir2bff', in_textfile => 0, data => $bundle );
    is_deeply( counts($s,'Observation','measurements'), [1,2,0,0], 'one panel, two usable results' );
    is( check_count($s,'Observation.component','unmapped'), 1, 'component without value' );
    is( check_count($s,'Observation.component.valueBoolean','derived_id'), 1, 'negative result retained' );
    is_deeply( counts($s,'Observation','No matching patient'), [1,0,0,1], 'unlinked result counted before grouping' );
    is_deeply( counts($s,'Observation (specimen)','info.phenopacket.biosamples.measurements'),
        [1,0,0,1], 'missing specimen' );
    is_deeply( counts($s,'Procedure','interventionsOrProcedures'), [1,0,0,1], 'procedure without code' );
    unlike( $json->encode($s), qr/UntrustedResourceName|participant-07|reference-only|negative/,
        'no user-supplied type, IDs or free text in report' );

    push @{ $bundle->{entry} }, {resource => {
        resourceType => 'Observation', subject => {reference => 'Patient/absent'},
        specimen => {reference => 'Specimen/missing'},
    }};
    my $samples = build_convert( method => 'fhir2bff', collect_report => 1,
        entities => ['biosamples'], in_textfile => 0, data => $bundle );
    $samples->_run_bundle_view;
    my $only = $samples->conversion_report->{stages}[0];
    is_deeply( counts($only,'Observation','No matching patient'), [1,0,0,1],
        'sample-only output counts the unlinked specimen observation, not the patient observation' );
    is( check_count($only, 'Observation patient reference', 'missing'), 1, 'patient reference check is scoped to the sample' );
};

subtest 'reports for chained routes cover both conversions' => sub {
    for my $input ( sort keys %source ) {
        for my $target (qw(pxf omop)) {
            my $method = $input . '2' . $target;
            my $spec = conversion_spec($method) or next;
            next unless $spec->{operation} eq 'pipeline';
            my %args = ( method => $method, ohdsi_db => $target eq 'omop' ? 1 : 0,
                path_to_ohdsi_db => $db, %{ $source{$input} } );
            my $engine = build_convert( %args, collect_report => 1 );
            my (@expected, @warnings);
            my ($plain, $result);
            {
                local $SIG{__WARN__} = sub { push @expected, @_ };
                $plain = build_convert(%args)->$method;
            }
            {
                local $SIG{__WARN__} = sub { push @warnings, @_ };
                $result = $engine->$method;
            }
            # OMOP event IDs continue across conversions in a single process.
            # All other fields, including person and visit IDs, must match exactly.
            if ($target eq 'omop') {
                for my $table (qw(CONDITION_OCCURRENCE MEASUREMENT OBSERVATION PROCEDURE_OCCURRENCE DRUG_EXPOSURE)) {
                    my $rows = $result->{$table} || [];
                    my $id = lc($table) . '_id';
                    $_->{$id} -= scalar @{ $plain->{$table} || [] } for @$rows;
                }
            }
            ok( $json->encode($result) eq $json->encode($plain), "$method output unchanged" );
            is_deeply( \@warnings, \@expected, "$method warnings unchanged" );
            my $steps = $engine->conversion_report->{stages};
            is_deeply( [map { $_->{stage} } @$steps], $spec->{pipeline}, "$method stage order" );
            is_deeply( $steps->[0], $stages{$input}, "$method keeps all BFF checks without an export version" );
            ok( @{ $steps->[1]{records} } && @{ $steps->[1]{checks} }, "$method includes final output checks" );
        }
    }
    my $status = system( $^X, '-Ilib', cli_script_path(), '-ipcornet', 't/fixtures/pcornet/7.0/in',
        '-opxf', "$dir/people.json", '--conversion-report', "$dir/report.json" );
    is( $status, 0, 'PCORnet CLI conversion' ) or return;
    my $report = load_json_file("$dir/report.json");
    is_deeply( [map { $_->{stage} } @{$report->{stages}}], [qw(pcornet2bff bff2pxf)], 'CLI saves both reports' );
    is_deeply( $report->{stages}[0], $stages{pcornet}, 'file report matches module counts' );
};

subtest 'Desktop links the CDISC check to the corresponding audit decisions' => sub {
    my $upload = sub { +{ path => $_[0], filename => path($_[0])->basename } };
    my $output = tempdir(CLEANUP => 1);
    my $result = execute_files( 'datasetjson2pxf',
        { options => {test => JSON::XS::true, conversion_report => JSON::XS::true, term_audit => 'tsv'} },
        { source => [map { $upload->($_) } @{ $source{datasetjson}{in_files} }], mapping => [$upload->($mapping)] },
        { native => 1, workspace => $dir, directory => $output, report_examples => 1 } );
    my $meta = $result->{meta};
    ok( !exists $meta->{outputVersion}, 'PXF does not inherit the mapping\'s Beacon output version' );
    my $steps = $meta->{conversionReport}{stages};
    is_deeply( [ map { $_->{stage} } @$steps ], [qw(datasetjson2bff bff2pxf)], 'Desktop returns both steps' );
    is_deeply( $steps->[0], $stages{datasetjson}, 'enabling the audit does not change mapping counts' );
    my $checks = $steps->[0]{checks};
    my ($i) = grep { $checks->[$_]{source} eq 'LB.LBTESTCD (ncit.label)' } 0 .. $#$checks;
    my $indices = $meta->{reportDetails}{datasetjson2bff}{$i}{decisions};
    is_deeply( [map { $meta->{terminologyAudit}{rows}[$_]{source_field} } @$indices],
        [('LB.LBTESTCD') x 3], 'linked to the three assay decisions, not the PXF stage' );
    ok( defined $meta->{reportExamples}{datasetjson2bff}{$i}{input}, 'local examples included on request' );
    my $saved = path($output, 'conversion-report.json')->slurp_raw;
    is_deeply( decode_json($saved), $meta->{conversionReport}, 'saved report is the aggregate only' );
    unlike( $saved, qr/P001|P002|Alanine Aminotransferase/, 'no local examples in the file' );
};

done_testing;
