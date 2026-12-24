#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use JSON::XS;
use Path::Tiny qw(path);
use Storable qw(dclone);
use Test::Exception;
use Test::More;

use Convert::Pheno;
use Convert::Pheno::Source qw(source_adapter);
use Test::ConvertPheno qw(load_json_file slurp_file temp_output_file);

my @files = sort glob 't/fixtures/dataset-json/1.1/in/*.json';
my @datasets = map { load_json_file($_) } @files;
my ($dm) = grep { $_->{name} eq 'DM' } @datasets;
my ($mh) = grep { $_->{name} eq 'MH' } @datasets;

subtest 'one demographics document is enough; invalid documents identify their source' => sub {
    my $load = sub {
        my $convert = Convert::Pheno->new({method => 'datasetjson2bff', test => 1, @_});
        return source_adapter($convert, 'dataset-json')->load;
    };
    my $file = 't/fixtures/dataset-json/1.1/in/dm.json';
    my $subjects = $load->(in_file => $file)->data;
    is_deeply($load->(data => $dm)->data, $subjects, 'one object is equivalent to one file');
    is_deeply([map {$_->{id}} @$subjects], [qw(P001 P002)], 'both subjects loaded');
    throws_ok { $load->() } qr/at least one JSON file/;
    throws_ok { $load->(data => [{%$dm, datasetJSONVersion => '1.0'}]) }
        qr/schema validation failed.*dataset 1.*datasetJSONVersion/s, 'schema error identifies the document and key';
    throws_ok { $load->(data => [$dm, 'not a dataset']) }
        qr/schema validation failed.*dataset 2/, 'an invalid second document should not expose a cloning error';
};

