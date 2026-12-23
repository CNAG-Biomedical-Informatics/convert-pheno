use strict;
use warnings;
use lib 't/lib';
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Test::More;
use Test::ConvertPheno qw(build_convert test_ohdsi_db_dir);
use Convert::Pheno::HTTP::Service qw(search_terms);
use Convert::Pheno::HTTP::Preview qw(mapping_preview);
use Convert::Pheno::IO::CSVHandler qw(read_mapping_file);

my $dir = tempdir( CLEANUP => 1 );
my $input = "$dir/input.csv";
my $mapping = "$dir/mapping.yaml";
my $audit = "$dir/audit.tsv";
path($input)->spew_utf8(<<'CSV');
Patient,Sex,Diagnosis,Finding
P1,Female,Ashtma,0001250
P2,Female,NCIT:C28397,HP:0001250
P3,Female,HP:C28397,HP:0001250
P4,Female,Asthma,HP:0001250
P5,Female,Reviewed,HP:0001250
CSV
my $yaml = <<'YAML';
mappingVersion: 2
source: {profile: csv}
target: {model: beacon, schemaVersion: 2.0.0}
project: {id: study, version: '1'}
defaults: {ontology: ncit}
records: {}
beacon:
  individuals:
    id: {sourceFields: [Patient], primaryKey: Patient}
    sex: {sourceField: Sex, query: {from: value}}
    diseases:
      rules:
        - sourceField: Diagnosis
          diseaseCode:
            terms:
              Reviewed: {id: 'NCIT:C28397', label: 'Reviewed label'}
            query: {from: value, column: id, aliases: {Ashtma: 'NCIT:C28397'}}
    phenotypicFeatures:
      defaults:
        featureType: {ontology: hpo, query: {from: value, column: id}}
      rules:
        - sourceField: Finding
YAML

sub convert {
    my ($text, %extra) = @_;
    path($mapping)->spew_utf8($text);
    return build_convert(
        method       => 'csv2bff',
        in_file      => $input,
        mapping_file => $mapping,
        sep          => ',',
        search       => 'fuzzy',
        %extra,
    )->csv2bff;
}

my $rows = convert( $yaml, term_audit_file => $audit );
is_deeply( $rows->[0]{diseases}[0]{diseaseCode},
    { id => 'NCIT:C28397', label => 'Asthma' }, 'a reviewed ID alias gets its database label' );
is( $rows->[1]{diseases}[0]{diseaseCode}{label}, 'Asthma', 'an unaliased identifier is used as supplied' );
is( $rows->[2]{diseases}[0]{diseaseCode}{id}, 'NCIT:NA0000', 'a wrong prefix cannot match a local code' );
is( $rows->[3]{diseases}[0]{diseaseCode}{id}, 'NCIT:NA0000', 'a label never rescues an ID lookup' );
is( $rows->[4]{diseases}[0]{diseaseCode}{label}, 'Reviewed label', 'terms bypasses the ID query for listed values' );
is( $rows->[0]{sex}{label}, 'Female', 'an omitted column still searches by label' );
for my $row ( @$rows[0,1] ) {
    is_deeply( $row->{phenotypicFeatures}[0]{featureType},
        { id => 'HP:0001250', label => 'Seizure' }, 'shared HPO lookup preserves leading zeros with or without a prefix' );
}
my $log = path($audit)->slurp_utf8;
like( $log, qr/\tAshtma\tAshtma\tNCIT:C28397\tid\tAsthma\tNCIT:C28397\tncit\tfuzzy\texact\t/, 'audit keeps the original value and exact ID query' );
like( $log, qr/\tDiagnosis\tNCIT:C28397\t[^\n]*\tcache\texact\t/, 'a repeated ID reuses the result' );
like( $log, qr/\tReviewed\t[^\n]*\tmapping\tdirect_term\t/, 'audit distinguishes a direct assignment' );
like( $log, qr/\tHP:C28397\t[^\n]*\tinvalid_identifier\t/, 'audit identifies an incorrect prefix' );

my $fixed = $yaml =~ s/from: value, column: id, aliases: \{Ashtma: 'NCIT:C28397'\}/literal: C28397, column: id/r;
is( convert($fixed)->[0]{diseases}[0]{diseaseCode}{label}, 'Asthma', 'a fixed code can also fetch a label' );
my $ohdsi = $yaml =~ s/sourceField: Sex, query: \{from: value\}/sourceField: Sex, ontology: ohdsi, query: {column: id, literal: 'Gender:F'}/r;
my %vocabulary = ( ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir() );
is( convert($ohdsi, %vocabulary)->[0]{sex}{id}, 'Gender:F', 'OHDSI identifier uses vocabulary and concept code' );
is( convert( $ohdsi =~ s/Gender:F/Other:F/r, %vocabulary )->[0]{sex}{id}, 'OHDSI:NA0000', 'a different vocabulary cannot supply the same code' );
is( convert( $ohdsi =~ s/Gender:F/F/r, %vocabulary )->[0]{sex}{id}, 'OHDSI:NA0000', 'a bare OHDSI code is not a unique identifier' );

