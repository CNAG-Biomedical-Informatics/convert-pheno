#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use File::Temp qw(tempfile);
use JSON::PP ();
use Storable qw(dclone);
use Test::Exception;
use Test::More;
use Test::Warn;

use Convert::Pheno::Audit::Conversion;
use Convert::Pheno::Context;
use Convert::Pheno::IO::CSVHandler qw(read_mapping_file);
use Convert::Pheno::Mapping::Shared;
use Convert::Pheno::Mapping::Compiler qw(compile_mapping);
use Convert::Pheno::Tabular::Record;
use Convert::Pheno::Tabular::ToBFF qw(run_tabular_to_bundle map_tabular_biosamples);
use Test::ConvertPheno qw(write_json_file temp_output_file slurp_file);

my $mapping = {
    mappingVersion => 2,
    source         => { profile => 'csv' },
    target         => {
        model         => 'beacon',
        schemaVersion => '2.0.0',
    },
    project => {
        id      => 'mapping_v2_test',
        version => '1',
    },
    defaults => { ontology => 'ncit' },
    records  => {
        baseline => {
            strategy     => 'firstNonNull',
            sourceFields => ['Sex'],
        },
    },
    beacon => {
        individuals => {
            id => {
                sourceFields => [qw(ParticipantId Visit)],
                primaryKey   => 'ParticipantId',
            },
            sex => {
                sourceField => 'Sex',
                terms       => {
                    Female => {
                        id    => 'NCIT:C16576',
                        label => 'Female',
                    },
                },
            },
            interventionsOrProcedures => {
                defaults => {
                    bodySite => { query => 'Intestine' },
                },
                rules => [
                    {
                        sourceField  => 'Procedure',
                        optional     => JSON::PP::true,
                        procedureCode => { query => 'Procedure' },
                        bodySite     => undef,
                    },
                ],
            },
        },
        biosamples => {
            defaults => {
                id           => { from => 'sourceValue' },
                individualId => { from => 'individualId' },
                biosampleStatus => {
                    term => {
                        id    => 'NCIT:C126101',
                        label => 'Not Available',
                    },
                },
                sampleOriginType => {
                    term => {
                        id    => 'NCIT:C17610',
                        label => 'Blood Sample',
                    },
                },
            },
            rules => [
                {
                    sourceField    => 'SampleId',
                    when          => { nonEmpty => JSON::PP::true },
                    collectionDate => { sourceField => 'SampleDate' },
                    notes          => { sourceField => 'SampleNote' },
                    obtentionProcedure => {
                        procedureCode => {
                            term => {
                                id    => 'NCIT:C15189',
                                label => 'Biopsy',
                            },
                        },
                    },
                    measurements => {
                        defaults => {
                            measurementValue => {
                                quantity => {
                                    unit => {
                                        term => {
                                            id    => 'UO:0000021',
                                            label => 'gram',
                                        },
                                    },
                                    referenceRange => {
                                        low  => 0,
                                        high => 10,
                                    },
                                },
                            },
                            procedure => {
                                procedureCode => {
                                    term => {
                                        id    => 'NCIT:C68785',
                                        label => 'Weighing',
                                    },
                                },
                            },
                        },
                        rules => [
                            {
                                sourceField => 'SampleMass',
                                when        => { nonEmpty => JSON::PP::true },
                                assayCode   => {
                                    term => {
                                        id    => 'NCIT:C25208',
                                        label => 'Weight',
                                    },
                                },
                                measurementValue => {
                                    quantity => {
                                        value => { from => 'sourceValue' },
                                    },
                                },
                            },
                        ],
                    },
                    info => { sourceFields => ['SampleSource'] },
                },
            ],
        },
    },
};

my ( $mapping_fh, $mapping_file ) = tempfile( SUFFIX => '.json', UNLINK => 1 );
close $mapping_fh;
write_json_file( $mapping_file, $mapping );

my $validated_mapping;
lives_ok {
    $validated_mapping = read_mapping_file(
        {
            mapping_file         => $mapping_file,
            schema_file          => 'share/schema/mapping-v2.json',
            self_validate_schema => 0,
        }
    );
}
'the focused biosample mapping follows the mapping v2 schema';