subtest 'SDTM review distinguishes assigned terms and CDISC definitions' => sub {
    my $mapping = temp_output_file(suffix => '.yaml');
    my $audit = temp_output_file(suffix => '.tsv');
    my $convert = sub {
        my ($rules) = @_;
        path($mapping)->spew_utf8(<<'HEADER' . $rules);
mappingVersion: 2
source: { profile: sdtm }
target: { model: beacon, schemaVersion: 2.3.0 }
project: { id: STUDY-JSON-01, version: '1.0' }
defaults: { ontology: ncit }
terminology:
HEADER
        return Convert::Pheno->new({
            method => 'datasetjson2bff', in_files => \@files, test => 1,
            mapping_file => $mapping, schema_file => 'share/schema/mapping-v2.json',
            term_audit_file => $audit, collect_report => 1,
        })->datasetjson2bff;
    };
    my $individuals = $convert->(<<'RULES');
  AE.AESEV:
    ontology: cdisc
    query:
      from: value
      aliases:
        MILD: Slight or minor in degree, quality or extent.
  VS.VSTESTCD:
    term: { id: NCIT:C92648, label: Body Weight Measurement }
  LB.LBTESTCD:
    query: { from: value }
  LB.LBSTRESU:
    query: { from: fieldNote }
RULES
    is_deeply($individuals->[0]{phenotypicFeatures}[0]{severity}, {id => 'NCIT:C70666', label => 'Mild'},
        'CDISC definition is replaced by the canonical NCIT label');
    my $tsv = slurp_file($audit);
    like($tsv, qr/\tAE\.AESEV\tMILD\t[^\n]*\tcdisc_to_ncit\t/, 'audit identifies both lookup stages');
    like($tsv, qr/\tVS\.VSTESTCD\tWEIGHT\t[^\n]*\tdirect_mapping\t/, 'an assigned assay needs no database search');
    like($tsv, qr/\tLB\.LBTESTCD\tALT\tAlanine Aminotransferase\tAlanine Aminotransferase\tlabel\t/,
        'a value lookup uses the assay name and keeps the original short code');
    like($tsv, qr/\tLB\.LBSTRESU\tU\/L\tU\/L\tStandard Units\tlabel\t/,
        'fieldNote queries the column label rather than the field name or the recorded unit');
    my $copy = dclone(\@datasets);
    my ($lab) = grep { $_->{name} eq 'LB' } @$copy;
    my ($units) = grep { $_->{name} eq 'LBSTRESU' } @{$lab->{columns}};
    $units->{label} = ' ';
    Convert::Pheno->new({
        method => 'datasetjson2bff', data => $copy, in_textfile => 0, test => 1,
        mapping_file => $mapping, schema_file => 'share/schema/mapping-v2.json', term_audit_file => $audit,
    })->datasetjson2bff;
    like(slurp_file($audit), qr/\tLB\.LBSTRESU\tU\/L\tU\/L\tLBSTRESU\tlabel\t/,
        'a blank column label falls back to the variable name, not a previous dataset label');
    $individuals = $convert->(<<'RULES');
  AE.AESEV:
    ontology: ncit
    terms:
      MILD: { id: LOCAL:1, label: Local mild }
    query: { from: value }
  VS.VSTESTCD:
    ontology: ncit
    query: { literal: C92648, column: id }
RULES
    is($individuals->[0]{phenotypicFeatures}[0]{severity}{id}, 'LOCAL:1',
        'reviewed value takes priority over an available NCIT match');
    $tsv = slurp_file($audit);
    like($tsv, qr/\tVS\.VSTESTCD\tWEIGHT\t[^\n]*\tC92648\tid\t[^\t]+\tNCIT:C92648\t/,
        'a literal identifier is looked up, not used as a reviewed label');
    unlike($tsv, qr/\tAE\.AESEV\tMILD\t[^\n]*\tNCIT:C70666\t/, 'no lookup replaces an assignment');
    $individuals = $convert->(<<'RULES');
  AE.AESEV:
    terms:
      MODERATE: { id: NCIT:C61376, label: Moderate }
RULES
    like($individuals->[0]{phenotypicFeatures}[0]{severity}{id}, qr/^CDISC:/,
        'an assignment for a different severity does not request a lookup');
    $individuals = $convert->(<<'RULES');
  LB.LBTESTCD:
    query: { from: value, column: id, aliases: {ALT: 'NCIT:C64433'} }
  MH.MHDECOD:
    terms:
      DIABETES MELLITUS: { id: 'LOCAL:DM', label: Reviewed history }
  DM.COUNTRY:
    query: { from: field }
RULES
    is_deeply($individuals->[0]{measurements}[0]{assayCode},
        {id => 'NCIT:C64433', label => 'Alanine Aminotransferase Measurement'}, 'ID alias resolves to its database label');
    is($individuals->[0]{diseases}[0]{diseaseCode}{id}, 'LOCAL:DM', 'reviewed code applies even when the reported label differs');
    $tsv = slurp_file($audit);
    like($tsv, qr/\tLB\.LBTESTCD\tCOV2\tSARS-CoV-2 RNA\tCOV2\tid\t/,
        'without an alias the identifier query uses the code, not the label');
    like($tsv, qr/\tDM\.COUNTRY\tUSA\tUSA\tCOUNTRY\tlabel\t/, 'field query uses the variable name');
    throws_ok { $convert->("  DM.USUBJID:\n    query: { from: value }\n") }
        qr/do not produce BFF ontology terms/, 'participant identifiers cannot be annotated as concepts';
};

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'datasetjson2bff',
            in_files => \@files,
            test     => 1,
        }
    );
    my $source = source_adapter( $convert, 'dataset-json' )->load;

    is( scalar @{ $source->data }, 2, 'Dataset-JSON source groups rows into DM participants' );
    is_deeply(
        [ map { $_->{id} } @{ $source->data } ],
        [qw(P001 P002)],
        'Dataset-JSON source preserves DM participant order'
    );
    ok( $source->owned, 'normalized Dataset-JSON subjects are adapter-owned' );
    is(
        $source->artifact('dataset_metadata')->{studyOID},
        'STUDY-JSON-01',
        'Dataset-JSON source exposes study metadata'
    );
    ok(
        exists $source->artifact('subject_independent_domains')->{TS},
        'Dataset-JSON source separates subject-independent trial domains'
    );
}

{
    my $audit_file = temp_output_file( suffix => '.tsv' );
    my $convert = Convert::Pheno->new(
        {
            method          => 'datasetjson2bff',
            in_files        => \@files,
            mapping_file    => 't/fixtures/dataset-json/1.1/in/sdtm_terminology.yaml',
            schema_file     => 'share/schema/mapping-v2.json',
            term_audit_file => $audit_file,
            test            => 1,
        }
    );
    my $individuals = $convert->datasetjson2bff;

    is(
        $individuals->[0]{phenotypicFeatures}[0]{severity}{id},
        'NCIT:C70666',
        'Dataset-JSON mapping applies a curated SDTM severity term'
    );
    is(
        $individuals->[0]{measurements}[0]{assayCode}{label},
        'Alanine Aminotransferase Measurement',
        'Dataset-JSON mapping searches a reviewed label alias'
    );
    is(
        $individuals->[0]{diseases}[0]{diseaseCode}{id},
        'NCIT:C26747',
        'the reported history label retains the diabetes subtype'
    );
    is(
        $individuals->[1]{diseases}[0]{diseaseCode}{id},
        'NCIT:C28397',
        'Dataset-JSON mapping supports curated terms without a DB lookup'
    );

    my $audit = slurp_file($audit_file);
    like(
        $audit,
        qr/\tLB\.LBTESTCD\tALT\t[^\t]*\tAlanine Aminotransferase Measurement\tlabel\tAlanine Aminotransferase Measurement\tNCIT:C64433\t/,
        'terminology audit distinguishes an SDTM source code from its reviewed alias query'
    );
}

