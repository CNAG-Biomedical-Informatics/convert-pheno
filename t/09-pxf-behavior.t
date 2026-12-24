#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use JSON::PP ();
use Storable qw(dclone);
use Test::More;
use Test::ConvertPheno qw(build_convert);
use Convert::Pheno::PXF::ToBFF::Biosamples qw(extract_pxf_biosamples);

my $wrapped_pxf = {
    phenopacket => {
        subject => {
            id            => 'subject-1',
            sex           => '',
            karyotypicSex => 'UNKNOWN_KARYOTYPE',
            dateOfBirth   => '1980-01-02',
            vitalStatus   => {
                status       => 'DECEASED',
                causeOfDeath => { id => 'MONDO:0100096', label => 'COVID-19' },
            },
        },
        meta_data => {
            created => '2022-01-01T00:00:00Z',
        },
        medical_actions => [
            {
                procedure => {
                    bodySite  => { id => 'UBERON:0002107', label => 'liver' },
                    performed => { age => { iso8601duration => 'P20Y' } },
                },
            },
            {
                procedure => {
                    code      => { id => 'NCIT:C28743', label => 'Biopsy' },
                    performed => { timestamp => '2021-01-02T03:04:05Z' },
                },
            },
            {
                treatment => {
                    routeOfAdministration => {
                        id    => 'NCIT:C38288',
                        label => 'Oral Route of Administration',
                    },
                    doseIntervals => [
                        {},
                        {
                            quantity => {
                                unit  => { id => 'NCIT:C28253', label => 'Milligram' },
                                value => 5,
                            },
                        },
                    ],
                },
            },
        ],
        exposures => [
            {
                type       => { id => 'NCIT:C20197', label => 'male' },
                occurrence => { timestamp => '2020-03-04T10:11:12Z' },
            },
            {
                type       => { id => 'NCIT:C68767', label => 'Tobacco Use Exposure' },
                occurrence => { age => { iso8601duration => 'P42Y' } },
            },
        ],
        measurements => [
            {
                assay        => { id => 'LOINC:1234-5', label => 'Example assay' },
                complexValue => {
                    typedQuantities => [
                        {
                            type     => { id => 'NCIT:C25208', label => 'Quantity' },
                            quantity => {
                                unit  => { id => 'NCIT:C28253', label => 'Milligram' },
                                value => 10,
                            },
                        },
                    ],
                },
                timeObserved => { age => { iso8601duration => 'P10Y' } },
            },
        ],
        phenotypicFeatures => [
            {
                type     => { id => 'HP:0000118', label => 'Phenotypic abnormality' },
                negated  => JSON::PP::true,
                onset    => { age => { iso8601duration => 'P6M' } },
                evidence => [
                    {
                        evidenceCode => { id => 'ECO:0000033', label => 'author statement supported by traceable reference' },
                        reference    => { id => 'PMID:123', description => 'paper title' },
                    }
                ],
            },
        ],
        diseases => [
            {
                term     => { id => 'MONDO:0000001', label => 'disease 1' },
                onset    => { age => { iso8601duration => 'P3Y' } },
                excluded => JSON::PP::false,
            },
        ],
        biosamples      => [ { id => 'biosample-1' } ],
        files           => [ { uri => 'file://example' } ],
        interpretations => [ { id => 'interp-1' } ],
        pedigree        => { id => 'ped-1' },
    },
    cohort => { id => 'cohort-1' },
    family => { id => 'family-1' },
};

my $convert = build_convert(
    in_textfile => 0,
    data        => $wrapped_pxf,
    method      => 'pxf2bff',
);

my $got = $convert->pxf2bff;

is( $got->{id}, 'subject-1', 'maps subject id' );
is( $got->{karyotypicSex}, 'UNKNOWN_KARYOTYPE', 'maps karyotypic sex' );
ok( !exists $got->{sex}, 'empty sex is not mapped' );

