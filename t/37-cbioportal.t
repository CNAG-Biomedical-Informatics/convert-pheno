#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Spec;
use File::Temp qw(tempdir tempfile);
use IO::Compress::Zip qw($ZipError);
use JSON::XS;
use Path::Tiny qw(path);
use Test::Exception;
use Test::More;
use Test::Warn;
use YAML::XS qw(LoadFile);

use Convert::Pheno;
use Convert::Pheno::CBioPortal::ToBFF qw(run_cbioportal_to_bundle);
use Convert::Pheno::Source qw(source_adapter);
use Test::ConvertPheno qw(
  cli_script_path
  load_json_file
  run_command_capture
  test_ohdsi_db_dir
);

my $fixture_dir = 't/fixtures/cbioportal/in/acyc_mgh_2016';
my @fixture_files = qw(
  meta_study.txt
  meta_clinical_patient.txt
  meta_clinical_sample.txt
  data_clinical_patient.txt
  data_clinical_sample.txt
  case_lists/cases_all.txt
);

sub memory_fixture {
    my %files = map {
        my $name = $_;
        ( "study/$name" => path( $fixture_dir, split m{/}, $name )->slurp_utf8 )
    } @fixture_files;
    return { files => \%files };
}

sub write_fixture_zip {
    my ( $zip_file, $files ) = @_;
    my @names = sort keys %{$files};
    my $first = shift @names;
    my $zip = IO::Compress::Zip->new(
        $zip_file,
        Name          => $first,
        CanonicalName => 1,
    ) or die "Cannot create cBioPortal test ZIP: $ZipError";
    $zip->print( $files->{$first} )
      or die "Cannot write cBioPortal test ZIP member <$first>: $ZipError";
    for my $name (@names) {
        $zip->newStream( Name => $name, CanonicalName => 1 )
          or die "Cannot create cBioPortal test ZIP member <$name>: $ZipError";
        $zip->print( $files->{$name} )
          or die "Cannot write cBioPortal test ZIP member <$name>: $ZipError";
    }
    $zip->close or die "Cannot close cBioPortal test ZIP: $ZipError";
    return $zip_file;
}

{
    my $source = source_adapter(
        Convert::Pheno->new(
            {
                method  => 'cbioportal2bff',
                in_file => $fixture_dir,
                test    => 1,
            }
        ),
        'cbioportal',
    )->load;

    is( scalar @{ $source->data }, 10, 'cBioPortal source emits one record per patient' );
    is( $source->data->[0]{patient}{PATIENT_ID}, 'ACCX12', 'patient order follows the clinical table' );
    is( $source->data->[0]{samples}[0]{SAMPLE_ID}, 'ACCX12', 'samples remain linked to their patient' );
    is( $source->artifact('study')->{id}, 'acyc_mgh_2016', 'study metadata is exposed by the source adapter' );
    is( scalar @{ $source->artifact('study')->{caseLists} }, 1, 'case lists are discovered from the study package' );
}

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'cbioportal2bff',
            in_file  => $fixture_dir,
            entities => [qw(individuals biosamples datasets cohorts)],
            test     => 1,
        }
    );
    my $bundle = $convert->_run_bundle_view;
    my $individual = $bundle->entities('individuals')->[0];
    my $biosample  = $bundle->entities('biosamples')->[0];

    is( scalar @{ $bundle->entities('individuals') }, 10, 'clinical patients map to BFF individuals' );
    is( scalar @{ $bundle->entities('biosamples') }, 10, 'clinical samples map to BFF biosamples' );
    is( $individual->{diseases}[0]{diseaseCode}{id}, 'OncoTree:ACYC', 'OncoTree code maps to a disease term' );
    is( $biosample->{individualId}, 'ACCX12', 'BFF biosample retains its patient link' );
    is( $biosample->{histologicalDiagnosis}{id}, 'OncoTree:ACYC', 'OncoTree code maps to histological diagnosis' );
    is( $biosample->{sampleOriginType}{id}, 'NCIT:C126101', 'an unverified SAMPLE_TYPE uses Not Available' );
    is( $biosample->{info}{cbioportal}{sample}{SAMPLE_TYPE}, 'Primary', 'the exact SAMPLE_TYPE remains in provenance' );
    unlike( $biosample->{sampleOriginType}{id}, qr/^cBioPortal:/, 'semantic fields do not receive invented source-local CURIEs' );
    is( $bundle->entities('datasets')->[0]{id}, 'acyc_mgh_2016', 'study metadata maps to a BFF dataset' );
    is( $bundle->entities('cohorts')->[0]{cohortSize}, 10, 'case-list membership maps to cohort size' );
}

