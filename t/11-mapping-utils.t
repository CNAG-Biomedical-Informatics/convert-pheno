#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
use Test::Warn;
use Test::Exception;
use JSON::XS qw(encode_json);
use Convert::Pheno::OMOP::Definitions qw(MAX_OMOP_INTEGER);
use Convert::Pheno::Mapping::Shared qw(
  allocate_surrogate_integer
  convert2boolean
  convert_date_to_iso8601
  convert_label_to_days
  dotify_and_coerce_number
  get_age_from_date_and_birthday
  get_date_at_age
  get_date_component
  get_info
  map2ohdsi
  map2redcap_dict
  map_age_range
  map_iso8601_date2timestamp
  map_iso8601_timestamp2date
  map_omop_visit_occurrence
  merge_omop_tables
  validate_format
);

is( map_iso8601_date2timestamp('2020-03-04'), '2020-03-04T00:00:00Z', 'maps date to timestamp' );
is( map_iso8601_date2timestamp('1963-12-31 00:00:00'), '1963-12-31T00:00:00Z', 'formats an OMOP birth datetime' );
is( map_iso8601_date2timestamp('2024-04-30T23:59:59Z'), '2024-04-30T23:59:59Z', 'preserves an existing timestamp' );
is( map_iso8601_date2timestamp('2024-02-29'), '2024-02-29T00:00:00Z', 'accepts leap days' );
is( map_iso8601_date2timestamp('2020-03-04T10:11:12.123Z'), '2020-03-04T10:11:12Z', 'keeps whole seconds' );
for my $invalid (qw(1900-02-29 2024-04-31 2024-00-01 2024-13-01 2024-01-00 2024-01-01T24:00:00)) {
    my $ok = eval { map_iso8601_date2timestamp($invalid); 1 };
    ok( !$ok, "rejects invalid date or time $invalid" );
}
is( map_iso8601_timestamp2date('2020-03-04 10:11:12'), '2020-03-04', 'maps timestamp to date' );

is( get_date_component( '2020-03-04T10:11:12Z', 'month' ), '03', 'extracts month component' );
warning_like {
    is( get_date_component( '2020-03-04T10:11:12Z', 'foo' ), '2020', 'falls back to year for invalid component' );
} qr/Invalid component <foo>/, 'warns on invalid date component';

is_deeply(
    map_age_range('7'),
    { age => { iso8601duration => 'P7Y' } },
    'maps scalar age to iso8601duration'
);
is_deeply(
    map_age_range('70+'),
    {
        ageRange => {
            start => { iso8601duration => 'P70Y' },
            end   => { iso8601duration => 'P999Y' },
        }
    },
    'maps plus range to bounded ageRange'
);

is( convert_label_to_days( 'weeks', 2 ), 14, 'converts plural week label to days' );
is( convert_label_to_days( 'month', 2 ), 60, 'converts month label to days' );
is( convert_label_to_days( 'fortnight', 2 ), undef, 'returns undef for unsupported duration label' );
is( convert_label_to_days( undef, 2 ), undef, 'returns undef for missing label' );
is( convert_label_to_days('day', undef), undef, 'duration without a count is unknown' );
is( convert_label_to_days('day', 'several'), undef, 'non-numeric count is not zero' );
is( convert_label_to_days('days', 0), 0, 'zero days is an explicit duration' );
is( encode_json([map { dotify_and_coerce_number($_) } (undef, '', '0,5', '<1')]),
    '[null,null,0.5,"<1"]', 'a bound is not silently converted to an exact number' );
is( encode_json([map { convert2boolean($_) } qw(True FALSE)]), '[true,false]', 'JSON booleans' );

ok( convert2boolean('yes'), 'maps yes to true' );
ok( !convert2boolean('no'), 'maps no to false' );
is( convert2boolean('maybe'), undef, 'returns undef for unknown boolean string' );

is( get_age_from_date_and_birthday( { birth_day => '2000-05-03', date => '2010-05-02' } ), 'P9Y', 'computes age before birthday' );
is( get_age_from_date_and_birthday( { birth_day => '2000-05-03', date => '2010-05-03' } ), 'P10Y', 'computes age on birthday' );
is( get_date_at_age( 'P999Y', 1900 ), '1900-01-01', 'does not add the missing age to the default birth year' );
is( get_date_at_age( 'P999Y', '1984-05-06' ), '1900-01-01', 'uses the default date for missing age even with a known birth date' );
is( get_date_at_age( 'P31Y', '1984' ), '2015-01-01', 'uses January 1 when OMOP provides only a birth year' );
is( get_date_at_age( 'P0Y', 2000 ), '2000-01-01', 'handles age zero and a numeric birth year' );
is( get_date_at_age( 'P2Y', '2000-01-01' ), '2002-01-01', 'computes date at age for full-year duration' );
is( get_date_at_age( 'P2Y', '2000-05-06' ), '2002-05-06', 'retains the month and day of a complete birth date' );
is( get_date_at_age( 'P2Y', '2000-02-29' ), '2002-03-01', 'keeps DateTime leap-day handling' );

is( validate_format( { subject => {} }, 'pxf' ), 1, 'recognizes pxf format' );
is( validate_format( { id => 'x' }, 'bff' ), 1, 'recognizes non-pxf as bff format' );

is_deeply(
    merge_omop_tables(
        [
            {
                PERSON      => { person_id => 1 },
                OBSERVATION => [ { observation_id => 1 } ],
            },
            'not-a-hash',
            {
                OBSERVATION => [ { observation_id => 2 } ],
                MEASUREMENT => { measurement_id => 1 },
            },
        ]
    ),
    {
        PERSON      => [ { person_id => 1 } ],
        OBSERVATION => [ { observation_id => 1 }, { observation_id => 2 } ],
        MEASUREMENT => [ { measurement_id => 1 } ],
    },
    'merge_omop_tables merges array and scalar table rows and skips non-hash entries'
);

