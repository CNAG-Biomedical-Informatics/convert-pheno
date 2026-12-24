use strict;
use warnings;
use Test::Exception;
use Test::More;
use JSON::PP ();
use Convert::Pheno;
use Convert::Pheno::CDISC::SDTM::Normalizer qw(
    normalize_sdtm_datasets derive_sdtm_entity_overrides sdtm_source_fields collect_sdtm_source_terms
);
use Convert::Pheno::CDISC::SDTM::ToBFF qw(run_sdtm_to_bundle);

sub domain {
    my ($name, $fields, @rows) = @_;
    return {
        datasetJSONVersion => '1.1.0', datasetJSONCreationDateTime => '2025-01-01T00:00:00Z',
        itemGroupOID => "IG.$name", name => $name, label => $name,
        columns => [map { +{name => $_, label => $_, itemOID => "IT.$name.$_", dataType => 'string'} } @$fields],
        records => scalar @rows, rows => \@rows,
    };
}

sub normalize {
    return normalize_sdtm_datasets([@_], [map { 'in-memory domain' } @_]);
}

subtest 'shared Dataset-JSON and Dataset-XML identity checks' => sub {
    my $dm = domain('DM', ['USUBJID'], ['001']);
    for my $bad (
        [[], qr/does not contain any datasets/],
        [[[]], qr/must contain an object/],
        [[{%$dm, name => 'invalid name'}], qr/invalid SDTM domain/],
        [[{%$dm, name => undef}], qr/invalid SDTM domain/],
        [[$dm, $dm], qr/supplied more than once/],
        [[{%$dm, studyOID => 'A'}, {%$dm, name => 'LB', studyOID => 'B'}], qr/inconsistent studyOID/],
        [[{%$dm, columns => []}], qr/does not define any columns/],
        [[{%$dm, columns => undef}], qr/does not define any columns/],
        [[{%$dm, columns => [{}]}], qr/empty column name/],
        [[{%$dm, rows => undef}], qr/declares 1 records but contains 0 rows/],
        [[domain('DM', [''])], qr/empty column name/],
        [[domain('DM', ['SEX','sex'])], qr/duplicate column/],
        [[{%$dm, rows => [{}]}], qr/row 1 must contain an array/],
        [[domain('DM', [qw(USUBJID DOMAIN)], ['001','AE'])], qr/contains DOMAIN <AE>/],
        [[domain('DM', ['USUBJID'])], qr/does not contain any participant/],
        [[domain('DM', ['USUBJID'], [undef])], qr/without USUBJID/],
        [[domain('DM', ['USUBJID'], [' '])], qr/without USUBJID/],
        [[domain('DM', ['USUBJID'], ['001'], ['001'])], qr/duplicate USUBJID/],
    ) {
        throws_ok { normalize(@{$bad->[0]}) } $bad->[1];
    }
    is_deeply(derive_sdtm_entity_overrides({}, {}, {}), {}, 'no study identifier inferred');
    is_deeply(derive_sdtm_entity_overrides({}, {studyOID => ''}, {}), {}, 'empty study ID ignored');
    my $meta = derive_sdtm_entity_overrides({}, {studyOID => 'S'},
        {TS => [{}, {TSPARMCD => 'OTHER'}, {TSPARMCD => 'TITLE'}]});
    is($meta->{datasets}{name}, 'S', 'empty trial title falls back to study ID');
};

subtest 'metadata is copied per subject and only named columns can supply terms' => sub {
    my $dm = domain('DM', [qw(USUBJID SEX)], ['01','F'], ['02','F']);
    $dm->{sourceSystem} = {name => 'Study'};
    $dm->{studyOID} = ' ';
    my $res = normalize_sdtm_datasets([$dm], ['dm.json'],
        validate => sub { is($_[1], 'dm.json', 'validation gets the original file label') },
        subject_metadata_fields => ['sourceSystem']);
    $res->{subjects}[0]{metadata}{sourceSystem}{name} = 'Different';
    for ($dm, $res->{metadata}, $res->{subjects}[1]{metadata}) {
        is($_->{sourceSystem}{name}, 'Study', 'editing one subject leaves other sources intact');
    }
    ok(!exists $res->{metadata}{studyOID}, 'blank study identifier is not propagated');

    my $terms = { F => { label => 'Female' } };
    my $metadata = { domains => [
        {}, { name => 'LB' }, { name => ' dm ', columns => [
            {controlledTerms => $terms}, {name => ' sex ', controlledTerms => $terms}, {name => 'ARM'}
        ] },
    ] };
    is_deeply(sdtm_source_fields($metadata), [qw(DM.SEX DM.ARM)]);
    is_deeply(collect_sdtm_source_terms($metadata), {'DM.SEX' => $terms});
    is_deeply(sdtm_source_fields({}), []);
    is_deeply(collect_sdtm_source_terms({}), {});
};

subtest 'column types are checked before grouping rows' => sub {
    for my $case (
        [integer => 0, '1.5', qr/an integer/],
        [integer => 1, 'NA', qr/an integer/],
        [integer => -1, {}, qr/an integer/],
        [float => 1.5, 'pending', qr/a number/],
        [double => -2, [], qr/a number/],
        [boolean => JSON::PP::false, 0, qr/a JSON boolean/],
        [boolean => JSON::PP::true, 'true', qr/a JSON boolean/],
        [string => '007', {}, qr/a string/],
    ) {
        my ($type, $good, $bad, $error) = @$case;
        my $doc = domain('DM', [qw(USUBJID VALUE)], ['001', $good]);
        $doc->{columns}[1]{dataType} = $type;
        my $out = normalize($doc)->{subjects}[0]{domains}{DM}[0];
        is_deeply($out->{VALUE}, $good, "retains $type");
        $doc->{rows}[0][1] = $bad;
        throws_ok { normalize($doc) } qr/DM row 1 column VALUE must contain $error/;
    }
    for my $type (qw(integer decimal double)) {
        my $doc = domain('DM', [qw(USUBJID VALUE)], ['001', $type eq 'integer' ? 'Inf' : 'NaN']);
        $doc->{columns}[1]{dataType} = $type;
        throws_ok { normalize($doc) } qr/finite number.*DM row 1 column VALUE/, "no non-finite $type in JSON output";
    }
};

