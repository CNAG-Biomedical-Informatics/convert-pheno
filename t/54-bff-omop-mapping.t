use strict;
use warnings;
use lib qw(./lib ../lib t/lib);
use Test::More;
use File::Temp qw(tempdir);
use JSON::XS ();
use Storable qw(dclone);
use Test::ConvertPheno qw(build_convert test_ohdsi_db_dir load_json_file write_json_file slurp_file slurp_zip_member);
use Convert::Pheno::IO::CSVHandler qw(read_mapping_file);
use Convert::Pheno::OMOP::Vocabulary qw(resolve_standard_concept);
use Convert::Pheno::DB::SQLite qw(open_connections_SQLite close_connections_SQLite);
use Convert::Pheno::HTTP::Service qw(catalog execute_files);

my $tmp = tempdir(CLEANUP => 1);
my $db = test_ohdsi_db_dir();
my $mapping = 't/fixtures/bff/2.0.0/in/terminology.yaml';
my $schema = 'share/schema/mapping-v2.json';
my $data = load_json_file('t/fixtures/bff/2.0.0/in/local-terms.json');
my $before = dclone($data);
my $convert = build_convert(method => 'bff2omop', in_textfile => 0,
    data => $data, ohdsi_db => 1, path_to_ohdsi_db => $db,
    mapping_file => $mapping, term_audit_file => "$tmp/audit.tsv");
my $output = $convert->bff2omop;
is($output->{PERSON}[0]{gender_concept_id}, 8532, 'unlisted terms use normal resolution');
is($output->{CONDITION_OCCURRENCE}[0]{condition_concept_id}, 4112343, 'reviewed ID resolves through OHDSI');
is($output->{PROCEDURE_OCCURRENCE}[0]{procedure_concept_id}, 4163872, 'reviewed label resolves through OHDSI');
is($output->{CONDITION_OCCURRENCE}[0]{condition_source_value}, $data->[0]{diseases}[0]{diseaseCode}{label}, 'original source label retained');
is($output->{CONDITION_OCCURRENCE}[0]{condition_source_concept_id}, 0, 'target is not misrepresented as original source concept');
is_deeply($data, $before, 'caller-owned BFF remains unchanged');
my $audit;
{
    open my $fh, '<', "$tmp/audit.tsv" or die $!;
    local $/; $audit = <$fh>;
}
like($audit, qr/mapped_identifier_standard/, 'audit identifies reviewed identifier mapping');
like($audit, qr/mapped_domain_label_exact/, 'audit identifies reviewed label query');
like($audit, qr/LOCAL:viral-pharyngitis/, 'audit retains original identifier');
like($audit, qr/SNOMED:195662009/, 'audit includes reviewed query and result');

subtest 'OMOP limits the source value, not the term or lookup' => sub {
    my $copy = dclone($data);
    my $person = $copy->[0];
    my $fifty = "\x{03bc}" x 50;
    my $long = 'Local label ' . ('x' x 39);
    my $id = $person->{diseases}[0]{diseaseCode}{id};
    $person->{diseases} = [ map { +{ diseaseCode => { id => $id, label => $_ } } } ($fifty,$long,$long) ];
    $person->{geographicOrigin} = { id => 'GAZ:local', label => $long };
    $person->{treatments} = [{ treatmentCode => {label => 'Example'},
        doseIntervals => [{quantity => {value => 0, unit => {id => 'UCUM:mg', label => $long}}}] }];
    my $original = dclone($copy);
    my $engine = build_convert(method => 'bff2omop', data => $copy, in_textfile => 0,
        ohdsi_db => 1, path_to_ohdsi_db => $db, mapping_file => $mapping,
        collect_report => 1, term_audit_file => "$tmp/long.tsv");
    my $tables = $engine->bff2omop;
    my $conditions = $tables->{CONDITION_OCCURRENCE};
    is_deeply([map {$_->{condition_source_value}} @$conditions], [$fifty,$id,$id],
        '50 characters fit; longer labels use the original ID, including cached hits');
    is_deeply([map {$_->{condition_concept_id}} @$conditions], [(4112343) x 3], 'reviewed lookup unchanged');
    is($tables->{PERSON}[0]{ethnicity_source_value}, 'GAZ:local', 'source-only origin uses the same limit');
    is($tables->{DRUG_EXPOSURE}[0]{dose_unit_source_value}, 'UCUM:mg', 'source-only dose unit');
    is_deeply($copy, $original, 'original terms unchanged');
    my $stage = $engine->conversion_report->{stages}[0];
    is($stage->{counts}{field}{source_id_used}, 4, 'reports each substitution once');
    my ($check) = grep { $_->{target} eq 'CONDITION_OCCURRENCE.condition_source_value' } @{$stage->{checks}};
    is($check->{count}, 2, 'report points to the source column, not the matched concept');
    like(slurp_file("$tmp/long.tsv"), qr/\Q$id\E\t\Q$long\E\tSNOMED:195662009/, 'TSV keeps the original label alongside the ID and alias');
};

