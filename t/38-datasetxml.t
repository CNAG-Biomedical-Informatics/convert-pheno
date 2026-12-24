#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Path::Tiny qw(path);
use Storable qw(dclone);
use XML::Fast qw(xml2hash);
use JSON::PP ();
use Test::Exception;
use Test::More;

use Convert::Pheno;
use Convert::Pheno::CDISC::DefineXML qw(load_define_catalog resolve_define_group enrich_dataset_from_define);
use Convert::Pheno::Source qw(source_adapter);
use Test::ConvertPheno qw(slurp_file temp_output_file test_ohdsi_db_dir);

my $fixture_dir = 't/fixtures/dataset-xml/1.0/in';
my $define_file = "$fixture_dir/define.xml";
my @dataset_files = map { "$fixture_dir/$_.xml" } qw(dm mh lb ts);

sub build_datasetxml_converter {
    my (%extra) = @_;
    return Convert::Pheno->new(
        {
            method     => 'datasetxml2bff',
            define_xml => $define_file,
            in_files   => \@dataset_files,
            test       => 1,
            %extra,
        }
    );
}

subtest 'fieldNote uses the Define-XML item description' => sub {
    my $mapping = temp_output_file(suffix => '.yaml');
    my $audit = temp_output_file(suffix => '.tsv');
    path($mapping)->spew_utf8(<<'YAML');
mappingVersion: 2
source: { profile: sdtm }
target: { model: beacon, schemaVersion: 2.3.0 }
project: { id: STUDY-XML-01, version: '1.0' }
defaults: { ontology: ncit }
terminology:
  LB.LBTESTCD:
    query: { from: fieldNote }
YAML
    my $engine = build_datasetxml_converter(
        mapping_file => $mapping, schema_file => 'share/schema/mapping-v2.json', term_audit_file => $audit,
    );
    $engine->datasetxml2bff;
    like(slurp_file($audit), qr/\tLB\.LBTESTCD\tALT\tAlanine Aminotransferase\tLab Test Short Name\tlabel\t/,
        'short code, assay label and field description remain distinct');
};

{
    my $source = source_adapter(
        build_datasetxml_converter(),
        'dataset-xml',
    )->load;

    is( scalar @{ $source->data }, 2, 'Dataset-XML source groups DM participants' );
    is_deeply(
        [ map { $_->{id} } @{ $source->data } ],
        [qw(P001 P002)],
        'Dataset-XML source preserves DM row order'
    );
    is(
        $source->data->[0]{domains}{MH}[0]{MHSEQ},
        1,
        'Define-XML integer metadata controls value coercion'
    );
    ok(
        !defined $source->data->[0]{domains}{DM}[0]{DTHFL},
        'omitted ItemData is normalized as a missing value'
    );
    is(
        $source->artifact('dataset_metadata')->{defineXMLVersion},
        '2.0.0',
        'Dataset-XML source exposes its Define-XML version'
    );
    is(
        $source->artifact('subject_independent_domains')->{TS}[0]{TSVAL},
        'Dataset-XML example study',
        'ReferenceData without USUBJID remains study-level metadata'
    );
    ok( $source->owned, 'normalized Dataset-XML subjects are adapter-owned' );
}

