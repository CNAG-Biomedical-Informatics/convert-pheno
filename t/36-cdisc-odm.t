#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);

use File::Temp qw(tempfile);
use JSON::XS;
use Test::Exception;
use Test::More;
use Test::Warn;

use Convert::Pheno;
use Convert::Pheno::CDISC::ODM::Detector qw(attribute_by_namespace detect_odm_document);
use Convert::Pheno::CDISC::ODM::Metadata;
use Convert::Pheno::CDISC::ODM::Record;
use Convert::Pheno::CDISC::ODM::V2;
use Convert::Pheno::Context;
use Convert::Pheno::Operations qw(is_http_conversion);
use Convert::Pheno::Source qw(source_adapter);
use Convert::Pheno::Tabular::ToBFF qw(run_tabular_to_bundle);
use Test::ConvertPheno qw(cli_script_path load_json_file run_command_capture);

my $mapping_file = 't/fixtures/cdisc-odm/in/generic_mapping.yaml';
my %fixture = (
    v1 => 't/fixtures/cdisc-odm/1.3/in/generic_odm_v1.xml',
    v2 => 't/fixtures/cdisc-odm/2.0/in/generic_odm_v2.xml',
);

{
    package Local::ODMMetadataCatalog;

    sub provider_for {
        return $_[0]->{provider};
    }
}

sub load_odm_source {
    my ( $file, %extra ) = @_;
    my $convert = Convert::Pheno->new(
        {
            method       => 'cdiscodm2bff',
            in_file      => $file,
            mapping_file => $mapping_file,
            schema_file  => 'share/schema/mapping-v2.json',
            %extra,
        }
    );
    return source_adapter( $convert, 'cdisc-odm' )->load;
}

my %expected = (
    v1 => {
        adapter    => 'v1',
        groups     => 3,
        id         => 'OC-001',
        odmVersion => '1.3.2',
        vendor     => 'openclinica',
    },
    v2 => {
        adapter    => 'v2',
        groups     => 4,
        id         => 'ODM2-001',
        odmVersion => '2.0.0',
        vendor     => 'standard',
    },
);

for my $version (qw(v1 v2)) {
    my $source = load_odm_source( $fixture{$version} );
    my $descriptor = $source->artifact('odm_descriptor');
    is( $descriptor->{adapter}, $expected{$version}{adapter}, "$version selects its strict ODM adapter" );
    is( $descriptor->{odmVersion}, $expected{$version}{odmVersion}, "$version retains its declared ODM version" );
    is( $descriptor->{vendor}, $expected{$version}{vendor}, "$version detects source-system provenance" );
    is(
        $source->artifact('entity_mapping')->{_compiled}{recordProfile},
        'cdisc-odm',
        "$version compiles the embedded-metadata mapping profile",
    );

    my $record = $source->data->[0];
    isa_ok( $record, 'Convert::Pheno::CDISC::ODM::Record', "$version normalized record" );
    is( $record->value('SEX'), 'Female', "$version decodes CodeList values from embedded metadata" );
    is( $record->value('SITE'), 'Barcelona', "$version collapses repeated identical scalar values" );
    throws_ok { $record->value('DIAG') }
      qr/Ambiguous CDISC-ODM scalar field <DIAG>.*itemGroup/si,
      "$version rejects differing repeated values in scalar context";

    my $diagnosis_views = $record->views_for('DIAG');
    is_deeply(
        [ map { $_->value('DIAG') } @{$diagnosis_views} ],
        [ 'Headache', 'Nasal congestion' ],
        "$version exposes one collection view per repeated item group",
    );
    is_deeply(
        [ map { $_->value('AGE') } @{$diagnosis_views} ],
        [ 30, 31 ],
        "$version resolves companion fields in the same occurrence",
    );

    my $snapshot = $record->columns_snapshot;
    is( $snapshot->{SITE}, 'Barcelona', "$version retains collapsible fields in the flat snapshot" );
    ok( !exists $snapshot->{DIAG}, "$version does not flatten ambiguous occurrence values" );
    ok( !grep( { /DIAG.*(?:repeat|group)/i } @{ $record->headers } ), "$version does not expose synthetic composite field names" );

    my $converter = bless {
        data_mapping_file => $source->artifact('entity_mapping'),
        source_info       => 1,
        test              => 1,
    }, 'Local::ODMConverter';
    my $context = Convert::Pheno::Context->new(
        {
            source_format => 'cdisc-odm',
            target_format => 'beacon',
            entities      => ['individuals'],
        }
    );
    my $bundle = run_tabular_to_bundle( $converter, $record, $context );
    my $individual = $bundle->primary_entity('individuals');

    is( $individual->{id}, $expected{$version}{id}, "$version maps the subject identifier" );
    is_deeply(
        [ map { $_->{diseaseCode}{label} } @{ $individual->{diseases} } ],
        [ 'Headache', 'Nasal Congestion' ],
        "$version fans repeated source groups into Beacon diseases",
    );
    is_deeply(
        [
            map { $_->{ageOfOnset}{age}{iso8601duration} }
              @{ $individual->{diseases} }
        ],
        [ 'P30Y', 'P31Y' ],
        "$version keeps each disease age in its source occurrence",
    );
    is(
        scalar @{ $individual->{info}{CDISC_ODM}{itemGroups} },
        $expected{$version}{groups},
        "$version emits occurrence-aware ODM provenance",
    );
    ok( !exists $individual->{info}{CSV_columns}, "$version is not reported as CSV provenance" );
    ok( !exists $individual->{info}{REDCap_columns}, "$version is not reported as REDCap provenance" );
}