is( $got->{info}{cohort}{id}, 'cohort-1', 'retains top-level cohort info' );
is( $got->{info}{family}{id}, 'family-1', 'retains top-level family info' );
is( $got->{info}{phenopacket}{dateOfBirth}, '1980-01-02', 'retains subject dateOfBirth in info' );
is( $got->{info}{phenopacket}{vitalStatus}{status}, 'DECEASED', 'retains subject vitalStatus in info' );
is( $got->{info}{phenopacket}{vitalStatus}{causeOfDeath}{id}, 'MONDO:0100096', 'retains subject vitalStatus details in info' );
is( $got->{info}{phenopacket}{metaData}{created}, '2022-01-01T00:00:00Z', 'normalizes meta_data to metaData' );
is( $got->{info}{phenopacket}{biosamples}[0]{id}, 'biosample-1', 'retains biosamples in info' );
is( $got->{info}{phenopacket}{files}[0]{uri}, 'file://example', 'retains files in info' );
is( $got->{info}{phenopacket}{interpretations}[0]{id}, 'interp-1', 'retains interpretations in info' );
is( $got->{info}{phenopacket}{pedigree}{id}, 'ped-1', 'retains pedigree in info' );

is( $got->{diseases}[0]{diseaseCode}{id}, 'MONDO:0000001', 'normalizes disease term to diseaseCode' );
ok( !exists $got->{diseases}[0]{term}, 'removes original disease term key' );
is( $got->{diseases}[0]{ageOfOnset}{iso8601duration}, 'P3Y', 'unwraps disease onset time element' );

is( $got->{exposures}[0]{date}, '2020-03-04', 'maps exposure timestamp to date' );
ok( !exists $got->{exposures}[0]{occurrence}, 'removes mapped exposure occurrence' );
ok( exists $got->{exposures}[0]{unit}, 'adds default unit to exposure' );
ok( exists $got->{exposures}[0]{duration}, 'adds default duration to exposure' );
ok( exists $got->{exposures}[0]{ageAtExposure}, 'adds default ageAtExposure to exposure' );
is( $got->{exposures}[1]{ageAtExposure}{iso8601duration}, 'P42Y', 'maps exposure age to ageAtExposure' );
ok( !exists $got->{exposures}[1]{occurrence}, 'removes age-based exposure occurrence after mapping' );

is( $got->{interventionsOrProcedures}[0]{procedureCode}{id}, 'NCIT:C126101', 'adds default procedure code when missing' );
is( $got->{interventionsOrProcedures}[0]{ageAtProcedure}{iso8601duration}, 'P20Y', 'maps procedure age to ageAtProcedure' );
ok( !exists $got->{interventionsOrProcedures}[0]{ageOfProcedure}, 'does not write legacy ageOfProcedure key' );
is( $got->{interventionsOrProcedures}[1]{procedureCode}{id}, 'NCIT:C28743', 'preserves provided procedure code' );
is( $got->{interventionsOrProcedures}[1]{dateOfProcedure}, '2021-01-02', 'maps procedure timestamp to dateOfProcedure' );

is( $got->{treatments}[0]{treatmentCode}{id}, 'NCIT:C126101', 'adds default treatment code when agent is missing' );
is( $got->{treatments}[0]{doseIntervals}[0]{scheduleFrequency}{id}, 'NCIT:C126101', 'adds default schedule frequency' );
is( $got->{treatments}[0]{doseIntervals}[0]{quantity}{unit}{id}, 'NCIT:C126101', 'adds default quantity' );
is( $got->{treatments}[0]{doseIntervals}[1]{quantity}{value}, 5, 'preserves provided dose quantity' );

is( $got->{measurements}[0]{assayCode}{id}, 'LOINC:1234-5', 'maps assay to assayCode' );
is( $got->{measurements}[0]{measurementValue}{typedQuantities}[0]{quantityType}{id}, 'NCIT:C25208', 'normalizes complexValue typed quantity type' );
ok( !exists $got->{measurements}[0]{complexValue}, 'removes original complexValue key' );
is( $got->{measurements}[0]{observationMoment}{iso8601duration}, 'P10Y', 'unwraps measurement timeObserved to observationMoment' );

is( $got->{phenotypicFeatures}[0]{featureType}{id}, 'HP:0000118', 'maps feature type' );
ok( $got->{phenotypicFeatures}[0]{excluded}, 'maps negated to excluded' );
ok( !exists $got->{phenotypicFeatures}[0]{type}, 'removes original feature type key' );
is( $got->{phenotypicFeatures}[0]{onset}{iso8601duration}, 'P6M', 'unwraps phenotypic feature onset time element' );
is( $got->{phenotypicFeatures}[0]{evidence}{reference}{notes}, 'paper title', 'maps evidence reference description to notes' );
is( $got->{phenotypicFeatures}[0]{evidence}{info}{phenopacket}{evidence}[0]{reference}{description}, 'paper title', 'preserves original evidence array under info' );