my @headers = qw(
  ParticipantId Visit Sex SampleId SampleDate SampleNote SampleMass SampleSource
);
my $mapping_before_compile = dclone($validated_mapping);
my $compiled = compile_mapping(
    $validated_mapping,
    source_profile => 'csv',
    headers        => \@headers,
);
is_deeply(
    $validated_mapping,
    $mapping_before_compile,
    'compilation does not mutate the author-facing mapping',
);
is(
    $compiled->{beacon}{biosamples}{mappings}[0]{source}{field},
    'SampleId',
    'compact sourceField is compiled to the execution selector',
);
is(
    $compiled->{beacon}{biosamples}{mappings}[0]{target}{measurements}[0]
      {target}{measurementValue}{quantity}{unit}{term}{id},
    'UO:0000021',
    'nested collection defaults are deep-merged into compiled rules',
);
ok(
    !exists $compiled->{beacon}{individuals}{interventionsOrProcedures}[0]
      {target}{bodySite},
    'null removes an optional inherited target property',
);

my $converter = bless {
    data_mapping_file => $compiled,
    source_info       => 1,
    test              => 1,
}, 'Local::TabularConverter';
my $context = Convert::Pheno::Context->new(
    {
        source_format => 'csv',
        target_format => 'beacon',
        entities      => [qw(individuals biosamples)],
    }
);

my $baseline_row = {
    ParticipantId => 'P1',
    Visit         => 'baseline',
    Sex           => 'Female',
    SampleId      => undef,
    SampleDate    => undef,
    SampleNote    => undef,
    SampleMass    => undef,
    SampleSource  => undef,
};
my $followup_row = {
    ParticipantId => 'P1',
    Visit         => 'follow-up',
    Sex           => undef,
    SampleId      => 'BIO-1',
    SampleDate    => '2025-04-15',
    SampleNote    => 'Aliquot A',
    SampleMass    => '4.5',
    SampleSource  => 'laboratory export',
};
my $baseline_before = dclone($baseline_row);
my $followup_before = dclone($followup_row);

my $baseline_bundle = run_tabular_to_bundle( $converter, $baseline_row, $context );
my $followup_bundle = run_tabular_to_bundle( $converter, $followup_row, $context );

is_deeply( $baseline_row, $baseline_before, 'baseline processing does not mutate the caller-owned row' );
is_deeply( $followup_row, $followup_before, 'follow-up processing does not mutate the caller-owned row' );
is( scalar @{ $baseline_bundle->entities('biosamples') }, 0, 'a row without a sample id emits no biosample' );

my $individual = $followup_bundle->primary_entity('individuals');
is( $individual->{id}, 'P1:follow-up', 'the follow-up row remains convertible after baseline propagation' );
is( $individual->{sex}{id}, 'NCIT:C16576', 'the propagated value is available to the target mapping' );
ok( !defined $individual->{info}{CSV_columns}{Sex}, 'individual provenance retains the original missing value' );

my $biosample = $followup_bundle->primary_entity('biosamples');
is( $biosample->{id}, 'BIO-1', 'mapping emits a first-class biosample id' );
is( $biosample->{individualId}, 'P1:follow-up', 'biosample references the generated individual' );
is( $biosample->{biosampleStatus}{id}, 'NCIT:C126101', 'biosample status is mapped as an ontology term' );
is( $biosample->{sampleOriginType}{id}, 'NCIT:C17610', 'sample origin is mapped as an ontology term' );
is( $biosample->{collectionDate}, '2025-04-15', 'collection date is normalized for BFF' );
is( $biosample->{notes}, 'Aliquot A', 'biosample notes are mapped from their explicit source field' );
is( $biosample->{obtentionProcedure}{procedureCode}{id}, 'NCIT:C15189', 'obtention procedure is mapping-driven' );
is( $biosample->{measurements}[0]{assayCode}{id}, 'NCIT:C25208', 'biosample measurement has an assay code' );
is( $biosample->{measurements}[0]{measurementValue}{quantity}{value}, 4.5, 'biosample measurement is numeric' );
is( $biosample->{measurements}[0]{measurementValue}{quantity}{unit}{id}, 'UO:0000021', 'biosample measurement has a CURIE unit' );
is( $biosample->{info}{SampleSource}, 'laboratory export', 'selected biosample source metadata is retained' );
ok( !defined $biosample->{info}{CSV_columns}{Sex}, 'biosample provenance also retains the original missing value' );