{
    my $individuals = Convert::Pheno->new(
        {
            method   => 'cbioportal2bff',
            in_file  => $fixture_dir,
            entities => ['individuals'],
            test     => 1,
        }
    )->cbioportal2bff;

    is( ref($individuals), 'ARRAY', 'public cbioportal2bff returns an individuals collection' );
    is( scalar @{$individuals}, 10, 'public cbioportal2bff converts every clinical patient' );

    my $phenopackets = Convert::Pheno->new(
        {
            method  => 'cbioportal2pxf',
            in_file => $fixture_dir,
            test    => 1,
        }
    )->cbioportal2pxf;

    is( scalar @{$phenopackets}, 10, 'public cbioportal2pxf converts every clinical patient' );
    is(
        $phenopackets->[0]{biosamples}[0]{id},
        'ACCX12',
        'public cbioportal2pxf retains sample links',
    );

    my $omop = Convert::Pheno->new(
        {
            method           => 'cbioportal2omop',
            in_file          => $fixture_dir,
            ohdsi_db         => 1,
            path_to_ohdsi_db => test_ohdsi_db_dir(),
            test             => 1,
        }
    )->cbioportal2omop;

    is( scalar @{ $omop->{PERSON} }, 10, 'public cbioportal2omop emits one PERSON row per patient' );
    ok( @{ $omop->{CONDITION_OCCURRENCE} }, 'public cbioportal2omop emits mapped conditions' );
}

{
    my $bundle = Convert::Pheno->new(
        {
            method      => 'cbioportal2bff',
            in_file     => $fixture_dir,
            entities    => [qw(individuals biosamples cohorts)],
            source_info => 0,
            test        => 1,
        }
    )->_run_bundle_view;

    ok( !exists $bundle->entities('individuals')->[0]{info}{cbioportal}, '--no-source-info omits raw patient attributes' );
    ok( !exists $bundle->entities('biosamples')->[0]{info}{cbioportal}, '--no-source-info omits raw sample attributes' );
    ok( exists $bundle->entities('cohorts')->[0]{info}{cbioportal}{membership}, 'semantic cohort membership remains without raw provenance' );
}

{
    my $bundle = Convert::Pheno->new(
        {
            method       => 'cbioportal2bff',
            in_file      => $fixture_dir,
            mapping_file => 't/fixtures/cbioportal/in/cbioportal_mapping.yaml',
            schema_file  => 'share/schema/mapping-v2.json',
            entities     => [qw(individuals biosamples)],
            test         => 1,
        }
    )->_run_bundle_view;

    is( $bundle->entities('individuals')->[0]{info}{STUDY}, 'ACyC (MGH 2016)', 'optional mapping augments patient semantics' );
    is( $bundle->entities('biosamples')->[0]{info}{PLATFORM}, 'WGS', 'optional mapping augments sample semantics' );
}

{
    my $tmpdir = tempdir( CLEANUP => 1 );
    my $zip_file = File::Spec->catfile( $tmpdir, 'study.zip' );
    my $files = memory_fixture()->{files};
    $files->{'NOTE'} = 'Read the study metadata.';
    $files->{'study/'} = '';
    $files->{'study/case_lists/'} = '';
    $files->{'study/case_lists/archive/old.txt'} = 'obsolete';
    write_fixture_zip( $zip_file, $files );

    my $source;
    warnings_are { $source = source_adapter({in_file => $zip_file}, 'cbioportal')->load }
        [], 'unrelated files outside the study folder are ignored without warnings';
    is( scalar @{ $source->data }, 10, 'ZIP packages use the same cBioPortal normalization path' );
    is( $source->artifact('study')->{sampleCount}, 10, 'ZIP package preserves study counts' );
    is( scalar @{$source->artifact('study')->{caseLists}}, 1, 'nested archives are not active case lists' );
}