my $convert_with_tool_info = build_convert(
    in_textfile => 0,
    data        => $wrapped_pxf,
    method      => 'pxf2bff',
    test        => 0,
);

my $got_with_tool_info = $convert_with_tool_info->pxf2bff;
is(
    $got_with_tool_info->{info}{convertPheno}{beaconSchemaVersion},
    '2.3.0',
    'includes Beacon schema version in convertPheno info when not in test mode'
);

subtest 'collection time, procedure and evidence in a biosample' => sub {
    my $interval = { start => '2025-03-04T10:00:00Z', end => '2025-03-05T10:00:00Z' };
    my $procedure = { code => {id => 'LOCAL:draw'}, performed => {timestamp => $interval->{start}} };
    my $complex = { typedQuantities => [{ quantityType => {id => 'LOCAL:reading'}, quantity => {value => 0} }] };
    my $source = { biosamples => [
        { id => 's1', individual_id => 'donor', time_of_collection => {interval => $interval},
          sample_processing => {id => 'LOCAL:process'}, sample_storage => {id => 'LOCAL:storage'},
          phenotypic_features => [{type => {id => 'HP:0001250'}, evidence => [
              {reference => {description => 'source description'}}, {evidenceCode => {id => 'ECO:0000033'}},
          ]}],
          measurements => [{assay => {id => 'LOCAL:assay'}, complexValue => $complex, procedure => $procedure}] },
        { id => 's2', timeOfCollection => {age => {iso8601duration => 'P3Y'}}, time_of_collection => {} },
        { id => 's3', timeOfCollection => {interval => {end => $interval->{end}}} },
    ]};
    my $original = dclone($source);
    my ($first, $second, $last) = @{extract_pxf_biosamples({}, $source, 'subject')};
    is($first->{individualId}, 'donor', 'explicit donor takes precedence');
    is($second->{individualId}, 'subject', 'subject supplies missing donor ID');
    is($first->{collectionDate}, '2025-03-04', 'collection date comes from the interval start');
    is($second->{collectionMoment}, 'P3Y', 'canonical collection age takes precedence over an alias');
    ok(!exists $last->{collectionDate}, 'an end alone is not a collection date');
    is($first->{sampleProcessing}{id}, 'LOCAL:process', 'keeps processing details');
    is($first->{sampleStorage}{id}, 'LOCAL:storage', 'keeps storage details');
    is_deeply($first->{measurements}[0]{measurementValue}, $complex, 'complex quantities retain zero values');
    is($first->{measurements}[0]{procedure}{dateOfProcedure}, '2025-03-04', 'measurement procedure keeps its date');
    is($first->{phenotypicFeatures}[0]{evidence}[0]{reference}{notes}, 'source description',
        'Beacon evidence uses notes');
    is_deeply($first->{info}{phenopacket}{phenotypicFeatures}, $original->{biosamples}[0]{phenotypic_features},
        'source evidence in provenance retains its original field names');
    is_deeply($source, $original, 'biosample mapping does not mutate caller-owned evidence');
};