subtest 'overlong source values without a usable ID' => sub {
    my $long = 'Unmapped label ' . ('x' x 40);
    my $input = [{id => 'synthetic', sex => {label => 'Female'}, diseases => [
        {diseaseCode => {label => $long}},
        {diseaseCode => {label => $long, id => 'LOCAL:' . ('x' x 50)}},
        {diseaseCode => {label => $long, id => 'NCIT:NA0000'}},
    ]}];
    my $engine = build_convert(method => 'bff2omop', data => $input, in_textfile => 0,
        ohdsi_db => 1, path_to_ohdsi_db => $db, collect_report => 1);
    my @warnings;
    local $SIG{__WARN__} = sub {push @warnings, @_};
    my $rows = $engine->bff2omop->{CONDITION_OCCURRENCE};
    is_deeply([map {$_->{condition_source_value}} @$rows], ['','',''], 'row retained, no invented text or partial code');
    is($engine->conversion_report->{stages}[0]{counts}{field}{left_blank}, 3, 'all blanks flagged');
    is(scalar @warnings, 1, 'one warning for the run');
    like($warnings[0], qr/source fields left blank: 3/, 'warning gives the count');
    unlike($warnings[0], qr/Unmapped label|LOCAL:|NCIT:/, 'no term values in warnings');
};