subtest 'preparing a study twice does not treat patient records as package files' => sub {
    my $converter = {data => memory_fixture(), mapping_file => '', test => 1};
    my $source = source_adapter($converter, 'cbioportal');
    $source->prepare;
    my $records = $converter->{data};
    is(scalar @$records, 10, 'first pass prepares all patients');
    $source->prepare;
    is($converter->{data}, $records, 'preparing the same input again reuses the records');
    delete $converter->{data};
    $source->prepare;
    is_deeply($converter->{data}, $records, 'after consumption the original package can be read again');
};

{
    my $bad = memory_fixture();
    $bad->{files}{'study/case_lists/cases_all.txt'} =~
      s/^case_list_ids:.*$/case_list_ids: UNKNOWN_SAMPLE/m;
    throws_ok {
        source_adapter(
            Convert::Pheno->new(
                {
                    method => 'cbioportal2bff',
                    data   => $bad,
                    test   => 1,
                }
            ),
            'cbioportal',
        )->load;
    }
    qr/references unknown SAMPLE_ID <UNKNOWN_SAMPLE>/,
      'unknown case-list sample references fail before conversion';
}

{
    my $without_patients = memory_fixture();
    delete $without_patients->{files}{'study/meta_clinical_patient.txt'};
    delete $without_patients->{files}{'study/data_clinical_patient.txt'};
    my $source = source_adapter(
        Convert::Pheno->new(
            {
                method => 'cbioportal2bff',
                data   => $without_patients,
                test   => 1,
            }
        ),
        'cbioportal',
    )->load;
    is( scalar @{ $source->data }, 10, 'patients can be derived when the optional patient table is absent' );
    is( $source->data->[0]{patient}{PATIENT_ID}, 'ACCX12', 'derived patients retain sample-table identifiers' );
}

{
    my $out_dir = tempdir( CLEANUP => 1 );
    my ( $status, undef, $stderr ) = run_command_capture(
        command => [
            $^X,
            cli_script_path(),
            '-icbioportal', $fixture_dir,
            '-obff',
            '--entities', qw(individuals biosamples datasets cohorts),
            '--out-dir', $out_dir,
            '-O',
            '--test',
        ],
    );
    is( $status, 0, 'CLI writes entity-aware cBioPortal BFF output' ) or diag $stderr;
    for my $entity (qw(individuals biosamples datasets cohorts)) {
        ok( -s File::Spec->catfile( $out_dir, "$entity.json" ), "CLI writes $entity.json" );
    }
}

{
    my ( $fh, $outfile ) = tempfile( SUFFIX => '.json', UNLINK => 1 );
    close $fh;
    my ( $status, undef, $stderr ) = run_command_capture(
        command => [
            $^X,
            cli_script_path(),
            '-icbioportal', $fixture_dir,
            '-opxf', $outfile,
            '-O',
            '--test',
        ],
    );
    is( $status, 0, 'CLI accepts cBioPortal study directories' ) or diag $stderr;
    my $pxf = load_json_file($outfile);
    is( scalar @{$pxf}, 10, 'cBioPortal to PXF emits one Phenopacket per patient' );
    is( $pxf->[0]{biosamples}[0]{sampleType}{id}, 'NCIT:C126101', 'PXF does not inherit an invented SAMPLE_TYPE CURIE' );
}

{
    my $out_dir = tempdir( CLEANUP => 1 );
    my ( $status, undef, $stderr ) = run_command_capture(
        command => [
            $^X,
            cli_script_path(),
            '-icbioportal', $fixture_dir,
            '-oomop',
            '--out-dir', $out_dir,
            '--ohdsi-db',
            '--path-to-ohdsi-db', test_ohdsi_db_dir(),
            '-O',
            '--test',
        ],
    );
    is( $status, 0, 'CLI accepts cBioPortal to OMOP conversion' ) or diag $stderr;
    ok( -s File::Spec->catfile( $out_dir, 'PERSON.csv' ), 'cBioPortal to OMOP writes PERSON' );
    ok( -s File::Spec->catfile( $out_dir, 'CONDITION_OCCURRENCE.csv' ), 'cBioPortal to OMOP writes conditions' );
}