{
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = test_ohdsi_db_dir();
    my $folder = path($dir)->child('preview');
    $folder->mkpath;
    my $preview = mapping_preview(
        {profile => 'csv', source => $input, text => $ohdsi, options => {separator => ','}},
        $folder,
    );
    is( $preview->{individuals}[0]{sex}{id}, 'Gender:F', 'Desktop opens the installed OHDSI database when the mapping requests it' );
}

{
    my $folder = path($dir)->child('trace');
    $folder->mkpath;
    my $sample = $folder->child('input.csv');
    $sample->spew_utf8("Patient,Sex,Diagnosis,Finding\nP1,,Reviewed,\n002,Female,Reviewed,0001250\n");
    my $preview = mapping_preview(
        {profile=>'csv', source=>"$sample", text=>$yaml, options=>{separator=>','}, reportExamples=>1},
        $folder,
    );
    my ($skipped, $written) = @{$preview->{rowPreviews}};
    ok( !exists $skipped->{individualIndex} && $skipped->{omissions}[0]{skipped}, 'skipped row has no output index' );
    is( $written->{row}, 2, 'row after a skipped row keeps its input position' );
    is( $preview->{individuals}[$written->{individualIndex}]{id}, '002', 'correct output index and leading zeroes' );
    my ($term) = grep { $_->{status} eq 'assigned' } @{$written->{checks}};
    is( $term->{example}{output}, 'NCIT:C28397', 'term assignment captured from the converter' );
}

my $omim = $fixed =~ s/literal: C28397/literal: 'OMIM:101400'/r;
$omim =~ s/          diseaseCode:\n/          diseaseCode:\n            ontology: omim\n/;
is( convert($omim, term_audit_file => $audit)->[0]{diseases}[0]{diseaseCode}{id},
    'OMIM:NA0000', 'a code with conflicting labels needs review' );
like( path($audit)->slurp_utf8, qr/\tidentifier_ambiguous\t/, 'ambiguous ID is distinct from a missing code' );

path($mapping)->spew_utf8( $yaml =~ s/column: id/column: unknown/r );
{
    my $messages = '';
    local *STDOUT;
    open STDOUT, '>', \$messages or die $!;
    eval { read_mapping_file({mapping_file => $mapping, schema_file => 'share/schema/mapping-v2.json', self_validate_schema => 0}) };
    ok( $@ && $messages =~ m{/query/column}, 'the schema rejects unknown lookup columns' );
}

my $redcap = $yaml =~ s/profile: csv/profile: redcap/r;
$redcap =~ s/records: \{\}/records: {baseline: {strategy: firstNonNull, sourceFields: [Sex]}}/;
$redcap =~ s/sourceField: Sex, query: \{from: value\}/sourceField: Sex, query: {from: value, column: id}/;
path($mapping)->spew_utf8($redcap);
path($input)->spew_utf8("Patient,Sex,Diagnosis,Finding\nP1,C16576,Ashtma,\nP1,,Ashtma,\n");
my $dictionary = "$dir/dictionary.csv";
path($dictionary)->spew_utf8("Variable / Field Name;Choices, Calculations, OR Slider Labels\nSex;C16576, Local label\n");
my $records = build_convert(
    method => 'redcap2bff', in_file => $input, sep => ',', redcap_dictionary => $dictionary,
    mapping_file => $mapping, term_audit_file => $audit,
)->redcap2bff;
is_deeply( [map { $_->{sex}{label} } @$records], ['Female','Female'], 'REDCap uses the original code, including on a later visit' );
like( path($audit)->slurp_utf8, qr/\tC16576\tLocal label\tC16576\tid\tFemale\t/, 'the dictionary label remains available in the audit' );

path($mapping)->spew_utf8(<<'YAML');
mappingVersion: 2
source: {profile: sdtm}
target: {model: beacon, schemaVersion: 2.0.0}
project: {id: study, version: '1'}
defaults: {ontology: ncit}
terminology:
  LB.LBTESTCD:
    query: {from: value, column: id, aliases: {ALT: 'NCIT:C64433'}}
YAML
my $sdtm = build_convert(
    method => 'datasetjson2bff', in_files => [sort glob 't/fixtures/dataset-json/1.1/in/*.json'],
    mapping_file => $mapping, term_audit_file => $audit,
)->datasetjson2bff;
is( $sdtm->[0]{measures}[0]{assayCode}{label}, 'Alanine Aminotransferase Measurement', 'SDTM queries the same code column' );
like( path($audit)->slurp_utf8, qr/\tLB\.LBTESTCD\tALT\t[^\t]*\tNCIT:C64433\tid\t/, 'SDTM audit links the source code to its ID alias' );

my $search = sub { search_terms({database => 'ncit', column => 'id', query => shift})->{rows} };
is( $search->('NCIT:C28397')->[0]{label}, 'Asthma', 'Desktop inspection accepts the audit query' );
is( $search->('C28397')->[0]{curie}, 'NCIT:C28397', 'Desktop receives a qualified ID for reviewed assignments' );
is_deeply( $search->('HP:C28397'), [], 'Desktop inspection also checks the prefix' );
done_testing;