throws_ok {
    load_odm_source(
        $fixture{v1},
        redcap_dictionary => 't/fixtures/redcap/in/redcap_dictionary.csv',
    );
}
qr/--redcap-dictionary is only valid for REDCap-origin CDISC-ODM/,
  'generic ODM rejects the REDCap-only dictionary option';

{
    my $convert = Convert::Pheno->new(
        {
            method       => 'cdiscodm2bff',
            in_file      => 't/fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml',
            mapping_file => 't/fixtures/redcap/in/redcap_mapping.yaml',
            schema_file  => 'share/schema/mapping-v2.json',
        }
    );
    throws_ok { source_adapter( $convert, 'cdisc-odm' )->load }
      qr/REDCap-origin CDISC-ODM input requires --redcap-dictionary/,
      'REDCap-origin ODM still requires its external REDCap dictionary';
}

throws_ok {
    detect_odm_document(
        {
            ODM => {
                '-xmlns'      => 'http://www.cdisc.org/ns/odm/v1.3',
                '-ODMVersion' => '2.0.0',
                '-FileType'   => 'Snapshot',
            }
        }
    );
}
qr/namespace\/version mismatch/,
  'namespace and ODM version mismatches fail before parsing records';

throws_ok {
    detect_odm_document(
        {
            ODM => {
                '-xmlns'      => 'http://www.cdisc.org/ns/odm/v1.3',
                '-ODMVersion' => '1.3.2',
                '-FileType'   => 'Transactional',
            }
        }
    );
}
qr/only Snapshot input is supported/,
  'transactional ODM input is rejected explicitly';

throws_ok {
    Convert::Pheno::CDISC::ODM::Record->new(
        {
            context => { subjectId => 'P1' },
            groups  => [
                {
                    context   => { itemGroupOID => 'IG.ONE' },
                    scopePath => ['IG.ONE'],
                    items     => [
                        { itemOID => 'DUPLICATE', value => 'a' },
                        { itemOID => 'DUPLICATE', value => 'b' },
                    ],
                },
            ],
        }
    );
}
qr/Duplicate CDISC-ODM ItemOID <DUPLICATE>/,
  'duplicate ItemOID values in one full occurrence identity are rejected';

{
    my $metadata = bless { rows => {} },
      'Convert::Pheno::CDISC::ODM::Metadata::Provider';
    throws_ok {
        Convert::Pheno::CDISC::ODM::Record->new(
            {
                context => { subjectId => 'P1' },
                groups  => [
                    {
                        context   => { itemGroupOID => 'IG.ONE' },
                        scopePath => ['IG.ONE'],
                        items     => [ { itemOID => 'UNKNOWN', value => 'a' } ],
                    },
                ],
                metadata       => $metadata,
                record_profile => 'cdisc-odm',
            }
        );
    }
    qr/references no ItemDef in the active MetaDataVersion/,
      'generic ODM rejects clinical items missing from embedded metadata';
}