subtest 'cBioPortal keeps Unicode clinical attributes' => sub {
    my $data = memory_fixture();
    my $name = "Study \x{3b2} / \x{e9}";
    $data->{files}{'study/data_clinical_patient.txt'} =~ s/^ACCX12\t.*$/ACCX12\t$name/m;
    my $source = source_adapter(
        Convert::Pheno->new({method => 'cbioportal2bff', data => $data, test => 1}), 'cbioportal',
    )->load;
    is( $source->data->[0]{patient}{STUDY}, $name, 'table reader retains the original label' );
};

subtest 'one person can have several tumor samples and still count once' => sub {
    my $pkg = memory_fixture();
    my $files = $pkg->{files};
    $files->{'study/data_clinical_patient.txt'} = join "\n",
        "PATIENT_ID\tSEX\tGENDER\tOS_STATUS", "P1\tF\t\t0:LIVING", "P2\t\tMale\t1:DECEASED",
        "P3\tOther\t\tUnknown", "P4\tNA\t\tN/A";
    $files->{'study/data_clinical_sample.txt'} = join "\n",
        "SAMPLE_ID\tPATIENT_ID\tONCOTREE_CODE\tCANCER_TYPE",
        "A\tP1\tACYC\tAdenoid cystic carcinoma", "B\tP1\tACYC\tNA",
        "C\tP2\t[Not Available]\tNA", "D\tP3\t\tNA";
    $files->{'study/case_lists/cases_all.txt'} =~ s/^case_list_ids:.*$/case_list_ids: A\tB\tC\tD/m;
    my $engine = Convert::Pheno->new({method => 'cbioportal2bff', data => $pkg, collect_report => 1,
        entities => [qw(individuals biosamples cohorts datasets)], source_info => 0});
    my $bundle = $engine->_run_bundle_view;
    my $people = $bundle->entities('individuals');
    my $samples = $bundle->entities('biosamples');
    is_deeply( [map { $_->{sex}{label} } @$people], [qw(Female Male Other Unknown)], 'sex and gender columns' );
    is_deeply( [map { $_->{individualId} } @$samples], [qw(P1 P1 P2 P3)], 'keeps separate samples linked to the right patient' );
    is( $bundle->entities('cohorts')->[0]{cohortSize}, 3, 'case list counts distinct patients with samples' );
    is( scalar @{ $people->[0]{diseases} }, 1, 'deduplicates diagnosis by OncoTree code' );
    is( $samples->[0]{histologicalDiagnosis}{label}, 'Adenoid cystic carcinoma', 'uses general tumor label if detail absent' );
    is( $samples->[1]{histologicalDiagnosis}{label}, 'ACYC', 'uses code if neither label is present' );
    ok( !exists $samples->[2]{histologicalDiagnosis} && !exists $people->[1]{diseases}, 'missing codes are not diagnoses' );
    is( $people->[0]{info}{phenopacket}{vitalStatus}{status}, 'ALIVE', 'living' );
    is( $people->[1]{info}{phenopacket}{vitalStatus}{status}, 'DECEASED', 'deceased' );
    ok( !exists $people->[2]{info}{phenopacket}{vitalStatus}, 'unrecognized status does not imply death' );
    ok( !exists $people->[3]{info}{phenopacket}{biosamples}, 'retains a patient with no samples' );
    my $stage = $engine->conversion_report->{stages}[0];
    ok( grep( { $_->{source} eq 'OS_STATUS' && $_->{status} eq 'unmapped' } @{$stage->{checks}} ),
        'reports unknown survival status for review' );
    ok( grep( { $_->{source} eq 'Sample OncoTree codes' && $_->{excluded} == 1 } @{$stage->{records}} ),
        'reports the duplicate separately' );
};

subtest 'a patient and each of their samples must have consistent identifiers' => sub {
    my $self = {test => 1};
    my $patient = {PATIENT_ID => '001'};
    my $record = {patient => $patient, study => {}};
    for my $bad ([], {}, {patient => {}}) {
        throws_ok { run_cbioportal_to_bundle($self, $bad) } qr/patient-scoped object/;
    }
    for my $id (undef, [], '  ') {
        throws_ok { run_cbioportal_to_bundle($self, {%$record, patient => {PATIENT_ID => $id}}) } qr/missing <PATIENT_ID>/;
    }
    throws_ok { run_cbioportal_to_bundle($self, {%$record, samples => [{SAMPLE_ID => 'sample', PATIENT_ID => '1'}]}) }
        qr/cannot be linked/, 'the string 001 is not the patient 1';
    for my $status ('Not deceased', '0:DECEASED', '1:LIVING', 'alive or deceased', {}) {
        my $out = run_cbioportal_to_bundle($self, {%$record, patient => {%$patient, OS_STATUS => $status}});
        ok(!exists $out->primary_entity('individuals')->{info}{phenopacket}{vitalStatus},
            'ambiguous or contradictory survival status is not a declaration of death or life');
    }
};

