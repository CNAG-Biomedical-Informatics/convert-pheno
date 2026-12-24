#!/usr/bin/env perl
use strict;
use warnings;
use utf8;

use lib qw(./lib ../lib t/lib);
use Test::More;
use Test::Exception;
use JSON::XS qw(decode_json encode_json);
use Test::ConvertPheno qw(build_convert load_json_file temp_output_file
  cli_script_path run_command_capture load_data_file);
use Convert::Pheno::HTTP::Preview qw(file_preview);

sub export_ld {
    my ( $method, $data ) = @_;
    my $convert = build_convert( in_textfile => 0, data => $data, method => $method );
    return $convert->$method();
}

my $vocab = 'https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld#';
my $obo = 'http://purl.obolibrary.org/obo/';
my $link = 'dcterms:references';

subtest 'a code identifies the concept, not the person or clinical observation' => sub {
    my $term = { id => 'HP:0001250', label => 'Crises épileptiques' };
    my $record = {
        id => 'HP:0001250',
        phenotypicFeatures => [ { featureType => $term, excluded => JSON::XS::true } ],
        sex => { id => 'NCIT:C16576', label => 'Female' },
        measurements => [ { measurementValue => { value => 0, unit => { id => 'LOCAL:mg' } } } ],
        info => { 'raw field' => '001', sex => $term, '@context' => 'https://example.org/ignore' },
        _visit => { id => 'HP:0001250' },
    };
    my $before = decode_json(encode_json($record));
    my $got = export_ld('bff2jsonld', $record);
    is_deeply( $record, $before, 'does not add a context or links to the input' );
    is( $got->{'@type'}, 'Individual', 'individual record' );
    my $ctx = $got->{'@context'};
    is( $ctx->{'@vocab'}, $vocab . 'bff-', 'Beacon fields use the project vocabulary' );
    is( $ctx->{id}, 'dcterms:identifier', 'source IDs are literals' );
    ok( !exists $got->{'@id'}, 'does not mint a public identifier for the person' );
    is_deeply( $got->{phenotypicFeatures}[0]{featureType}, {
        %$term, $link => { '@id' => $obo . 'HP_0001250' },
    }, 'the reference and supplied label stay together' );
    is_deeply( $got->{sex}{$link}, { '@id' => $obo . 'NCIT_C16576' }, 'NCIT uses its OBO identifier' );
    is( encode_json($got->{phenotypicFeatures}[0]{excluded}), 'true', 'negation stays boolean' );
    is( encode_json($got->{measurements}[0]{measurementValue}{value}), '0', 'a measured zero remains numeric' );
    is_deeply( $got->{info}, $before->{info}, 'source metadata is kept verbatim' );
    is( $ctx->{info}{'@type'}, '@json', 'metadata cannot set the active context' );
    is( $ctx->{_visit}{'@type'}, '@json', 'private provenance stays local to the observation' );
    $got->{info}{sex}{label} = 'Edited';
    is_deeply( $record, $before, 'nested metadata is independent of the source' );
};

subtest 'Phenopacket resource declarations apply only to their own packet' => sub {
    my @packets = map {
        +{ id => '001', subject => { id => 'HP:0001250' },
           phenotypicFeatures => [ { type => { id => 'HP:0001250' } } ],
           metaData => { resources => [map { +{ namespacePrefix => 'HP', iriPrefix => $_ } } @$_] } }
    } ( ['https://example.org/hp/'], [], ['https://a.example/', 'https://b.example/'],
        ['file:///private/'], ['http://www.fakeurl.com/HP_'] );
    my $got = export_ld('pxf2jsonld', \@packets);
    is( $got->[0]{'@type'}, 'Phenopacket', 'Phenopacket record' );
    is( $got->[0]{'@context'}{'@vocab'}, $vocab . 'pxf-', 'separate Phenopackets vocabulary' );
    is_deeply( $got->[0]{subject}, {id => 'HP:0001250'}, 'local subject ID is not a class' );
    is_deeply( [map { $_->{phenotypicFeatures}[0]{type}{$link} } @$got], [
        { '@id' => 'https://example.org/hp/0001250' },
        { '@id' => $obo . 'HP_0001250' }, undef, undef, undef,
    ], 'per-record resolution, no fallback on ambiguous or unusable declarations' );
    my $declared = export_ld('pxf2jsonld', {
        metaData => {resources => [{namespacePrefix => 'LAB', iriPrefix => 'https://example.org/assay/'}]},
        measurements => [{assay => {id => 'LAB:ABC-01'}}],
    });
    is( $declared->{measurements}[0]{assay}{$link}{'@id'}, 'https://example.org/assay/ABC-01',
        'a custom resource can resolve an assay without any network request' );
};