subtest 'Phenopackets times and evidence in both directions' => sub {
    my $interval = { start => '2022-01-01T00:00:00Z', end => '2022-01-03T00:00:00Z' };
    my $ages = { start => {iso8601duration => 'P1Y'}, end => {iso8601duration => 'P2Y'} };
    my $code = {id => 'HP:0001250', label => 'Seizure'};
    my $side = {id => 'LOCAL:left', label => 'Left'};
    my $bff = {id => 'p1', sex => {label => 'female'}, diseases => [{diseaseCode => {id => 'LOCAL:A'}, laterality => $side}],
        phenotypicFeatures => [
            {featureType => $code, onset => $interval, resolution => '2023-02-01',
             evidence => {reference => {notes => 'first note'}, info => {internal => 1}}},
            {featureType => $code, onset => $ages, resolution => {weeks => 36, days => 1},
             evidence => [{reference => {description => 'kept'}}, {evidenceCode => {id => 'ECO:0000033'}}]},
        ]};
    my $packet = build_convert(in_textfile => 0, data => $bff, method => 'bff2pxf')->bff2pxf;
    is($packet->{subject}{sex}, 'FEMALE', 'sex label is used when no identifier is supplied');
    is_deeply($packet->{diseases}[0]{laterality}, $side, 'disease laterality survives mapping');
    my ($first, $second) = @{$packet->{phenotypicFeatures}};
    is_deeply($first->{onset}, {interval => $interval}, 'two timestamps define an interval');
    is_deeply($second->{onset}, {ageRange => $ages}, 'two ages define an age range');
    is($first->{resolution}{timestamp}, '2023-02-01T00:00:00Z', 'resolution date becomes a timestamp');
    is($second->{resolution}{gestationalAge}{weeks}, 36, 'gestational age is not a calendar date');
    is_deeply($first->{evidence}, [{reference => {description => 'first note'}}],
        'single reference converted to an array without private info');
    is_deeply($second->{evidence}, $bff->{phenotypicFeatures}[1]{evidence}, 'multiple references are retained');

    $packet->{exposures} = [
        {type => $code, occurrence => {interval => $interval}},
        {type => $code, occurrence => $interval->{start}},
        {type => $code, duration => 'P2D', unit => {id => 'LOCAL:unit'}},
    ];
    $packet->{medicalActions} = [{procedure => {code => {id => 'LOCAL:P'}, performed => $interval->{end}}}];
    my $restored = build_convert(in_textfile => 0, data => $packet, method => 'pxf2bff')->pxf2bff;
    is_deeply($restored->{exposures}[0]{info}{phenopacket}{occurrence}, {interval => $interval},
        'an exposure interval is preserved, not mistaken for one date');
    is($restored->{exposures}[1]{date}, '2022-01-01', 'simple exposure timestamp maps to a date');
    is($restored->{exposures}[2]{duration}, 'P2D', 'provided duration is not replaced');
    is($restored->{interventionsOrProcedures}[0]{dateOfProcedure}, '2022-01-03', 'procedure timestamp maps to a date');
};

subtest 'negative findings, doses and evidence survive a round trip' => sub {
    my $code = {id => 'LOCAL:condition', label => 'Example'};
    my $features = [{type => $code, negated => JSON::PP::true, evidence => [
        {reference => {id => 'PMID:1', description => 'First'}},
        {reference => {id => 'PMID:2', description => 'Second'}},
    ]}];
    my $source = {
        subject => {id => '001', sex => 'MALE'},
        diseases => [{term => $code, negated => JSON::PP::true}],
        phenotypicFeatures => $features,
        medicalActions => [{treatment => {agent => $code, doseIntervals => [{interval => {start => '2023-02-01'}}]}}],
        metaData => {created => '2023-01-01T00:00:00Z', createdBy => 'source'},
    };
    my $original = dclone($source);
    my $person = build_convert(in_textfile => 0, data => $source, method => 'pxf2bff')->pxf2bff;
    is_deeply($source, $original, 'adding a default dose does not change the supplied Phenopacket');
    ok($person->{treatments}[0]{doseIntervals}[0]{scheduleFrequency}, 'only the output gets a schedule fallback');
    my $engine = build_convert(in_textfile => 0, data => $person, method => 'bff2pxf', test => 0, collect_report => 1);
    my $out = $engine->bff2pxf;
    ok($out->{diseases}[0]{excluded}, 'legacy negative diagnosis stays negative');
    ok(!exists $out->{diseases}[0]{negated}, 'only the Phenopackets v2 flag is written');
    ok($out->{phenotypicFeatures}[0]{excluded}, 'negative finding stays negative');
    is_deeply($out->{phenotypicFeatures}[0]{evidence}, $features->[0]{evidence}, 'all references restored');
    is_deeply($out->{metaData}, $source->{metaData}, 'original metadata preferred');
    like($out->{id}, qr/^phenopacket_id\./, 'production output has an identifier');
    my ($check) = grep { $_->{source} eq 'diseases.negated' } @{$engine->conversion_report->{stages}[0]{checks}};
    is($check->{status}, 'preserved', 'report checks the supplied exclusion flag');
};