{
    my $metadata = bless {
        rows => {
            ITEM => {
                'Field Label' => 'Item',
                'Field Note'  => q{},
                'Field Type'  => 'text',
            },
        },
      }, 'Convert::Pheno::CDISC::ODM::Metadata::Provider';
    my $catalog = bless { provider => $metadata }, 'Local::ODMMetadataCatalog';
    my $descriptor = {
        adapter       => 'v2',
        namespaces    => {},
        odmVersion    => '2.0.0',
        recordProfile => 'cdisc-odm',
        root          => {
            ClinicalData => {
                '-StudyOID'          => 'S',
                '-MetaDataVersionOID' => 'M',
                SubjectData          => {
                    '-SubjectKey' => 'P1',
                    StudyEventData => {
                        '-StudyEventOID' => 'E1',
                        ItemGroupData    => {
                            '-ItemGroupOID' => 'G1',
                            ItemData       => {
                                '-ItemOID' => 'ITEM',
                                Value      => [ { '~' => 'a' }, { '~' => 'b' } ],
                            },
                        },
                    },
                },
            },
        },
    };
    throws_ok {
        Convert::Pheno::CDISC::ODM::V2->parse_records(
            $descriptor,
            metadata_catalog => $catalog,
        );
    }
    qr/contains multiple Value elements/,
      'ODM 2.0 rejects multi-valued item occurrences instead of losing data';
}

ok( is_http_conversion('cdiscodm2bff'), 'CDISC-ODM is available through multipart HTTP' );

{
    my ( $fh, $outfile ) = tempfile( SUFFIX => '.json', UNLINK => 1 );
    close $fh;
    my ( $status, undef, $stderr ) = run_command_capture(
        command => [
            $^X,
            cli_script_path(),
            '-icdisc-odm', $fixture{v2},
            '--mapping-file', $mapping_file,
            '-obff', $outfile,
            '-O',
            '--test',
        ],
    );
    is( $status, 0, 'CLI accepts generic ODM without a REDCap dictionary' )
      or diag $stderr;
    is( load_json_file($outfile)->[0]{id}, 'ODM2-001', 'CLI writes the generic ODM conversion result' );
}

subtest 'the root element selects the ODM namespace' => sub {
    my $uri = 'http://www.cdisc.org/ns/odm/v1.3';
    my %root = ('-xmlns' => $uri, '-ODMVersion' => '1.3.2', '-FileType' => 'Snapshot');
    for my $bad ([], {}, {ODM => []}, {ODM => \%root, 'study:ODM' => \%root}) {
        throws_ok { detect_odm_document($bad) } qr/one ODM root/;
    }
    for my $missing (undef, '') {
        throws_ok { detect_odm_document({ODM => {%root, '-xmlns' => $missing}}) } qr/missing its ODM namespace/;
        throws_ok { detect_odm_document({ODM => {%root, '-ODMVersion' => $missing}}) } qr/missing <ODMVersion>/;
    }
    throws_ok { detect_odm_document({ODM => {%root, '-xmlns' => 'urn:other'}}) } qr/Unsupported CDISC-ODM namespace/;
    throws_ok { detect_odm_document({ODM => {'-xmlns' => $uri, '-ODMVersion' => '1.3.2'}}) } qr/only Snapshot/;
    my %prefixed = (%root, '-xmlns' => 'urn:other', '-xmlns:study' => $uri);
    for my $case (['https://projectredcap.org/' => 'redcap'], ['https://openclinica.org/' => 'openclinica']) {
        my $doc = detect_odm_document({'study:ODM' => {%prefixed, '-xmlns:vendor' => $case->[0]}});
        is($doc->{namespace}, $uri, 'the unrelated default namespace does not mask the ODM prefix');
        is($doc->{vendor}, $case->[1], 'vendor inferred from namespace when SourceSystem is absent');
    }
    throws_ok { detect_odm_document({'unknown:ODM' => \%root}) } qr/missing its ODM namespace/;
    for my $node (undef, {'-unknown:ID' => '1'}, {'-study:ID' => '1'}) {
        ok(!defined attribute_by_namespace($node, {study => $uri}, qr/openclinica/, 'ID'),
            'no extension value from an empty or unrelated namespace');
    }
};