{
    my $pxf = Convert::Pheno->new(
        {
            method       => 'datasetjson2pxf',
            in_files     => \@files,
            mapping_file => 't/fixtures/dataset-json/1.1/in/sdtm_terminology.yaml',
            schema_file  => 'share/schema/mapping-v2.json',
            test         => 1,
        }
    )->datasetjson2pxf;
    is(
        $pxf->[0]{phenotypicFeatures}[0]{severity}{id},
        'NCIT:C70666',
        'Dataset-JSON terminology enrichment is retained by the PXF pipeline'
    );
}

{
    my $dataset = {
        datasetJSONCreationDateTime => '2026-08-02T10:00:00Z',
        datasetJSONVersion          => '1.1.0',
        studyOID                    => 'SDTM-TERMS',
        metaDataVersionOID          => 'MDV.SDTM-TERMS',
        itemGroupOID                => 'IG.DM',
        name                        => 'DM',
        label                       => 'Demographics',
        records                     => 1,
        columns                     => [
            { itemOID => 'IT.DM.USUBJID', name => 'USUBJID', label => 'Subject', dataType => 'string' },
            { itemOID => 'IT.DM.DOMAIN',   name => 'DOMAIN',   label => 'Domain',  dataType => 'string' },
            { itemOID => 'IT.DM.SEX',      name => 'SEX',      label => 'Sex',     dataType => 'string' },
            { itemOID => 'IT.DM.ETHNIC',   name => 'ETHNIC',   label => 'Ethnicity', dataType => 'string' },
        ],
        rows => [ [ 'P003', 'DM', 'F', 'NOT HISPANIC OR LATINO' ] ],
    };
    my $individuals = Convert::Pheno->new(
        {
            method     => 'datasetjson2bff',
            data       => [$dataset],
            define_xml => 't/fixtures/dataset-xml/1.0/in/terminology/define.xml',
            test       => 1,
        }
    )->datasetjson2bff;
    is_deeply(
        $individuals->[0]{ethnicity},
        { id => 'NCIT:C41222', label => 'Not Hispanic or Latino' },
        'Dataset-JSON can obtain an authoritative NCI term from supplied Define-XML'
    );
}

{
    my $before = JSON::XS->new->canonical->encode(\@datasets);
    my $convert = Convert::Pheno->new(
        {
            method => 'datasetjson2bff',
            data   => \@datasets,
            test   => 1,
        }
    );
    my $individuals = $convert->datasetjson2bff;

    is( scalar @{$individuals}, 2, 'datasetjson2bff emits one individual per USUBJID' );
    is( $individuals->[0]{id}, 'P001', 'datasetjson2bff maps USUBJID to individual id' );
    is( $individuals->[0]{sex}{id}, 'NCIT:C20197', 'datasetjson2bff maps SDTM sex' );
    is(
        $individuals->[0]{measurements}[0]{assayCode}{id},
        'CDISC:LBTESTCD.ALT',
        'datasetjson2bff preserves SDTM test identity as a source-derived CURIE'
    );
    is(
        $individuals->[0]{measurements}[1]{measurementValue}{id},
        'CDISC:LBSTRESC.NEGATIVE',
        'datasetjson2bff maps categorical measurement results'
    );
    is_deeply(
        $individuals->[0]{info}{datasetJson}{unmappedDomains},
        ['QS'],
        'datasetjson2bff identifies retained domains without first-class mappings'
    );
    is(
        $individuals->[1]{info}{phenopacket}{vitalStatus}{status},
        'DECEASED',
        'datasetjson2bff maps the SDTM death flag to Phenopacket provenance'
    );
    is(
        JSON::XS->new->canonical->encode(\@datasets),
        $before,
        'Dataset-JSON conversion does not mutate caller-owned documents'
    );

    my $second_pass = $convert->datasetjson2bff;
    is_deeply(
        [ map { $_->{id} } @{$second_pass} ],
        [qw(P001 P002)],
        'an in-memory Dataset-JSON converter can be reused after releasing normalized data'
    );
}