subtest 'study metadata and clinical tables must agree' => sub {
    my $files = memory_fixture()->{files};
    my $study = 'study/meta_study.txt';
    my $patient = 'study/data_clinical_patient.txt';
    my $sample = 'study/data_clinical_sample.txt';
    my $case = 'study/case_lists/cases_all.txt';
    my $meta = $files->{'study/meta_clinical_sample.txt'};
    my $unknown = $files->{$case};
    $unknown =~ s/^cancer_study_identifier:.*/cancer_study_identifier: unrelated/m;
    for my $bad (
        [$study, "# only a comment\n", qr/meta file .* is empty/],
        [$study, "study name", qr/Invalid cBioPortal meta line/],
        [$study, "name: One\nname: Two", qr/duplicate key <name>/],
        [$study, "name: Only", qr/missing <cancer_study_identifier>/],
        [$study, "name:  \ncancer_study_identifier: acyc_mgh_2016", qr/missing <name>/],
        ['other/meta_study.txt', 'x', qr/one <meta_study/],
        ['study/meta_clinical_sample.txt', "genetic_alteration_type: MUTATION", qr/one SAMPLE_ATTRIBUTES/],
        ['study/meta_extra.txt', $files->{'study/meta_clinical_patient.txt'}, qr/multiple PATIENT_ATTRIBUTES/],
        ['study/meta_clinical_sample.txt', $meta =~ s/data_filename:.*/data_filename: absent.txt/r, qr/missing data file/],
        ['study/meta_clinical_sample.txt', $meta =~ s/cancer_study_identifier:.*/cancer_study_identifier: wrong/r, qr/references study <wrong>/],
        [$patient, "# no data", qr/no.*header row/],
        [$patient, "PATIENT_ID\t\"unfinished", qr/Cannot parse cBioPortal clinical header/],
        [$patient, "PATIENT_ID\t\tSEX", qr/empty column/],
        [$patient, "PATIENT_ID\tPATIENT_ID", qr/duplicate column/],
        [$patient, "ID\nX", qr/missing required column <PATIENT_ID>/],
        [$patient, "PATIENT_ID\nX\tY", qr/2 values but 1 columns/],
        [$patient, $files->{$patient} . "\n\"unfinished", qr/Cannot parse cBioPortal clinical data/],
        [$patient, "PATIENT_ID\nX\nX", qr/duplicate PATIENT_ID/],
        [$patient, "PATIENT_ID\nX", qr/unknown PATIENT_ID/],
        [$sample, "PATIENT_ID\tSAMPLE_ID\nACCX12\t", qr/without <SAMPLE_ID>/],
        [$sample, "PATIENT_ID\tSAMPLE_ID\nACCX12\tA\nACCX12\tA", qr/duplicate SAMPLE_ID/],
        [$case, $unknown, qr/references study <unrelated>/],
        ['study/case_lists/copy.txt', $files->{$case}, qr/duplicate case-list/],
        ['./study/meta_study.txt', 'x', qr/duplicate file/],
        ['../meta_study.txt', 'x', qr/Unsafe cBioPortal package path/],
        ['/study/sample.txt', 'x', qr/Unsafe cBioPortal package path/],
        ['', 'x', qr/empty file name/],
        ['study/extra.txt', {}, qr/must contain text/],
    ) {
        my $data = {files => {%$files, $bad->[0] => $bad->[1]}};
        throws_ok { source_adapter({data => $data}, 'cbioportal')->load } $bad->[2], "$bad->[0]: $bad->[2]";
    }
};