subtest 'embedded metadata distinguishes codes, text and numeric fields' => sub {
    my $catalog = sub {
        return Convert::Pheno::CDISC::ODM::Metadata->from_document({
            root => { Study => [{}, {'-OID' => 'S', MetaDataVersion => [{}, @_] }] },
        });
    };
    my $version = {
        '-OID' => 'M',
        CodeList => [{}, {
            '-OID' => 'YN',
            EnumeratedItem => [{}, {'-CodedValue' => '0', '-Name' => 'No'}, {'-CodedValue' => '1'}],
        }],
        ItemDef => [
            {}, {'-OID' => 'YN', '-Name' => 'Reviewed', CodeListRef => {'-CodeListOID' => 'YN'}},
            {'-OID' => 'DOSE', '-DataType' => 'decimal', Description => {'~' => 'Daily dose'}},
            {'-OID' => 'SITE', CodeListRef => {'-CodeListOID' => 'MISSING'}},
        ],
    };
    my $set = $catalog->($version);
    my $meta = $set->provider_for('S', 'M');
    is($meta->field_label('YN'), 'Reviewed', 'uses the item name when no question is supplied');
    is($meta->field_label('DOSE'), 'Daily dose', 'uses description before falling back to name');
    is($meta->field_note('DOSE'), 'Daily dose', 'plain description becomes the field note');
    is($meta->field_label('SITE'), 'SITE', 'OID is the final fallback');
    is($meta->choice_label('YN', '0'), 'No', 'code zero is not missing');
    my $record = Convert::Pheno::CDISC::ODM::Record->new({
        metadata => $meta,
        groups   => [{items => [{itemOID => 'YN', value => '0'}, {itemOID => 'DOSE', value => '0.5'}]}],
    });
    my ($view) = @{$record->views_for('YN')};
    ok($view->has_choice_labels('YN'), 'a group view uses the active code list');
    is($view->value('YN'), 'No', 'a coded zero is decoded when read through the record');
    is($view->raw_value('YN'), '0', 'the original code remains available');
    is($view->field_note('DOSE'), 'Daily dose', 'the group retains the item description');
    is_deeply($view->field_meta('DOSE'), $meta->field_meta('DOSE'), 'the dose definition is available to mappings');
    ok(!$meta->has_choice_labels('SITE'), 'a missing list cannot supply labels');
    ok(!defined $meta->choice_label('DOSE', '1'), 'free text has no coded value');
    ok(!defined $meta->field_note('UNKNOWN') && !defined $meta->field_label('UNKNOWN'), 'absent field has no metadata');
    is_deeply([map { scalar $meta->coerce_value('DOSE', $_) } ('', undef, '0', '2.5', 'not recorded')],
        [undef, undef, 0, 2.5, 'not recorded'], 'decimal coercion preserves zero and nonnumeric codes');
    throws_ok { $set->provider_for('S', 'other') } qr/missing metadata/, 'never borrow definitions from another version';
    throws_ok { $catalog->($version, $version) } qr/Duplicate .*MetaDataVersion/, 'duplicate version rejected';
    for my $kind (qw(CodeList ItemDef)) {
        my $item = {'-OID' => 'one'};
        throws_ok { $catalog->({'-OID' => 'M', $kind => [$item, $item]}) }
            qr/Duplicate .*$kind/, "duplicate $kind rejected";
    }
    throws_ok { $catalog->({'-OID' => 'M', ItemDef => {
        '-OID' => 'A', CodeListRef => [{'-CodeListOID' => 'X'}, {'-CodeListOID' => 'Y'}],
    }}) } qr/multiple CodeListRef/, 'does not guess between conditional lists';
};