subtest 'the report distinguishes sample measurements from individual measurements' => sub {
    my $copy = bless { data_mapping_file => $compiled, source_info => 1, test => 1,
        _report => Convert::Pheno::Audit::Conversion->new( 'csv2bff', $context->entities ),
    }, 'Local::TabularConverter';
    run_tabular_to_bundle( $copy, $baseline_row, $context );
    my $result = run_tabular_to_bundle( $copy, $followup_row, $context );
    is_deeply( $result->primary_entity('biosamples'), $biosample, 'unchanged output' );
    my $stage = $copy->{_report}->summary;
    my %counts = map { $_->{target} => $_ } @{ $stage->{records} };
    is( $counts{biosamples}{skipped}, 1, 'baseline has no sample' );
    is( $counts{biosamples}{written}, 1, 'sample on follow-up' );
    is( $counts{'biosamples.measurements'}{written}, 1, 'sample measurement' );
    is( $stage->{counts}{relationship}{linked}, 1, 'individual ID matches' );
    my ($mass) = grep { $_->{target} eq 'biosamples.measurements.measurementValue.quantity.value' }
        @{ $stage->{checks} };
    is( $mass->{status}, 'preserved', 'numeric sample mass retained' );
};

subtest 'collection and procedure dates use the same source but different missing-value policies' => sub {
    my $doc = dclone($mapping);
    my $i = $doc->{beacon}{individuals};
    $i->{interventionsOrProcedures} = {rules => [{
        sourceField => 'Procedure',
        procedureCode => {term => {id => 'NCIT:C15189', label => 'Biopsy'}},
        dateOfProcedure => {sourceField => 'SampleDate'},
    }]};
    $i->{karyotypicSex} = {sourceField => 'Karyotype', value => {from => 'sourceValue'},
        when => {notValues => ['unknown']}};
    my $copy = bless {data_mapping_file => compile_mapping($doc, source_profile => 'csv'),
        source_info => 0, test => 1}, 'Local::TabularConverter';
    my $row = {%$followup_row, Sex => 'Female', Procedure => 'Biopsy', Karyotype => 'XX',
        SampleDate => ' 15.04.2025 '};
    my $valid = run_tabular_to_bundle($copy, $row, $context);
    my $person = $valid->primary_entity('individuals');
    is($valid->primary_entity('biosamples')->{collectionDate}, '2025-04-15', 'normalized sample date');
    is($person->{interventionsOrProcedures}[0]{dateOfProcedure}, '2025-04-15', 'normalized procedure date');
    is($person->{karyotypicSex}, 'XX', 'keeps the explicit scalar value');

    my $bad;
    warnings_like {
        $bad = run_tabular_to_bundle($copy, {%$row, SampleDate => 'not-a-date', Karyotype => 'unknown'}, $context);
    } [qr/Invalid date format/, qr/Invalid date format/], 'each invalid date is reported';
    ok(!exists $bad->primary_entity('biosamples')->{collectionDate}, 'invalid optional date omitted');
    my $partial = $bad->primary_entity('individuals');
    is($partial->{interventionsOrProcedures}[0]{dateOfProcedure}, '1900-01-01', 'same fallback as absent procedure date');
    ok(!exists $partial->{karyotypicSex}, 'notValues excludes the source sentinel');
};

sub csv_rules {
    my ($doc, %options) = @_;
    write_json_file($mapping_file, $doc);
    my $valid = read_mapping_file({
        mapping_file => $mapping_file,
        schema_file  => 'share/schema/mapping-v2.json',
        self_validate_schema => 0,
    });
    return bless {
        data_mapping_file => compile_mapping($valid, source_profile => 'csv'),
        _report => Convert::Pheno::Audit::Conversion->new('csv2bff', $context->entities),
        %options,
    }, 'Local::TabularConverter';
}

subtest 'preparsed rows and biosample-only conversions' => sub {
    my $copy = dclone($followup_row);
    $copy->{Sex} = 'Female';
    my $row = Convert::Pheno::Tabular::Record->new({source => 'csv', raw => $copy});
    my $worker = csv_rules($mapping, test => 1,
        _report => Convert::Pheno::Audit::Conversion->new('csv2bff', ['biosamples']));
    my $sample = run_tabular_to_bundle($worker, $row, $context)->primary_entity('biosamples');
    is_deeply($sample, map_tabular_biosamples($worker, $row, 'P1:follow-up')->[0],
        'sample augmentation accepts a preparsed record');
    ok(!grep({$_->{target} eq 'sex'} @{$worker->{_report}->summary->{checks}}),
        'internal individual fields are not reported as biosample output');
    my $without = dclone($mapping);
    delete $without->{beacon}{biosamples};
    is_deeply(map_tabular_biosamples(csv_rules($without), $row, 'P1:follow-up'), [],
        'no biosamples without a rule');
    throws_ok { run_tabular_to_bundle({data_mapping_file => $mapping}, $row) } qr/not compiled/;
    throws_ok { run_tabular_to_bundle({}, $row) } qr/not compiled/;
};