subtest 'incomplete domain rows do not become empty clinical events' => sub {
    my @data = (
        domain('DM', [qw(USUBJID SEX COUNTRY BRTHDTC DTHDTC)],
            ['001', 'UNDIFFERENTIATED', 'Spain', '1980-05', '2020-03-05T01:02:03+01:00'],
            map { [@$_, '', '', ''] } (['002', 'OTHER'], ['003', 'FEMALE'], ['004', 'MALE'], ['005', ''])),
        domain('MH', [qw(USUBJID MHTERM)], ['001', '']),
        domain('AE', [qw(USUBJID AETERM AESTDTC)], ['001', 'Cough', '2020-01-02T03:04:05'], ['001', '', '']),
        domain('PR', [qw(USUBJID PRTRT)], ['001', 'Biopsy'], ['001', '']),
        domain('CM', [qw(USUBJID DOMAIN CMTRT)], ['001', 'CM', 'Drug'], ['001', 'CM', '']),
        domain('EX', [qw(USUBJID EXTRT)], ['001', '']),
        domain('LB', [qw(USUBJID DOMAIN LBTEST LBSTRESN LBSTRESC LBSTNRLO LBSTNRHI)],
            ['001', 'LB', 'Count', '0', '', 'unknown', 'unknown'],
            ['001', 'LB', 'Screen', 'n/a', 'Negative', '', ''],
            ['001', 'LB', '', '', '', '', '']),
        domain('VS', [qw(USUBJID VSTEST)], ['001', 'Height']),
        domain('ZZ', [qw(USUBJID VALUE)], ['001', 'extra']),
    );
    my $engine = Convert::Pheno->new({method => 'datasetjson2bff', data => \@data,
        source_info => 0, collect_report => 1});
    my $people = $engine->datasetjson2bff;
    is_deeply([map { $_->{sex}{label} } @$people], [qw(Other Other Female Male Unknown)], 'sex by subject');
    my $p = $people->[0];
    is($p->{geographicOrigin}{label}, 'Spain', 'country name kept as text');
    ok(!exists $p->{info}{phenopacket}{dateOfBirth}, 'partial date not promoted to full timestamp');
    is($p->{info}{phenopacket}{vitalStatus}{timeOfDeath}{timestamp}, '2020-03-05T01:02:03+01:00',
        'death date without flag retains its original offset');
    ok(!exists $p->{diseases}, 'no medical history term');
    is($p->{phenotypicFeatures}[0]{onset}, '2020-01-02T03:04:05Z', 'adverse event onset');
    is(scalar @{$p->{interventionsOrProcedures}}, 1, 'procedure without name skipped');
    is(scalar @{$p->{treatments}}, 1, 'no invented treatment or route');
    is_deeply([map { $_->{measurementValue}{value} // $_->{measurementValue}{label} }
        @{$p->{measurements}}], [0, 'Negative'], 'zero is numeric, nonnumeric STRESN falls back to STRESC');
    my %skipped;
    for my $r (@{$engine->conversion_report->{stages}[0]{records}}) {
        $skipped{$r->{source}} += $r->{skipped} if $r->{skipped};
    }
    is_deeply(\%skipped, {map { $_ => 1 } qw(MH AE PR CM EX LB VS)}, 'skips counted per domain');
};

subtest 'the dataset identifies the domain even without a repeated DOMAIN column' => sub {
    my @data = (
        domain('DM', ['USUBJID'], ['010']),
        domain('AE', [qw(USUBJID AETERM)], ['010', 'Headache']),
        domain('EX', [qw(USUBJID EXTRT)], ['010', 'Study drug']),
        domain('LB', [qw(USUBJID DOMAIN LBTEST LBSTRESN)], ['010', '', 'Count', '0']),
        domain('VS', [qw(USUBJID VSTEST VSSTRESN)], ['010', 'Height', '170']),
    );
    my $engine = Convert::Pheno->new({method => 'datasetjson2bff', data => \@data, collect_report => 1});
    my $p = $engine->datasetjson2bff->[0];
    is($p->{sex}{label}, 'Unknown');
    ok(!exists $p->{phenotypicFeatures}[0]{onset}, 'no invented adverse event onset');
    is($p->{treatments}[0]{treatmentCode}{label}, 'Study drug', 'exposure mapped by dataset');
    is_deeply([map { $_->{measurementValue}{value} } @{$p->{measurements}}], [0, 170],
        'both lab results and vital signs mapped by dataset');
    ok(!exists $p->{info}{datasetJson}{domains}{EX}[0]{DOMAIN}, 'no invented source column');
    is_deeply([grep { $_->{skipped} } @{$engine->conversion_report->{stages}[0]{records}}], [],
        'complete clinical rows were not skipped');
};

subtest 'only one demographic row is allowed per normalized subject' => sub {
    for my $bad (
        [[], qr/must contain an object/], [{}, qr/missing its id/], [{id => ''}, qr/missing its id/],
        [{id => 'x'}, qr/missing DM/], [{id => 'x', domains => {DM => [{},{}]}}, qr/missing DM/],
    ) {
        throws_ok { run_sdtm_to_bundle({}, $bad->[0]) } $bad->[1];
    }
};

done_testing;