my $compiled = read_mapping_file({mapping_file => $mapping, schema_file => $schema});
my $unsupported = eval {
    build_convert(method => 'bff2pxf', in_textfile => 0, data => $data,
        mapping_file => $mapping)->bff2pxf;
    1;
};
ok(!$unsupported, 'OMOP terminology mapping is not silently ignored on another BFF route');
like($@, qr/only for bff2omop/, 'explains the mapping scope');
sub mapped_lookup {
    my ($query, $term, $domain) = @_;
    my $instance = build_convert(method => 'bff2omop', ohdsi_db => 1, path_to_ohdsi_db => $db);
    $instance->{_omop_terminology} = {'diseases.diseaseCode' => {query => $query}};
    open_connections_SQLite($instance);
    my $result = resolve_standard_concept({self => $instance, term => $term,
        domain => $domain // 'Condition', mapping_type => 'disease', source_field => 'diseases.diseaseCode'});
    close_connections_SQLite($instance);
    return $result;
}
my $term = {id => 'LOCAL:test', label => 'Acute viral pharyngitis'};
subtest 'a partial alias list leaves unlisted values alone' => sub {
    my $query = {from => 'id', column => 'id', aliases => {'LOCAL:other' => 'OHDSI:4112343'}};
    my $result = mapped_lookup($query, {id => 'ICD10CM:E11', label => 'Original label'});
    is($result->{concept_id}, 201826, 'unlisted ID still follows Maps to');
    is($result->{source_concept_id}, 1567956, 'original ICD10CM concept is retained');
    is($result->{decision_reason}, 'identifier_maps_to_standard', 'not attributed to the mapping');
    my $by_label = mapped_lookup($query, $term);
    is($by_label->{decision_reason}, 'domain_label_exact', 'unlisted local ID can still use its label');
};

for my $id ('OHDSI:4163872', 'OHDSI:999999999', 'SNOMED:428251008') {
    my $result = mapped_lookup({from => 'id', column => 'id', aliases => {'LOCAL:test' => $id}}, $term);
    is($result->{concept_id}, 0, "invalid or wrong-domain ID $id cannot be rescued by the source label");
    like($result->{decision_reason}, qr/^mapped_/, 'failed mapping is also visible in the audit reason');
}
my $mapped = mapped_lookup({from => 'id', column => 'id', aliases => {'LOCAL:test' => 'ICD10CM:E11'}}, $term);
is($mapped->{concept_id}, 201826, 'configured nonstandard concept follows Maps to');
is($mapped->{target_label}, 'Type 2 diabetes mellitus', 'canonical label comes from database');
$mapped = mapped_lookup({from => 'id', column => 'id', aliases => {'ICD10CM:E11' => 'OHDSI:4112343'}}, {id => 'ICD10CM:E11', label => 'Original label'});
is($mapped->{source_concept_id}, 1567956, 'a genuine original source concept is retained');
is($mapped->{source_value}, 'Original label', 'reviewed ID does not replace source text');
$mapped = mapped_lookup({from => 'value', aliases => {'Local oral' => 'Oral'}}, {label => 'Local oral'}, 'Observation');
is($mapped->{concept_id}, 0, 'ambiguous alias is not automatically accepted');
is($mapped->{decision_reason}, 'mapped_label_ambiguous', 'ambiguity remains explicit');
$mapped = mapped_lookup({from => 'id', aliases => {'LOCAL:test' => '2 - Asthma'}}, $term);
is($mapped->{concept_id}, 0, 'a reviewed exact alias is not silently rewritten');

for my $case ('target', 'field', 'from', 'id') {
    my $bad = dclone($compiled);
    $bad->{target}{model} = 'beacon' if $case eq 'target';
    $bad->{terminology}{geographicOrigin} = delete $bad->{terminology}{'diseases.diseaseCode'} if $case eq 'field';
    $bad->{terminology}{'diseases.diseaseCode'}{query}{from} = 'field' if $case eq 'from';
    $bad->{terminology}{'diseases.diseaseCode'}{query}{aliases}{'LOCAL:viral-pharyngitis'} = '4112343' if $case eq 'id';
    write_json_file("$tmp/bad.json", $bad);
    my $ok = eval { read_mapping_file({mapping_file => "$tmp/bad.json", schema_file => $schema}); 1 };
    ok(!$ok, "schema rejects invalid $case");
}

{
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = $db;
    my ($route) = grep {$_->{id} eq 'bff2omop'} @{catalog()->{data}};
    ok(grep($_->{name} eq 'mapping' && !$_->{required}, @{$route->{input}{files}}), 'desktop catalog exposes optional terminology mapping');
    my $result = execute_files('bff2omop', {options => {}}, {
        source => [{path => 't/fixtures/bff/2.0.0/in/local-terms.json', filename => 'local-terms.json'}],
        mapping => [{path => $mapping, filename => 'terminology.yaml'}],
    }, {workspace => $tmp});
    ok(@{$result->{artifacts}}, 'HTTP file conversion accepts optional mapping');
}

subtest 'Desktop and Excel attach the length note to the source, not the matched term' => sub {
    local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = $db;
    my $copy = dclone($data);
    my $label = 'A synthetic source label longer than fifty characters';
    $copy->[0]{diseases}[0]{diseaseCode}{label} = $label;
    write_json_file("$tmp/long.json", $copy);
    my $out = tempdir(CLEANUP => 1);
    my $result = execute_files('bff2omop',
        {options => {term_audit => 'xlsx', conversion_report => JSON::XS::true}}, {
            source => [{path => "$tmp/long.json", filename => 'long.json'}],
            mapping => [{path => $mapping, filename => 'terminology.yaml'}],
        }, {workspace => $out, native => 1, directory => $out});
    my ($row) = grep { $_->{source_field} eq 'diseases.diseaseCode' } @{$result->{meta}{terminologyAudit}{rows}};
    is($row->{source_label}, $label, 'unmodified source label in review');
    like($row->{source_value_note}, qr/50 characters: used source ID/, 'note travels with the source');
    is($row->{review_action}, 'keep', 'a formatting change is not a failed match');
    my $file = "$out/term-audit.xlsx";
    like(slurp_zip_member($file, 'xl/comments1.xml'), qr/ref="E\d+".*used source ID/s, 'Excel note on source_label');
    like(slurp_zip_member($file, 'xl/sharedStrings.xml'), qr/>\Q$label\E</, 'original label remains intact');
    unlike(slurp_file("$out/conversion-report.json"), qr/\Q$label\E|LOCAL:viral/, 'exported counts contain no source data');
};

done_testing;