subtest 'case membership takes precedence over user overrides' => sub {
    my $pkg = memory_fixture();
    my $files = $pkg->{files};
    delete @{$files}{qw(study/meta_clinical_patient.txt study/data_clinical_patient.txt)};
    $files->{'study/meta_study.txt'} = "cancer_study_identifier: acyc_mgh_2016\nname: Example";
    $files->{'study/data_clinical_sample.txt'} = join "\n", "#Patient\t\tSample",
        "PATIENT_ID\tSAMPLE_ID", "P1\tA", "# comment", "P1\tB";
    $files->{'study/case_lists/cases_all.txt'} =~ s/^case_list_ids:.*$/case_list_ids: A\tB/m;
    $files->{'study/case_lists/archive/notes'} = undef;
    $files->{'study/meta_unused.txt'} = '# no metadata';
    $files->{'study/meta_notes.txt'} = 'not a meta file';
    $files->{'study/meta_empty.txt'} = 'genetic_alteration_type: CLINICAL';
    $files->{'study/meta_extra.txt'} = 'name: ignored';
    $files->{'outside/notes.txt'} = 'not in study';
    my $overrides = {
        datasets => { id => 'other', info => { tags => [qw(x y)], omitted => undef } },
        cohorts => { id => 'other', name => 'wrong', cohortSize => 99, description => 'Reviewed' },
    };
    my $engine = Convert::Pheno->new({method => 'cbioportal2bff', data => $pkg, collect_report => 1,
        entities => [qw(individuals biosamples datasets cohorts)], derived_entity_overrides => $overrides});
    my $bundle = $engine->_run_bundle_view;
    my $cohort = $bundle->primary_entity('cohorts');
    my $dataset = $bundle->primary_entity('datasets');
    is($cohort->{cohortSize}, 1, 'two samples, one person without a clinical patient table');
    isnt($cohort->{id}, 'other', 'case list id preserved');
    is($cohort->{description}, 'Reviewed', 'other cohort metadata can be added');
    is($dataset->{id}, 'other', 'dataset identifier can be changed');
    is($dataset->{description}, 'cBioPortal study acyc_mgh_2016.', 'description defaults to the study id');
    is_deeply($dataset->{info}{tags}, [qw(x y)], 'retains user tags');
    ok(!exists $dataset->{info}{omitted}, 'ignores absent values');
    $dataset->{info}{tags}[0] = 'updated';
    is($overrides->{datasets}{info}{tags}[0], 'x', 'result and caller data are independent');
    $files->{'study/data_clinical_sample.txt'} = "PATIENT_ID\tSAMPLE_ID";
    throws_ok { source_adapter({data => $pkg}, 'cbioportal')->load } qr/does not contain any patients/,
        'a study cannot have neither patients nor samples';
};

subtest 'a sample measurement and its procedure survive individuals-only output' => sub {
    my $dir = Path::Tiny->tempdir;
    my $file = $dir->child('mapping.json');
    my $doc = LoadFile('t/fixtures/cbioportal/in/cbioportal_mapping.yaml');
    my $assay = {id => 'LOCAL:TMB', label => 'Tumor mutation burden'};
    my $unit = {id => 'LOCAL:unit', label => 'Mutations per megabase'};
    my $procedure = {id => 'LOCAL:sequencing', label => 'Sequencing'};
    $doc->{beacon}{biosamples}{rules}[0]{measurements} = {rules => [{
        sourceField => 'TMB_NONSYNONYMOUS', assayCode => {term => $assay},
        measurementValue => {quantity => {unit => {term => $unit}}},
        procedure => {procedureCode => {term => $procedure}},
    }]};
    $file->spew_raw(encode_json($doc));
    my $engine = Convert::Pheno->new({method => 'cbioportal2bff', data => memory_fixture(),
        mapping_file => "$file", schema_file => 'share/schema/mapping-v2.json', collect_report => 1,
        entities => ['individuals'], test => 1});
    my $p = $engine->cbioportal2bff->[0];
    my $m = $p->{info}{phenopacket}{biosamples}[0]{measurements}[0];
    is_deeply($m->{assay}, $assay, 'embedded sample retains its assay');
    is($m->{value}{quantity}{value}, 4.5, 'sample quantity retained');
    is_deeply($m->{procedure}, {code => $procedure}, 'measurement procedure uses the Phenopackets field');
    my %checks = map {$_->{target} => $_->{status}} @{$engine->conversion_report->{stages}[0]{checks}};
    my $prefix = 'info.phenopacket.biosamples.measurements';
    is($checks{"$prefix.assay"}, 'assigned', 'embedded assay reported');
    is($checks{"$prefix.procedure.code"}, 'assigned', 'embedded procedure reported');
    is($checks{"$prefix.timeObserved.timestamp"}, 'defaulted', 'no invented collection date');
};