subtest 'Phenopacket subject and metadata fallbacks' => sub {
    for my $case (
        ['male', 'MALE'], ['Other_sex', 'OTHER_SEX'], [{id => 'LOCAL:unknown'}, 'UNKNOWN_SEX'],
        [{id => 'NCIT:C16576', label => 'unrecognized'}, 'FEMALE'], ['unrecognized', 'UNKNOWN_SEX'],
    ) {
        my $pxf = build_convert(method => 'bff2pxf', in_textfile => 0, test => 0, data => {
            id => 'x', sex => $case->[0], info => {phenopacket => undef, dateOfBirth => '1970-01-03T00:00:00Z'},
        })->bff2pxf;
        is($pxf->{subject}{sex}, $case->[1], 'uses a recognized code before a label');
        is($pxf->{subject}{dateOfBirth}, '1970-01-03T00:00:00Z', 'reads legacy top-level info');
        ok($pxf->{metaData}{created}, 'no source metadata, generates metadata');
    }
    my $pxf = build_convert(method => 'bff2pxf', in_textfile => 0, data => {
        id => 'x', info => undef, phenotypicFeatures => [{negated => JSON::PP::true, featureType => {id => 'LOCAL:x'}}]
    })->bff2pxf;
    ok($pxf->{phenotypicFeatures}[0]{excluded}, 'legacy negated on Beacon input');
};

subtest 'measurement qualifiers only accompany numeric results' => sub {
    my $code = {id => 'LOCAL:lab', label => 'Lab'};
    my $out = build_convert(method => 'bff2pxf', in_textfile => 0, data => {
        id => 'x', measurements => [
            {assayCode => $code, measurementValue => {id => 'LOCAL:normal'}, _operator => '<', timeObserved => {}},
            {assayCode => $code, measurementValue => {quantity => {unit => $code}}, _operator => '>', timeObserved => {timestamp => 'invalid'}},
            {assayCode => $code, measurementValue => {unit => $code, value => 0}, _operator => '>=',
                timeObserved => {timestamp => '2024-01-02T03:04:05+01:00'}},
        ],
    })->bff2pxf;
    my ($category, $missing, $zero) = @{$out->{measurements}};
    is_deeply($category->{value}, {ontologyClass => {id => 'LOCAL:normal'}}, 'categorical result');
    for my $result ($category, $missing) {
        ok(!exists $result->{description}, 'does not invent a qualified number');
        ok(!exists $result->{timeObserved}, 'does not emit an invalid timestamp');
    }
    is($zero->{description}, 'Result: >=0', 'keeps comparison to zero');
    is($zero->{timeObserved}{timestamp}, '2024-01-02T03:04:05+01:00', 'keeps explicit time zone');
};

subtest 'sparse Phenopackets retain unknown times and optional evidence' => sub {
    my $code = {id => 'LOCAL:test'};
    my $packet = {subject => {id => '001'},
        dateOfBirth => '2000-02-01T00:00:00Z',
        medicalActions => [
            {procedure => {code => $code, performed => {timestamp => undef, reason => 'not dated'},
                info => {phenopacket => {site => 'A'}}}},
            {procedure => {code => $code, performed => undef}},
            {procedure => {code => $code}},
        ],
        exposures => [
            {type => $code, occurrence => undef},
            {type => $code, occurrence => {timestamp => undef, age => {iso8601duration => 'P1Y'}}},
        ],
        phenotypicFeatures => [
            {type => $code, onset => '2024-02-01', evidence => {reference => {notes => 'first', description => 'second'}}},
            {type => $code, onset => undef, evidence => []},
            {type => $code, evidence => undef},
        ],
    };
    my $original = dclone($packet);
    my $out = build_convert(in_textfile => 0, method => 'pxf2bff', data => $packet)->pxf2bff;
    is_deeply($packet, $original, 'merging procedure metadata leaves the incoming packet intact');
    is($out->{info}{phenopacket}{dateOfBirth}, $packet->{dateOfBirth}, 'reads top-level date when absent on subject');
    my $acts = $out->{interventionsOrProcedures};
    is_deeply($acts->[0]{info}{phenopacket}, {site => 'A', performed => {timestamp => undef, reason => 'not dated'}},
        'unknown procedure time kept alongside existing source details');
    ok(!exists $acts->[1]{dateOfProcedure} && !exists $acts->[2]{ageAtProcedure}, 'no invented procedure time');
    is($out->{exposures}[1]{ageAtExposure}{iso8601duration}, 'P1Y', 'a missing timestamp does not mask an age');
    my $features = $out->{phenotypicFeatures};
    is($features->[0]{onset}, '2024-02-01', 'plain date retained');
    is($features->[0]{evidence}{reference}{notes}, 'first', 'existing notes are not overwritten');
    ok(!defined $features->[1]{evidence} && !defined $features->[2]{evidence}, 'no invented evidence');
};