subtest 'field dates and partial ages' => sub {
    for my $date ( ' 2020-03-04 ', '2020.03.04', '04.03.2020' ) {
        is( convert_date_to_iso8601($date), '2020-03-04', "normalizes $date" );
    }
    is( convert_date_to_iso8601(undef), '1900-01-01', 'missing date uses the default' );
    is( get_date_component('2020-03-04'), '2020', 'default component is the year' );
    for my $provided (qw(date birth_day)) {
        ok( !defined get_age_from_date_and_birthday({ $provided => '2000-05-01' }),
            "$provided alone does not determine an age" );
    }
};

subtest 'only attach a visit to its own person' => sub {
    my $visit = {
        person_id => 1, visit_occurrence_id => 3,
        visit_start_date => '2020-01-01', visit_end_date => '2020-01-03',
        visit_concept_id => 10, visit_type_concept_id => 44818517,
    };
    my %args = (
        self => { visit_occurrence => { 3 => $visit }, source_info => 0 },
        ohdsi_dict => { 10 => { vocabulary_id => 'Visit Type', concept_name => 'Inpatient', concept_code => 'IP' } },
        visit_occurrence_id => 3, person_id => 1,
    );
    my $mapped = map_omop_visit_occurrence(\%args);
    is_deeply( $mapped->{concept}, { id => 'Visit_Type:IP', label => 'Inpatient' },
        'a visit concept can be read from the local CONCEPT table' );
    is( $mapped->{end_date}, '2020-01-03T00:00:00Z', 'keeps the end of the visit' );
    ok( !exists $mapped->{_info}, 'source_info off omits raw visit columns' );
    delete $args{self}{source_info};
    is_deeply( map_omop_visit_occurrence(\%args)->{_info}{VISIT_OCCURRENCE}{OMOP_columns},
        $visit, 'by default the visit keeps the original row' );
    $args{self}{source_info} = 1;
    is_deeply( map_omop_visit_occurrence(\%args)->{_info}{VISIT_OCCURRENCE}{OMOP_columns},
        $visit, 'explicit source_info retains the same row' );
    for my $field (qw(visit_occurrence_id person_id)) {
        for my $invalid (undef, '', '\N', 0, 7) {
            ok( !defined map_omop_visit_occurrence({ %args, $field => $invalid }),
                "absent or unrelated $field cannot associate an encounter" );
        }
    }
    delete $visit->{person_id};
    ok( !defined map_omop_visit_occurrence(\%args), 'a visit without an owner is not attached' );
};

is_deeply( merge_omop_tables({ PERSON => { person_id => 1 } }), { PERSON => [{ person_id => 1 }] },
    'one person still produces an array of table rows' );
eval { merge_omop_tables({}) };
like( $@, qr/Expected an array reference/, 'empty object is not a single-person table set' );

subtest 'surrogate integers respect reserved IDs and the OMOP integer limit' => sub {
    my $ctx = {};
    for my $missing (undef, '') {
        throws_ok { allocate_surrogate_integer($ctx, $missing, 'A') } qr/Missing scope/, 'requires a namespace';
        throws_ok { allocate_surrogate_integer($ctx, 'visit', $missing) } qr/Missing source key/, 'requires an ID';
    }
    my $reserved = {1 => 1, 2 => 1, 4 => 1};
    is(encode_json([map { allocate_surrogate_integer($ctx, 'visit', $_, $reserved) } qw(0 00 0)]),
        '[3,5,3]', 'different codes, stable integers, no collisions');
    $ctx->{_surrogate_integer_counter}{person} = MAX_OMOP_INTEGER - 1;
    is(allocate_surrogate_integer($ctx, 'person', '0'), MAX_OMOP_INTEGER, 'last representable ID');
    throws_ok { allocate_surrogate_integer($ctx, 'person', '1') } qr/overflow for <person>/,
        'cannot allocate an invalid OMOP integer';
    is(allocate_surrogate_integer($ctx, 'person', '0'), MAX_OMOP_INTEGER, 'existing mapping still usable');
};

subtest 'optional source metadata is not invented' => sub {
    my $lookup = {field => 'code', participant => {code => '01'},
        redcap_dict => {code => {_labels => {'01' => 'First', 1 => 'One'}, 'Field Note' => 'Category'}}};
    is(map2redcap_dict($lookup), 'Category', 'dictionary field note');
    is(map2redcap_dict({%$lookup, labels => 1}), 'First', 'code with a leading zero keeps its own label');
    my $dict = { 12 => {vocabulary_id => 'Type Concept', concept_code => '012'} };
    is_deeply(map2ohdsi({ohdsi_dict => $dict, concept_id => 12}),
        {id => 'Type_Concept:012', label => undef}, 'no invented label when the source provides only a code');
    local @ENV{qw(LOGNAME USER USERNAME)};
    local $? = 23 << 8;
    my $info = get_info({_beacon_version => '2.3.0'});
    is($?, 23 << 8, 'host query does not replace the previous process status');
    like(encode_json([$info->{threadshost}]), qr/^\[[1-9][0-9]*\]$/, 'positive numeric CPU count');
    is($info->{user}, 'dummy-user', 'user fallback for a minimal runtime');
    is($info->{beaconSchemaVersion}, '2.3.0', 'records the selected schema');
    ok(!exists get_info({})->{beaconSchemaVersion}, 'no implicit schema on an intermediate record');
};

done_testing();