subtest 'a mapping can annotate but not rewrite patient and sample identities' => sub {
    my $dir = Path::Tiny->tempdir;
    my $file = $dir->child('mapping.json');
    my $convert = sub {
        my ($edit, $package) = @_;
        my $doc = LoadFile('t/fixtures/cbioportal/in/cbioportal_mapping.yaml');
        $edit->($doc->{beacon}{individuals}, $doc->{beacon}{biosamples});
        $file->spew_raw(encode_json($doc));
        my $engine = Convert::Pheno->new({method => 'cbioportal2bff', data => $package || memory_fixture(),
            mapping_file => "$file", schema_file => 'share/schema/mapping-v2.json', collect_report => 1,
            entities => [qw(individuals biosamples)], test => 1});
        return $engine->_run_bundle_view;
    };
    my $diagnosis = {term => {id => 'OncoTree:ACYC', label => 'Reviewed diagnosis'}};
    my $bundle = $convert->(sub {
        $_[0]{diseases} = {rules => [{sourceField => 'STUDY', diseaseCode => $diagnosis}]};
    });
    is($bundle->primary_entity('individuals')->{diseases}[0]{diseaseCode}{label}, 'Reviewed diagnosis',
        'explicit diagnosis replaces sample-derived disease');
    is($bundle->primary_entity('biosamples')->{histologicalDiagnosis}{label}, 'Adenoid Cystic Carcinoma',
        'sample retains its own diagnosis');
    my $skip = $convert->(sub { $_[1]{rules}[0]{when} = {values => ['unmatched']} });
    is($skip->primary_entity('biosamples')->{id}, $bundle->primary_entity('biosamples')->{id},
        'a nonmatching augmentation rule does not drop the sample');
    my $package = memory_fixture();
    $package->{files}{'study/data_clinical_patient.txt'} =~ s/^ACCX12\t.*$/ACCX12\t/m;
    throws_ok { $convert->(sub {}, $package) } qr/sex source is populated/,
        'an empty required column is not an implicit sex mapping';
    for my $rule (
        [sub { $_[0]{id}{sourceFields} = ['STUDY'] }, qr/cannot rewrite PATIENT_ID/],
        [sub { $_[1]{defaults}{id} = {sourceField => 'PLATFORM'} }, qr/cannot rewrite SAMPLE_ID/],
        [sub { $_[1]{defaults}{individualId} = {sourceField => 'PLATFORM'} }, qr/cannot relink SAMPLE_ID/],
        [sub { push @{$_[1]{rules}}, {sourceField => 'PLATFORM'} }, qr/multiple biosamples/],
    ) {
        throws_ok { $convert->($rule->[0]) } $rule->[1], 'rejects inconsistent sample graph';
    }
};

subtest 'reject unusable study packages before conversion' => sub {
    my $dir = Path::Tiny->tempdir;
    my $broken = $dir->child('broken.zip');
    $broken->spew('not a zip');
    my $duplicate = write_fixture_zip('' . $dir->child('duplicate.zip'), {'a//b' => 'foo', 'a/b' => 'bar'});
    my $files = memory_fixture()->{files};
    $files->{'study/data_clinical_sample.txt'} = "\xff";
    my $invalid = write_fixture_zip('' . $dir->child('invalid.zip'), $files);
    for my $case (
        [{}, qr/requires a study directory/],
        [{in_file => ''}, qr/requires a study directory/],
        [{in_file => 'no-study.zip'}, qr/must be a study directory/],
        [{in_file => 't/37-cbioportal.t'}, qr/must be a study directory/],
        [{in_file => "$broken"}, qr/ZIP|meta_study/],
        [{in_file => $duplicate}, qr/duplicate/],
        [{in_file => $invalid}, qr/data_clinical_sample\.txt> is not valid UTF-8/],
        [{data => []}, qr/must contain a <files>/],
        [{data => {files => []}}, qr/must contain a <files>/],
    ) {
        throws_ok { source_adapter($case->[0], 'cbioportal')->load } $case->[1], 'invalid package rejected';
    }
};

done_testing();