subtest 'evidence provenance and legacy aliases on export' => sub {
    my $code = {id => 'HP:0001250', label => 'Seizure'};
    my $ref = {id => 'PMID:1', description => 'published description', notes => 'legacy notes'};
    my $source = {reference => $ref, info => {internal => 1}};
    my $person = {id => 'evidence', phenotypicFeatures => [
        {featureType => $code, evidence => $source, onset => {days => 3}},
        {featureType => $code, evidence => {info => {phenopacket => {evidence => [
            $source, {reference => {notes => 'second'}}, undef,
        ]}}}},
        {featureType => $code, evidence => {info => {phenopacket => {}}, reference => {notes => 'only'}}},
        {featureType => $code, evidence => undef},
    ]};
    my $original = dclone($person);
    my $out = build_convert(method => 'bff2pxf', in_textfile => 0, data => $person)->bff2pxf;
    my ($single, $multiple, $fallback, $missing) = @{$out->{phenotypicFeatures}};
    my $expected = {reference => {id => 'PMID:1', description => 'published description'}};
    is_deeply($single->{evidence}, [$expected], 'only the standard description is written');
    is_deeply($single->{onset}, {gestationalAge => {days => 3}}, 'gestational age in days');
    is_deeply($multiple->{evidence}, [$expected, {reference => {description => 'second'}}],
        'preserved arrays use the same reference fields as single evidence objects');
    is_deeply($fallback->{evidence}, [{reference => {description => 'only'}}], 'no preserved array');
    ok(!exists $missing->{evidence}, 'an absent optional array is omitted');
    is_deeply($person, $original, 'export does not edit the source evidence');
};

subtest 'incomplete sample collection times do not imply a date' => sub {
    is_deeply(extract_pxf_biosamples({}, {biosamples => undef}, 'p'), [], 'no samples');
    my $packet = {biosamples => [
        {id => 'one', timeOfCollection => undef},
        {id => 'two', timeOfCollection => {age => {}}, phenotypicFeatures => [undef, {evidence => [
            undef, {reference => {description => 'new', notes => 'original'}}, {reference => {}},
        ]}], measurements => [undef, {procedure => {performed => undef}}]},
        {id => 'three', timeOfCollection => {interval => undef}, measurements => undef, procedure => undef},
        {id => 'four', timeOfCollection => {age => undef}, phenotypicFeatures => undef},
    ]};
    my $out = extract_pxf_biosamples({}, $packet, 'p');
    is_deeply([map {$_->{id}} @$out], [qw(one two three four)], 'keeps identified samples');
    is(scalar(grep {exists $_->{collectionDate} || exists $_->{collectionMoment}} @$out), 0,
        'no date or age manufactured from incomplete times');
    is($out->[1]{phenotypicFeatures}[0]{evidence}[1]{reference}{notes}, 'original', 'retains existing notes');
    is(scalar @{$out->[1]{measurements}}, 1, 'ignores absent measurement records');
};