{
    my $convert = Convert::Pheno->new(
        {
            method      => 'datasetjson2bff',
            data        => \@datasets,
            source_info => 0,
            test        => 1,
        }
    );
    my $individuals = $convert->datasetjson2bff;

    ok(
        !exists $individuals->[0]{info}{datasetJson},
        '--no-source-info semantics omit raw Dataset-JSON rows'
    );
    ok(
        exists $individuals->[0]{info}{phenopacket}{dateOfBirth},
        'semantic Phenopacket metadata remains available without raw source provenance'
    );
}

{
    my $convert = Convert::Pheno->new(
        {
            method   => 'datasetjson2bff',
            in_files => \@files,
            entities => [qw(datasets cohorts)],
            derived_entity_overrides => {
                datasets => { name => 'Configured study name' },
            },
            test => 1,
        }
    );
    my $bundle = $convert->_run_bundle_view;

    is(
        $bundle->entities('datasets')->[0]{id},
        'STUDY-JSON-01',
        'Dataset-JSON studyOID prepopulates the derived dataset id'
    );
    is(
        $bundle->entities('datasets')->[0]{name},
        'Configured study name',
        'explicit entity metadata overrides source-derived Dataset-JSON metadata'
    );
    is(
        $bundle->entities('cohorts')->[0]{cohortSize},
        2,
        'Dataset-JSON derived cohort contains every DM participant'
    );
}

{
    my $dm_with_death_date = dclone($dm);
    push @{ $dm_with_death_date->{columns} },
      {
        itemOID => 'IT.DM.DTHDTC',
        name     => 'DTHDTC',
        label    => 'Date/Time of Death',
        dataType => 'string',
      };
    push @{ $dm_with_death_date->{rows}[0] }, q{};
    push @{ $dm_with_death_date->{rows}[1] }, '2025-03-04';

    my $individuals = Convert::Pheno->new(
        {
            method => 'datasetjson2bff',
            data   => [$dm_with_death_date],
            test   => 1,
        }
    )->datasetjson2bff;

    is(
        $individuals->[1]{info}{phenopacket}{vitalStatus}{timeOfDeath}{timestamp},
        '2025-03-04T00:00:00Z',
        'Dataset-JSON maps DTHDTC to Phenopackets vitalStatus timeOfDeath provenance'
    );
}

{
    my $bad = dclone($dm);
    pop @{ $bad->{rows}[0] };
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new( { method => 'datasetjson2bff', data => [$bad] } ),
                'dataset-json'
            )->load;
        },
        qr/row 1 has .* values but .* columns are defined/,
        'Dataset-JSON rejects rows whose width differs from columns metadata'
    );
}

{
    my $bad = dclone($dm);
    $bad->{records}++;
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new( { method => 'datasetjson2bff', data => [$bad] } ),
                'dataset-json'
            )->load;
        },
        qr/declares .* records but contains .* rows/,
        'Dataset-JSON rejects incorrect record counts'
    );
}

{
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new( { method => 'datasetjson2bff', data => [ dclone($mh) ] } ),
                'dataset-json'
            )->load;
        },
        qr/requires exactly one <DM> dataset/,
        'Dataset-JSON SDTM input requires DM'
    );
}

{
    my $bad_mh = dclone($mh);
    $bad_mh->{rows}[0][0] = 'UNKNOWN';
    throws_ok(
        sub {
            source_adapter(
                Convert::Pheno->new(
                    {
                        method => 'datasetjson2bff',
                        data   => [ dclone($dm), $bad_mh ],
                    }
                ),
                'dataset-json'
            )->load;
        },
        qr/references unknown USUBJID <UNKNOWN>/,
        'Dataset-JSON rejects subject rows without a matching DM participant'
    );
}

{
    my ($lb) = grep { $_->{name} eq 'LB' } @datasets;
    $lb = dclone($lb);
    my %index = map { $lb->{columns}[$_]{name} => $_ } 0 .. $#{$lb->{columns}};
    $lb->{rows}[0][$index{LBSTNRLO}] = 0;
    $lb->{rows}[0][$index{LBSTNRHI}] = '';
    my $people = Convert::Pheno->new({
        method => 'datasetjson2bff', data => [$dm, $lb], test => 1,
    })->datasetjson2bff;
    my $quantity = $people->[0]{measurements}[0]{measurementValue};
    is_deeply( $quantity->{_referenceRange}, {low => 0, unit => $quantity->{unit}},
        'a zero lower limit survives without an upper limit' );
}

done_testing();