{
    my $define_xml = path($define_file)->slurp_utf8;
    $define_xml =~ s{http://www\.cdisc\.org/ns/def/v2\.0}{http://www.cdisc.org/ns/def/v2.1}g;
    $define_xml =~ s{def:DefineVersion="2\.0\.0"}{def:DefineVersion="2.1.0"};

    my $source = source_adapter(
        Convert::Pheno->new(
            {
                method => 'datasetxml2bff',
                data   => {
                    define => $define_xml,
                    datasets => [ map { path($_)->slurp_utf8 } @dataset_files ],
                },
                test => 1,
            }
        ),
        'dataset-xml',
    )->load;

    is(
        $source->artifact('dataset_metadata')->{defineXMLVersion},
        '2.1.0',
        'Dataset-XML accepts Define-XML 2.1 metadata'
    );
}

{
    my $lb = path("$fixture_dir/lb.xml")->slurp_utf8;
    $lb =~ s{<ItemData ItemOID="IT\.LB\.LBSTNRLO" Value="7"/>}{};
    my $people = Convert::Pheno->new({
        method => 'datasetxml2bff', test => 1,
        data => { define => path($define_file)->slurp_utf8,
                  datasets => [path("$fixture_dir/dm.xml")->slurp_utf8, $lb] },
    })->datasetxml2bff;
    my $quantity = $people->[0]{measurements}[0]{measurementValue};
    is_deeply( $quantity->{_referenceRange}, {high => 56, unit => $quantity->{unit}},
        'Dataset-XML keeps an upper limit without inventing a lower limit' );
}

{
    my $individuals = build_datasetxml_converter()->datasetxml2bff;
    is( scalar @{$individuals}, 2, 'datasetxml2bff emits one individual per DM row' );
    is(
        $individuals->[0]{diseases}[0]{diseaseCode}{id},
        'CDISC:MHDECOD.DIABETES_MELLITUS',
        'Dataset-XML reuses the SDTM disease mapping'
    );
    is(
        $individuals->[0]{measurements}[0]{measurementValue}{value},
        42,
        'Dataset-XML reuses the SDTM numeric measurement mapping'
    );
    is(
        $individuals->[0]{info}{datasetXml}{metaDataVersionOID},
        'MDV.STUDY-XML-01',
        'individual provenance records the resolved Define-XML metadata version'
    );
    ok(
        !exists $individuals->[0]{info}{datasetJson},
        'Dataset-XML provenance is not mislabeled as Dataset-JSON'
    );
}

{
    my $audit_file = temp_output_file( suffix => '.tsv' );
    my $individuals = Convert::Pheno->new(
        {
            method          => 'datasetxml2bff',
            define_xml      => "$fixture_dir/terminology/define.xml",
            in_files        => ["$fixture_dir/terminology/dm.xml"],
            term_audit_file => $audit_file,
            test            => 1,
        }
    )->datasetxml2bff;

    is_deeply(
        $individuals->[0]{ethnicity},
        {
            id    => 'NCIT:C41222',
            label => 'Not Hispanic or Latino',
        },
        'Dataset-XML resolves an explicit Define-XML NCI identifier and canonical label'
    );
    is_deeply(
        $individuals->[1]{ethnicity},
        {
            id    => 'CDISC:ETHNIC.UNKNOWN',
            label => 'Unknown',
        },
        'Dataset-XML retains a source-derived term when Define-XML has no supported NCI identifier'
    );

    my $audit = slurp_file($audit_file);
    like(
        $audit,
        qr/\tDM\.ETHNIC\tNOT HISPANIC OR LATINO\tNot Hispanic or Latino\tC41222\tid\tNot Hispanic or Latino\tNCIT:C41222\tncit\t[^\n]*\tmatched\texact_match\tkeep\tdefine_xml\texact\tnone\t[^\n]*(?:\n|\z)/,
        'terminology audit attributes an authoritative identifier to Define-XML'
    );
    like(
        $audit,
        qr/\tDM\.ETHNIC\tUNKNOWN\tUnknown\t\t\tUnknown\tCDISC:ETHNIC\.UNKNOWN\tcdisc\t[^\n]*\tnot_searched\tnot_searched\treview_source_fallback\tsource_fallback\tfallback_source\tsource_term\t[^\n]*(?:\n|\z)/,
        'terminology audit distinguishes a source-derived fallback'
    );
}

{
    my $bundle = build_datasetxml_converter(
        entities => [qw(individuals datasets cohorts)],
    )->_run_bundle_view;
    is(
        $bundle->entities('datasets')->[0]{name},
        'Dataset-XML example study',
        'TS title prepopulates Dataset-XML dataset metadata'
    );
    is(
        $bundle->entities('cohorts')->[0]{cohortSize},
        2,
        'Dataset-XML derived cohort includes every DM participant'
    );
}

{
    my $individuals = build_datasetxml_converter( source_info => 0 )->datasetxml2bff;
    ok(
        !exists $individuals->[0]{info}{datasetXml},
        '--no-source-info omits raw Dataset-XML rows'
    );
    ok(
        exists $individuals->[0]{info}{phenopacket}{dateOfBirth},
        'semantic Phenopacket metadata remains without raw XML provenance'
    );
}

{
    my $input = {
        define   => path($define_file)->slurp_utf8,
        datasets => [ map { path($_)->slurp_utf8 } @dataset_files ],
    };
    my $before = dclone($input);
    my $convert = Convert::Pheno->new(
        {
            method => 'datasetxml2bff',
            data   => $input,
            test   => 1,
        }
    );
    my $first  = $convert->datasetxml2bff;
    my $second = $convert->datasetxml2bff;

    is_deeply( $input, $before, 'Dataset-XML conversion does not mutate caller input' );
    is_deeply(
        [ map { $_->{id} } @{$second} ],
        [ map { $_->{id} } @{$first} ],
        'an in-memory Dataset-XML converter can be reused'
    );
}

{
    my $pxf = Convert::Pheno->new(
        {
            method     => 'datasetxml2pxf',
            define_xml => $define_file,
            in_files   => \@dataset_files,
            test       => 1,
        }
    )->datasetxml2pxf;
    is_deeply(
        [ map { $_->{subject}{id} } @{$pxf} ],
        [qw(P001 P002)],
        'datasetxml2pxf runs through the shared BFF pipeline'
    );
}

{
    my $tables = Convert::Pheno->new(
        {
            method           => 'datasetxml2omop',
            define_xml       => $define_file,
            in_files         => \@dataset_files,
            ohdsi_db         => 1,
            path_to_ohdsi_db => test_ohdsi_db_dir(),
            test             => 1,
        }
    )->datasetxml2omop;
    is( scalar @{ $tables->{PERSON} }, 2, 'datasetxml2omop emits PERSON rows' );
    is(
        scalar @{ $tables->{CONDITION_OCCURRENCE} },
        2,
        'datasetxml2omop emits condition rows'
    );
    is(
        scalar @{ $tables->{MEASUREMENT} },
        3,
        'datasetxml2omop emits measurement rows'
    );
}

{
    my $bad_dm = path( $dataset_files[0] )->slurp_utf8;
    $bad_dm =~ s/MDV\.STUDY-XML-01/MDV.MISSING/;
    my $input = {
        define   => path($define_file)->slurp_utf8,
        datasets => [
            $bad_dm,
            map { path($_)->slurp_utf8 } @dataset_files[ 1 .. $#dataset_files ],
        ],
    };

    throws_ok(
        sub {
            Convert::Pheno->new(
                {
                    method => 'datasetxml2bff',
                    data   => $input,
                    test   => 1,
                }
            )->datasetxml2bff;
        },
        qr/references missing Define-XML metadata/,
        'Dataset-XML rejects metadata references absent from Define-XML'
    );
}

{
    my $bad_dm = path( $dataset_files[0] )->slurp_utf8;
    $bad_dm =~ s/DEFINE\.STUDY-XML-01/DEFINE.MISSING/;
    my $input = {
        define   => path($define_file)->slurp_utf8,
        datasets => [
            $bad_dm,
            map { path($_)->slurp_utf8 } @dataset_files[ 1 .. $#dataset_files ],
        ],
    };

    throws_ok(
        sub {
            Convert::Pheno->new(
                {
                    method => 'datasetxml2bff',
                    data   => $input,
                    test   => 1,
                }
            )->datasetxml2bff;
        },
        qr/links to Define-XML <DEFINE\.MISSING>/,
        'Dataset-XML validates an optional PriorFileOID against Define-XML'
    );
}

sub define_document {
    my ($metadata) = @_;
    return qq{<ODM xmlns="http://www.cdisc.org/ns/odm/v1.3" ODMVersion="1.3.2"
        xmlns:def="http://www.cdisc.org/ns/def/v2.1" FileType="Snapshot">
        <Study OID="S"><MetaDataVersion OID="V">$metadata</MetaDataVersion></Study></ODM>};
}

subtest 'metadata selection and code identity' => sub {
    my $xml = define_document(<<'XML');
<ItemGroupDef OID="G" Name="dm"><ItemRef ItemOID="I"/></ItemGroupDef>
<ItemDef OID="I" Name="SEX"><CodeListRef CodeListOID="C"/></ItemDef>
<CodeList OID="C">
  <CodeListItem CodedValue="F" Name="Female">
    <Alias Context="local" Name="C000"/>
    <Alias Context="nci:ExtCodeID" Name="NCIT:C16576"/>
    <Alias Context="nci:ExtCodeID" Name="C16576"/>
  </CodeListItem>
  <EnumeratedItem CodedValue="U"/>
</CodeList>
XML
    my $catalog = load_define_catalog($xml);
    my ($provider, $group) = resolve_define_group($catalog, 'S', undef, 'G');
    is( $provider->{defineXMLVersion}, '2.1', 'namespace supplies missing DefineVersion' );
    is( $group->{name}, 'DM', 'group name supplies missing Domain' );
    is_deeply( $group->{columns}[0]{controlledTerms},
        {F => {id => 'C16576', label => 'Female'}, U => {label => 'U'}},
        'accepts equivalent aliases and preserves an unmapped code without inventing an ID' );
    for my $bad (
        [undef, 'V', 'G', qr/missing StudyOID/], ['S', 'V', '', qr/missing ItemGroupOID/],
        ['other', 'V', 'G', qr/missing Define-XML StudyOID/],
        ['S', 'V', 'other', qr/missing Define-XML ItemGroupDef/],
    ) {
        throws_ok { resolve_define_group($catalog, @$bad[0..2]) } $bad->[3];
    }
    my $versions = $xml =~ s{</Study>}{<MetaDataVersion OID="V2"/></Study>}r;
    my $multi = load_define_catalog($versions);
    throws_ok { resolve_define_group($multi, 'S', undef, 'G') } qr/multiple versions/;
    is( (resolve_define_group($multi, 'S', 'V', 'G'))[1]{name}, 'DM', 'explicit version resolves ambiguity' );
    throws_ok { load_define_catalog($versions =~ s/"V2"/"V"/r) } qr/duplicate metadata/;
    throws_ok { load_define_catalog($xml =~ s/NCIT:C16576/C20197/r) } qr/conflicting nci:ExtCodeID/;
    throws_ok { load_define_catalog($xml =~ s{def/v2.1}{def/v1.0}r) } qr/Define-XML v2/;
    throws_ok { load_define_catalog($xml =~ s/Study OID="S"/Study/r) } qr/no.*usable Study/;
};

subtest 'only metadata identified by an OID can enrich a dataset' => sub {
    my $xml = define_document(<<'XML');
<ItemGroupDef/><ItemGroupDef OID=""/>
<ItemGroupDef OID="G" Domain="DM"><ItemRef ItemOID="I"/></ItemGroupDef>
<ItemDef/><ItemDef OID=""/>
<ItemDef OID="I" Name="SEX"><CodeListRef CodeListOID="C"/></ItemDef>
<CodeList/><CodeList OID=""/>
<CodeList OID="C">
  <CodeListItem/><CodeListItem CodedValue=""/>
  <CodeListItem CodedValue="0"><Decode>Unknown</Decode>
    <Alias Name="C000"/><Alias Context="nci:ExtCodeID"/><Alias Context="nci:ExtCodeID" Name="local"/>
  </CodeListItem>
</CodeList>
XML
    $xml =~ s{def/v2.1}{def/v2.0};
    $xml =~ s{<Study OID="S">}{<Study OID=""/><Study OID="S"><MetaDataVersion/><MetaDataVersion OID=""/>};
    my $catalog = load_define_catalog($xml);
    my %ids = (studyOID => 'S', metaDataVersionOID => '', itemGroupOID => 'G');
    my $data = enrich_dataset_from_define(
        {%ids, columns => [{itemOID => 'I'}, {itemOID => 'other'}, {name => 'SEX'}]}, $catalog);
    is($data->{defineXMLVersion}, '2.0', 'version from namespace');
    is_deeply($data->{columns}, [
        {itemOID => 'I', codeListOID => 'C', controlledTerms => {'0' => {label => 'Unknown'}}},
        {itemOID => 'other'}, {name => 'SEX'},
    ], 'matches by OID, not column name, and does not infer a code from a malformed alias');
    is(enrich_dataset_from_define({%ids}, $catalog)->{metaDataVersionOID}, 'V', 'metadata without columns');
    throws_ok { resolve_define_group($catalog, '', 'V', 'G') } qr/missing StudyOID/;
    throws_ok { resolve_define_group($catalog, 'S', 'V', undef) } qr/missing ItemGroupOID/;
};

subtest 'Define-XML rejects ambiguous and dangling column definitions' => sub {
    my $item = '<ItemDef OID="I" Name="SEX"/>';
    my $ref = '<ItemRef ItemOID="I"/>';
    my $group = qq{<ItemGroupDef OID="G" Domain="DM">$ref</ItemGroupDef>};
    my $list = '<CodeList OID="C"/>';
    for my $case (
        ["$item$item", qr/duplicate ItemDef/],
        ["$item$group$group", qr/duplicate ItemGroupDef/],
        ["$list$list", qr/duplicate CodeList/],
        ['<CodeList OID="C"><CodeListItem CodedValue="F"/><EnumeratedItem CodedValue="F"/></CodeList>', qr/duplicate CodedValue/],
        ['<ItemDef OID="I"/>', qr/missing Name/],
        ['<ItemDef OID="I" Name=""/>', qr/missing Name/],
        ['<ItemDef OID="I" Name="X"><CodeListRef/><CodeListRef/></ItemDef>', qr/multiple CodeListRef/],
        ['<ItemDef OID="I" Name="X"><CodeListRef/></ItemDef>', qr/without CodeListOID/],
        ['<ItemDef OID="I" Name="X"><CodeListRef CodeListOID=""/></ItemDef>', qr/without CodeListOID/],
        ['<ItemDef OID="I" Name="X"><CodeListRef CodeListOID="Y"/></ItemDef>', qr/missing CodeList/],
        [$group, qr/missing ItemDef/],
        ['<ItemGroupDef OID="G"/>', qr/does not reference any columns/],
        ['<ItemGroupDef OID="G"><ItemRef/></ItemGroupDef>', qr/without ItemOID/],
        ['<ItemGroupDef OID="G"><ItemRef ItemOID=""/></ItemGroupDef>', qr/without ItemOID/],
        ["$item$group" =~ s/ Domain="DM"//r, qr/missing Domain and Name/],
        ["$item$group" =~ s/Domain="DM"/Domain=""/r, qr/missing Domain and Name/],
        ["$item$group" =~ s/$ref/$ref$ref/r, qr/more than once/],
        [$item . '<ItemDef OID="J" Name="SEX"/>' . ($group =~ s/$ref/$ref<ItemRef ItemOID="J"\/>/r), qr/duplicate column name/],
    ) {
        throws_ok { load_define_catalog(define_document($case->[0])) } $case->[1];
    }
};

subtest 'Dataset-XML validates row identity and distinguishes omission from missing Value' => sub {
    my $dm = path($dataset_files[0])->slurp_utf8;
    my $definition = path($define_file)->slurp_utf8;
    for my $case (
        [$dm =~ s{Dataset-XML/v1.0}{Dataset-XML/v1.1}r, qr/namespace/],
        [$dm =~ s/data:DatasetXMLVersion="1.0.0"//r, qr/missing DatasetXMLVersion/],
        [$dm =~ s/1\.0\.0/2.0.0/r, qr/Unsupported Dataset-XML version/],
        [$dm =~ s{<ClinicalData.*</ClinicalData>}{}sr, qr/exactly one ClinicalData/],
        [$dm =~ s{<ItemGroupData.*</ItemGroupData>}{}sr, qr/any ItemGroupData/],
        [$dm =~ s/StudyOID="[^"]+"//r, qr/missing StudyOID/],
        [$dm =~ s/MetaDataVersionOID="[^"]+"//r, qr/missing StudyOID/],
        [$dm =~ s/ItemGroupOID="IG.DM"//r, qr/without ItemGroupOID/],
        [$dm =~ s/ItemGroupOID="IG.DM" data:ItemGroupDataSeq="2"/ItemGroupOID="IG.LB" data:ItemGroupDataSeq="2"/r,
            qr/multiple ItemGroupOID/],
        [$dm =~ s/data:ItemGroupDataSeq="1"//r, qr/missing ItemGroupDataSeq/],
        [$dm =~ s/ItemGroupDataSeq="2"/ItemGroupDataSeq="1"/r, qr/duplicate ItemGroupDataSeq/],
        [$dm =~ s/ItemOID="IT.DM.USUBJID"//r, qr/without ItemOID/],
        [$dm =~ s/IT.DM.USUBJID/IT.LB.USUBJID/r, qr/outside ItemGroupDef/],
        [$dm =~ s/IT.DM.DOMAIN/IT.DM.USUBJID/r, qr/duplicate ItemOID/],
        [$dm =~ s/Value="P001"//r, qr/missing Value/],
        [$dm =~ s{odm/v1.3}{odm/v2.0}r =~ s/1\.3\.2/2.0/r, qr/ODM 1.3 namespace/],
        [$dm =~ s/ItemGroupOID="IG.DM" data:ItemGroupDataSeq="2"/data:ItemGroupDataSeq="2"/r,
            qr/without ItemGroupOID at row 2/],
        (map { my ($attribute, $error) = @$_;
            [$dm =~ s/($attribute=)"[^"]+"/$1""/r, $error] }
            [DatasetXMLVersion => qr/missing DatasetXMLVersion/], [StudyOID => qr/missing StudyOID/],
            [MetaDataVersionOID => qr/missing StudyOID/], [ItemGroupOID => qr/without ItemGroupOID/],
            [ItemGroupDataSeq => qr/missing ItemGroupDataSeq/], [ItemOID => qr/without ItemOID/]),
    ) {
        my $data = {define => $definition, datasets => [$case->[0]]};
        throws_ok { source_adapter({data => $data}, 'dataset-xml')->load } $case->[1];
    }
};

subtest 'parsed XML retains typed flags and uses one metadata version across domains' => sub {
    my $definition = path($define_file)->slurp_utf8;
    $definition =~ s/Name="COUNTRY" DataType="text"/Name="FLAG" DataType="boolean"/;
    my $dm = path($dataset_files[0])->slurp_utf8;
    $dm =~ s/\s+PriorFileOID="[^"]+"//;
    $dm =~ s/Originator="[^"]+"/SourceSystem="Study software"/;
    $dm =~ s/Value="USA"/Value="false"/;
    $dm =~ s/Value="ESP"/Value="1"/;
    my ($metadata, $domain) = map { scalar xml2hash $_, attr => '-', text => '~' } ($definition, $dm);
    my $data = {define => $metadata, datasets => [$domain]};
    my $before = dclone($data);
    my $loader = source_adapter({data => $data}, 'dataset-xml');
    my $sdtm = $loader->load;
    is_deeply([map {$_->{domains}{DM}[0]{FLAG}} @{$sdtm->data}],
        [JSON::PP::false, JSON::PP::true], 'both boolean spellings survive as JSON booleans');
    is($sdtm->artifact('dataset_metadata')->{sourceSystem}, 'Study software', 'optional source system');
    ok($loader->prepare && $loader->prepare, 'repeated preparation is safe');
    is_deeply($data, $before, 'loading parsed input does not change it');
    $data->{datasets} = [$dm =~ s/Value="false"/Value="not-a-boolean"/r];
    throws_ok { source_adapter({data => $data}, 'dataset-xml')->load } qr/must contain a JSON boolean/;
    $data->{datasets} = [$dm =~ s/Value="false"/Value="not-a-number"/r];
    $data->{define} = $definition =~ s/DataType="boolean"/DataType="float"/r;
    throws_ok { source_adapter({data => $data}, 'dataset-xml')->load } qr/must contain a number/;

    my ($version) = $definition =~ m{(<MetaDataVersion\b.*?</MetaDataVersion>)}s;
    my $second = $version =~ s/OID="MDV.STUDY-XML-01"/OID="V2"/r;
    $data->{define} = $definition =~ s{</Study>}{$second</Study>}r;
    $data->{datasets} = [$dm, $dm =~ s/MetaDataVersionOID="[^"]+"/MetaDataVersionOID="V2"/r];
    throws_ok { source_adapter({data => $data}, 'dataset-xml')->load } qr/inconsistent MetaDataVersionOID/;
};

subtest 'Dataset-XML input contract' => sub {
    throws_ok { load_define_catalog(undef) } qr/must contain a file path/;
    throws_ok { load_define_catalog([]) } qr/must contain a file path/;
    throws_ok { load_define_catalog('<ODM>') } qr/Could not parse XML/;
    my $v2 = define_document('') =~ s{odm/v1.3}{odm/v2.0}r =~ s/1\.3\.2/2.0/r;
    throws_ok { load_define_catalog($v2) } qr/ODM 1.3 namespace/;
    for my $case (
        [{}, qr/requires --define-xml/],
        [{define_xml => ''}, qr/requires --define-xml/],
        [{define_xml => 'missing.xml'}, qr/Define-XML file .* does not exist/],
        [{define_xml => $define_file}, qr/at least one XML/],
        [{define_xml => $define_file, in_file => 'missing.xml'}, qr/Dataset-XML file .* does not exist/],
        [{data => []}, qr/must contain <define>/],
        [{data => {}}, qr/must contain <define>/],
        [{data => {define => '', datasets => {}}}, qr/must contain <define>/],
        [{data => {define => '', datasets => [[]]}}, qr/must contain an XML string/],
        [{data => {define => '', datasets => [undef]}}, qr/must contain an XML string/],
        [{data => {define => '', datasets => ['<ODM>']}}, qr/Could not parse XML/],
    ) {
        throws_ok { source_adapter($case->[0], 'dataset-xml')->load } $case->[1];
    }
};

done_testing();