subtest 'unusable rows and missing visits are reported separately' => sub {
    my $doc = dclone($mapping);
    $doc->{records}{visitId} = {sourceField => 'Visit'};
    $doc->{beacon}{individuals}{id}{missingValue} = 'undated';
    my $worker = csv_rules($doc, source_info => 0);
    run_tabular_to_bundle($worker, {%$baseline_row, ParticipantId => undef}, $context);
    run_tabular_to_bundle($worker, {%$baseline_row, Sex => undef}, $context);

    for my $visit (undef, '', '0') {
        my $result = run_tabular_to_bundle($worker, {%$followup_row, Sex => 'Female',
            Visit => $visit, SampleDate => undef, SampleNote => undef}, $context);
        my $sample = $result->primary_entity('biosamples');
        ok(!exists $sample->{collectionDate} && !exists $sample->{notes}, 'no empty optional properties');
        is($sample->{individualId}, length($visit // '') ? 'P1:0' : 'P1:undated', 'composite ID');
        my $mass = $sample->{measurements}[0];
        if (defined $visit && length $visit) {
            is($mass->{_visit}{id}, '0', 'zero is a valid visit ID');
        }
        else {
            ok(!exists $mass->{_visit}, 'no encounter invented for an absent visit');
        }
    }
    my $summary = $worker->{_report}->summary;
    my ($people) = grep { $_->{target} eq 'individuals' } @{$summary->{records}};
    is($people->{skipped}, 2, 'missing primary key cannot seed the baseline for another row');
    is($summary->{counts}{relationship}{missing}, 2, 'only the two missing visits need attention');
};

subtest 'sample inclusion, identity and parent linkage are separate rules' => sub {
    my $doc = dclone($mapping);
    my $spec = $doc->{beacon}{biosamples};
    my $rule = $spec->{rules}[0];
    $rule->{sourceField} = 'Collected';
    $rule->{when} = {nonEmpty => JSON::PP::true, values => ['01']};
    $rule->{id} = {sourceField => 'SampleId'};
    $rule->{individualId} = {sourceField => 'Owner'};
    $rule->{sampleOriginDetail} = {term => {id => 'LOCAL:plasma', label => 'Plasma'}};
    delete @$rule{qw(obtentionProcedure info)};
    my $worker = csv_rules($doc, convertPheno => {version => 'test'});
    my $row = {%$followup_row, Sex => 'Female', Collected => '01'};
    for my $invalid ({Collected => ''}, {Collected => '1'}, {SampleId => undef}) {
        my $out = run_tabular_to_bundle($worker, {%$row, %$invalid}, $context);
        is_deeply($out->entities('biosamples'), [], 'no matching collection code or no sample ID');
    }
    for my $owner (undef, 'P2') {
        my $out = run_tabular_to_bundle($worker, {%$row, Owner => $owner}, $context);
        my $sample = $out->primary_entity('biosamples');
        is($sample->{sampleOriginDetail}{id}, 'LOCAL:plasma', 'retains specimen detail');
        is($sample->{info}{convertPheno}{version}, 'test', 'sample has conversion metadata');
    }
    my $links = $worker->{_report}->summary->{counts}{relationship};
    is_deeply([@$links{qw(missing mismatch)}], [1, 1], 'absent and inconsistent parent IDs distinguished');

    delete $rule->{individualId};
    delete $spec->{defaults}{individualId};
    my $auto = run_tabular_to_bundle(csv_rules($doc), $row, $context);
    is($auto->primary_entity('biosamples')->{individualId}, 'P1:follow-up', 'defaults to the current individual');
};

subtest 'quantities can come from the cell, a different column, or a mapping constant' => sub {
    my $doc = dclone($mapping);
    my $i = $doc->{beacon}{individuals};
    my $grams = {term => {id => 'UO:0000021', label => 'gram'}};
    $i->{info} = {sourceFields => [qw(Age Notes)], ageRange => {sourceField => 'Age'}};
    $i->{diseases} = {rules => [{
        sourceField => 'Diagnosis', diseaseCode => {term => {id => 'LOCAL:test', label => 'Test'}},
        ageOfOnset => {sourceField => 'Onset'}, familyHistory => {sourceField => 'Family'},
    }]};
    $i->{exposures} = {rules => [{
        sourceField => 'Contact', exposureCode => {term => {id => 'LOCAL:dust', label => 'Dust'}},
        value => {sourceField => 'Amount'}, unit => $grams, date => {sourceField => 'Date'},
        duration => {literal => 'P1D'},
    }]};
    $i->{measurements} = {
        defaults => {assayCode => {term => {id => 'LOCAL:mass', label => 'Mass'}},
            measurementValue => {quantity => {unit => $grams}}},
        rules => [
            {sourceField => 'Mass'},
            {sourceField => 'Contact', measurementValue => {quantity => {value => {sourceField => 'Amount'}}}},
            {sourceField => 'Control', measurementValue => {quantity => {value => {literal => 1.5}}}},
        ],
    };
    $i->{treatments} = {rules => [{
        sourceField => 'Dose', treatmentCode => {term => {id => 'LOCAL:drug', label => 'Drug'}},
        cumulativeDose => {unit => $grams}, ageAtOnset => {sourceField => 'Age'},
    }]};
    my $worker = csv_rules($doc, source_info => 0);
    my $row = {%$baseline_row, Age => '19', Diagnosis => 'Test', Dose => '0', Contact => 'yes',
        Amount => '0.00', Date => '2025-01-15', Mass => '2,5 - g', Control => 'yes'};
    my $person = run_tabular_to_bundle($worker, $row)->primary_entity('individuals');
    is_deeply([map { $_->{measurementValue}{quantity}{value} } @{$person->{measurements}}],
        [2.5, 0, 1.5], 'decimal comma with a unit, explicit zero and fixed positive value');
    ok(!exists $person->{diseases}[0]{familyHistory}, 'unknown family history is not false');
    is_deeply([@{$person->{exposures}[0]}{qw(value date duration)}],
        [0, '2025-01-15', 'P1D'], 'exposure uses amount, not the selection flag');
    is($person->{treatments}[0]{cumulativeDose}{value}, 0, 'zero dose retained');
    is_deeply($person->{treatments}[0]{ageAtOnset}, {age => {iso8601duration => 'P19Y'}},
        'treatment age read from another column');
    ok(!exists $person->{info}{ageRange}, 'exact age not presented as an age range');
    ok(!exists $person->{exposures}[0]{_info} && !exists $person->{treatments}[0]{_info},
        'no source fields when disabled');
    my ($amount) = grep { $_->{source} eq 'Amount' } @{$worker->{_report}->summary->{checks}};
    is($amount->{status}, 'transformed', 'audit names the field holding the quantity');
    for my $missing (undef, '', '\N') {
        my $next = csv_rules($doc);
        my $input = {%$row, Amount => $missing, Family => 'Unknown'};
        my $partial = run_tabular_to_bundle($next, $input)->primary_entity('individuals');
        my $plain = run_tabular_to_bundle(csv_rules($doc, _report => undef), $input)->primary_entity('individuals');
        is_deeply($partial, $plain, 'enabling the report does not modify incomplete records');
        is_deeply([map { $_->{measurementValue}{quantity}{value} } @{$partial->{measurements}}],
            [2.5, 1.5], 'missing result does not create a null quantity');
        ok(!exists $partial->{diseases}[0]{familyHistory}, 'unknown is not a valid boolean');
        my ($skipped) = grep { $_->{target} eq 'measurements' && $_->{source} eq 'Contact' }
            @{$next->{_report}->summary->{records}};
        is($skipped->{skipped}, 1, 'selection without an amount is accounted for');
        my ($missing_check) = grep { $_->{source} eq 'Amount' && $_->{target} =~ /quantity\.value$/ }
            @{$next->{_report}->summary->{checks}};
        is($missing_check->{status}, 'missing', 'the report identifies the missing quantity column');
    }
};

subtest 'rules can replace a constant target without changing sibling defaults' => sub {
    my $doc = dclone($mapping);
    my $i = $doc->{beacon}{individuals};
    $i->{diseases} = {
        defaults => {diseaseCode => {term => {id => 'LOCAL:A', label => 'Default'}}},
        rules => [
            {sourceField => 'Primary'},
            {sourceField => 'Secondary', diseaseCode => {terms => {B => {id => 'LOCAL:B', label => 'Reviewed'}}}},
            {sourceField => 'Other'},
        ],
    };
    $i->{measurements} = {
        defaults => {
            assayCode => {term => {id => 'LOCAL:mass', label => 'Mass'}},
            measurementValue => {quantity => {
                unit => {term => {id => 'UO:0000021', label => 'gram'}},
                value => {literal => 10},
            }},
        },
        rules => [
            {sourceField => 'Control'},
            {sourceField => 'Sample', measurementValue => {quantity => {value => {sourceField => 'Amount'}}}},
            {sourceField => 'Mass', measurementValue => {quantity => {value => {from => 'sourceValue'}}}},
        ],
    };
    my $row = {%$baseline_row, Primary => 'yes', Secondary => 'B', Other => 'yes',
        Control => 'yes', Sample => 'yes', Amount => '0.5', Mass => '3'};
    my $person = run_tabular_to_bundle(csv_rules($doc), $row)->primary_entity('individuals');
    is_deeply([map { $_->{diseaseCode}{id} } @{$person->{diseases}}],
        [qw(LOCAL:A LOCAL:B LOCAL:A)], 'a reviewed value overrides a fixed term on just one column');
    is_deeply([map { $_->{measurementValue}{quantity}{value} } @{$person->{measurements}}],
        [10, 0.5, 3], 'fixed value, companion column and current value stay distinct');
};

subtest 'unassigned choices and missing field notes are not failed database searches' => sub {
    my $doc = dclone($mapping);
    my $i = $doc->{beacon}{individuals};
    my $biopsy = {id => 'NCIT:C15189', label => 'Biopsy'};
    $i->{interventionsOrProcedures} = {rules => [{
        sourceField => 'Procedure', procedureCode => {terms => {B => $biopsy}},
        bodySite => {query => {from => 'fieldNote'}},
        ageAtProcedure => {sourceField => 'Age'}, dateOfProcedure => {sourceField => 'Date'},
    }]};
    $i->{measurements} = {rules => [{
        sourceField => 'Weight', assayCode => {term => {id => 'LOCAL:weight', label => 'Weight'}},
        measurementValue => {quantity => {unit => {
            terms => {kg => {id => 'UO:0000009', label => 'kilogram'}}, query => {from => 'fieldNote'},
        }}},
    }]};
    my $audit = temp_output_file(suffix => '.tsv');
    my $worker = csv_rules($doc, term_audit_file => $audit);
    my $row = {%$baseline_row, Sex => 'Unknown', Procedure => 'B', Age => '19', Weight => '0 - kg'};
    my $person = run_tabular_to_bundle($worker, $row)->primary_entity('individuals');
    my $procedure = $person->{interventionsOrProcedures}[0];
    is_deeply($procedure->{procedureCode}, $biopsy, 'reviewed code assigned');
    is($procedure->{dateOfProcedure}, '1900-01-01', 'missing procedure date uses standard default');
    is_deeply($procedure->{ageAtProcedure}, {age => {iso8601duration => 'P19Y'}}, 'age read independently');
    my $quantity = $person->{measurements}[0]{measurementValue}{quantity};
    is($quantity->{unit}{id}, 'UO:0000009', 'explicit unit matches a reviewed field note');
    is($quantity->{value}, 0, 'zero survives splitting the cell');
    my %terms = map { $_->{target} => $_->{status} }
        grep { $_->{kind} eq 'terminology' } @{$worker->{_report}->summary->{checks}};
    is($terms{sex}, 'unassigned', 'choice absent from a partial list');
    is($terms{'interventionsOrProcedures.bodySite'}, 'unassigned', 'no field note in CSV');
    is($terms{'measurements.measurementValue.quantity.unit'}, 'assigned', 'unit not looked up in SQLite');
    my $next = run_tabular_to_bundle($worker, {%$row, Weight => '2'})->primary_entity('individuals');
    is($next->{measurements}[0]{measurementValue}{quantity}{unit}{id}, 'NCIT:C126101',
        'no unit assigned from a previous row');
    finalize_term_audit($worker);
    my $tsv = slurp_file($audit);
    like($tsv, qr/\tSex\tUnknown\tUnknown\t\t\tNot Available\tNCIT:C126101\t[^\n]*\tnot_searched\t/,
        'no lookup column or guessed term for an unassigned value');
    like($tsv, qr/\tProcedure\tB\tB\t\t\tBiopsy\tNCIT:C15189\t[^\n]*\tdirect_mapping\t/,
        'TSV identifies a configured assignment');
};

done_testing();