subtest 'measurement results and procedures use the receiving format' => sub {
    my $negative = {id => 'LOCAL:negative', label => 'Negative'};
    my $assay = {id => 'LOCAL:test', label => 'Example assay'};
    my $draw = {id => 'LOCAL:draw', label => 'Blood draw'};
    my $procedure = {
        code => $draw,
        bodySite => {id => 'LOCAL:arm', label => 'Arm'},
        performed => {timestamp => '2025-03-04T00:00:00Z'},
    };
    my $result = {assay => $assay, value => {ontologyClass => $negative}, procedure => $procedure};
    my $packet = {id => 'pkt', subject => {id => 'S1', sex => 'FEMALE'}, measurements => [$result]};
    my $original = dclone($packet);
    for my $version (qw(2.0.0 2.3.0)) {
        my $engine = build_convert(method => 'pxf2bff', in_textfile => 0, data => $packet,
            output_version => $version, collect_report => 1);
        my $person = $engine->pxf2bff;
        my $field = $version eq '2.0.0' ? 'measures' : 'measurements';
        my $measurement = $person->{$field}[0];
        is_deeply($measurement->{measurementValue}, $negative, "$version categorical value is a Beacon term");
        is_deeply($measurement->{procedure}, {
            procedureCode => $draw, bodySite => $procedure->{bodySite}, dateOfProcedure => '2025-03-04',
        }, "$version measurement includes the collection procedure");
        my $reverse = build_convert(method => 'bff2pxf', in_textfile => 0, data => $person, collect_report => 1);
        my $restored = $reverse->bff2pxf;
        is_deeply($restored->{measurements}[0], $result, "$version restores the result and procedure");
        for my $run ($engine, $reverse) {
            my @checked = grep { $_->{status} eq 'preserved' && $_->{source} =~ /procedure(?:Code|\.code)\.id$/ }
                @{$run->conversion_report->{stages}[0]{checks}};
            is(scalar @checked, 1, "$version report checks the procedure identifier");
        }
    }
    is_deeply($packet, $original, 'neither conversion changes the input packet');

    my $part = {id => 'LOCAL:component', label => 'Component'};
    my $sample = extract_pxf_biosamples({}, {biosamples => [{id => 'B', measurements => [
        $result, {assay => $assay, complexValue => {typedQuantities => [{type => $part, quantity => {value => 0}}]}},
    ]}]}, 'S1')->[0];
    is_deeply($sample->{measurements}[0]{measurementValue}, $negative, 'biosample value uses the same representation');
    is_deeply($sample->{measurements}[1]{measurementValue}{typedQuantities}[0],
        {quantityType => $part, quantity => {value => 0}}, 'biosample maps the type and retains zero');
};

subtest 'negative findings, empty evidence and competing reference text' => sub {
    my $code = {id => 'LOCAL:feature', label => 'Finding'};
    my $source = {id => 'p', sex => 'MALE', phenotypicFeatures => [
        {featureType => $code, negated => JSON::PP::true, evidence => []},
        {featureType => $code, negated => JSON::PP::false, evidence => 'not a reference'},
        {featureType => $code, evidence => [
            {reference => {id => 'PMID:1', description => 'Source description', notes => 'Local notes'}},
            {evidenceCode => {id => 'ECO:0000033'}},
        ]},
    ]};
    my $before = dclone($source);
    my $packet = build_convert(method => 'bff2pxf', data => $source, in_textfile => 0)->bff2pxf;
    my ($negative, $positive, $documented) = @{$packet->{phenotypicFeatures}};
    ok($negative->{excluded} && !$positive->{excluded}, 'legacy negation keeps its polarity');
    ok(!exists $negative->{evidence} && !exists $positive->{evidence}, 'no empty or malformed references exported');
    is_deeply($documented->{evidence}[0]{reference}, {id => 'PMID:1', description => 'Source description'},
        'an existing description wins over local notes');
    is_deeply($source, $before, 'source text remains available');
    my $evidence = $documented->{evidence};
    $evidence->[0]{info} = {phenopacket => {origin => 'source'}};
    delete $evidence->[0]{reference}{description};
    push @{$packet->{phenotypicFeatures}}, {type => $code, evidence => [$evidence->[1]]};
    my $restored = build_convert(method => 'pxf2bff', data => $packet, in_textfile => 0)->pxf2bff;
    my $entries = $restored->{phenotypicFeatures};
    is_deeply($entries->[2]{evidence}{info}{phenopacket}, {origin => 'source', evidence => $evidence},
        'preserving multiple references keeps existing provenance');
    is_deeply($entries->[2]{evidence}{reference}, {id => 'PMID:1'}, 'no notes invented for a reference ID');
    is_deeply($entries->[3]{evidence}{evidenceCode}, $evidence->[1]{evidenceCode}, 'evidence code without reference');
};

done_testing();