subtest 'a nested result uses the closest unit in its own branch' => sub {
    my @groups = (
        {context => {itemGroupOID => 'VISIT'}, scopePath => ['visit'],
         items => [{itemOID => 'UNIT', value => 'mg'}]},
        {context => {itemGroupOID => 'FORM'}, scopePath => [qw(visit form)],
         items => [{itemOID => 'UNIT', value => 'g'}]},
        {context => {itemGroupOID => 'RESULT'}, scopePath => [qw(visit form result)],
         items => [{itemOID => 'DOSE', value => '001'}, {itemOID => 'COMMENT', value => ''}]},
    );
    for my $groups (\@groups, [reverse @groups]) {
        my $record = Convert::Pheno::CDISC::ODM::Record->new({record_profile => 'redcap', groups => $groups});
        my ($dose) = @{$record->views_for('DOSE')};
        is($dose->value('UNIT'), 'g', 'form overrides visit regardless of item-group order');
        is($dose->value('DOSE'), '001', 'REDCap values are not coerced before mapping');
        ok(!defined $dose->value('COMMENT'), 'an empty REDCap field remains missing');
    }
};

subtest 'nested item groups stay within their visit' => sub {
    my @groups;
    for my $visit (qw(A B)) {
        push @groups, {
            context => {itemGroupOID => $visit}, scopePath => [$visit],
            items => [{itemOID => 'VISIT', value => $visit}, {itemOID => 'SITE', value => '001'}],
        }, {
            context => {itemGroupOID => "$visit.LAB"}, scopePath => [$visit, 'LAB'],
            items => [{itemOID => 'VALUE', value => $visit eq 'A' ? 0 : undef}],
        };
    }
    my $record = Convert::Pheno::CDISC::ODM::Record->new({context => {subjectId => 'ID'}, groups => \@groups});
    my ($a, $b) = @{$record->views_for('VISIT')};
    my ($lab_a) = @{$a->views_for('VALUE')};
    is(scalar @{$a->views_for('VALUE')}, 1, 'only the matching child group is returned');
    is($lab_a->views_for('VISIT')->[0]->value('VISIT'), 'A', 'child can read parent fields');
    is($lab_a->views_for('VALUE')->[0]->info_value('VALUE'), 0, 'exact group preserves zero');
    is($record->views_for('subjectId')->[0]->value('subjectId'), 'ID', 'subject context remains accessible');
    is_deeply($a->views_for('absent'), [], 'no matching descendant');
    is_deeply($record->views_for('absent'), [], 'no matching root value');
    is($record->info_value('SITE'), '001', 'identical codes collapse without numeric coercion');
    my $values;
    warnings_are { $values = $record->info_value('VALUE') } [], 'a missing measurement is explicit in contextual values';
    is_deeply([map { $_->{value} } @$values], [0, undef], 'a missing result is not a measured zero');
    throws_ok { $record->value('VALUE') } qr/Ambiguous.*null/, 'different visits cannot be collapsed to one scalar';
    $a->set_value('VISIT', 'baseline');
    is($a->info_value('VISIT'), 'baseline', 'the edited bound view reflects its working value');
    is($a->raw_value('VISIT'), 'A', 'original value is preserved');
    is($b->value('VISIT'), 'B', 'another visit is unchanged');
    $lab_a->set_value('derived', 'shared');
    is($record->views_for('derived')->[0]->value('derived'), 'shared', 'a new field is available on the subject');
    ok(!$a->has_choice_labels('VISIT') && !defined $a->field_meta('VISIT') && !defined $a->field_note('VISIT'),
        'no dictionary does not imply a coded field');
    throws_ok { Convert::Pheno::CDISC::ODM::Record->new({groups => [$groups[0], $groups[0]]}) }
        qr/Duplicate .*item-group occurrence/, 'duplicate occurrence rejected';
    for my $bad (undef, '') {
        throws_ok { Convert::Pheno::CDISC::ODM::Record->new({groups => [{items => [{itemOID => $bad}]}]}) }
            qr/missing ItemOID/, 'a missing item ID fails before grouping';
    }
};

done_testing();