subtest 'unknown codes and placeholders remain source values' => sub {
    my @terms = map { +{id => $_} } qw(LOCAL:X HP:NA0000 OHDSI:0 OHDSI:NA0000 NCIT:invalid OMIM:123);
    my $got = export_ld('pxf2jsonld', {phenotypicFeatures => [{ modifiers => \@terms }]});
    is_deeply( $got->{phenotypicFeatures}[0]{modifiers}, \@terms, 'no invented links' );
    throws_ok { export_ld('bff2jsonld', { '@context' => 'https://example.org/context' }) }
      qr/Unsupported JSON-LD source field/, 'does not process a supplied context';
    throws_ok { export_ld('pxf2jsonld', { subject => { 'skos:exactMatch' => 'value' } }) }
      qr/Unsupported JSON-LD source field/, 'does not accept arbitrary predicates';
};

subtest 'links are scoped to model fields' => sub {
    my $answer = { id => 'LOINC:LA24739-7', label => 'Group E' };
    for my $format (qw(bff pxf)) {
        my $got = export_ld($format . '2jsonld', {
            diseases => [{diseaseStage => [$answer]}],
            extra => { type => $answer, diseaseStage => [$answer] },
        });
        is( $got->{diseases}[0]{diseaseStage}[0]{$link}{'@id'}, 'https://loinc.org/LA24739-7',
            "$format recognizes LOINC answers as well as tests" );
        is_deeply( $got->{extra}, {type => $answer, diseaseStage => [$answer]},
            "$format does not guess the meaning of arbitrary fields" );
    }
    my $packet = export_ld('pxf2jsonld', {
        meta_data => {resources => [{namespace_prefix => 'LAB', iri_prefix => 'https://example.org/items/'}]},
        biosamples => [{id => 'LAB:17', phenotypic_features => [{type => {id => 'LAB:17'}}]}],
    });
    is( $packet->{biosamples}[0]{phenotypic_features}[0]{type}{$link}{'@id'},
        'https://example.org/items/17', 'recognizes protobuf field names without renaming them' );
    ok( !exists $packet->{biosamples}[0]{$link}, 'sample ID remains local' );
};

subtest 'generated Phenopacket metadata outside fixture mode' => sub {
    my $record = load_json_file('t/fixtures/bff/2.3.0/in/individuals.json')->[0];
    my $packet = build_convert( method => 'bff2pxf', data => $record, in_textfile => 0, test => 0 )->bff2pxf;
    my %iri = map { $_->{namespacePrefix} => $_->{iriPrefix} } @{ $packet->{metaData}{resources} };
    is( $iri{OHDSI}, 'https://athena.ohdsi.org/search-terms/terms/', 'no placeholder for Athena' );
    ok( !exists $iri{CDISC}, 'source CDISC codes have no universal concept namespace' );
    my $got = export_ld('pxf2jsonld', $packet);
    is( $got->{measurements}[0]{assay}{$link}{'@id'}, 'https://loinc.org/39156-5',
        'BFF through generated PXF resolves a LOINC assay' );
};

for my $case (
    ['bff', 'bff/2.0.0/in/individuals', 'measures'],
    ['bff', 'bff/2.3.0/in/individuals', 'measurements'],
    ['pxf', 'pxf/2.0.0/in/pxf', 'phenotypicFeatures'],
) {
    my ( $format, $name, $collection ) = @$case;
    subtest "CLI and module: $name" => sub {
        my $file = "t/fixtures/$name.json";
        my $input = load_json_file($file);
        my $records = export_ld($format . '2jsonld', $input);
        is( scalar @$records, scalar @$input, 'one output per record' );
        is( scalar @{ $records->[0]{$collection} }, scalar @{ $input->[0]{$collection} },
            'source spelling and collection size preserved' );
        for my $suffix ('.jsonld', '.yamlld.gz') {
            my $out = temp_output_file(suffix => $suffix);
            my ( $exit, undef, $error ) = run_command_capture(
                command => [$^X, '-Ilib', cli_script_path(), "-i$format", $file, '-ojsonld', $out] );
            is( $exit, 0, "CLI writes $suffix" ) or diag $error;
            next if $exit;
            is_deeply( load_data_file($out), $records, "$suffix contains the same linked records" );
            next unless $suffix eq '.jsonld';
            my $preview = file_preview($out, 'jsonld');
            is_deeply( $preview->{data}[0], $records->[0], 'Desktop can inspect a complete linked record' );
        }
    };
}

done_testing();
