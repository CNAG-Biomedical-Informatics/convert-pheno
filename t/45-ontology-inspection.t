use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use DBI;
use Convert::Pheno::HTTP::Service qw(lookup_omop_concept search_terms is_service_error);

my $dir = tempdir(CLEANUP => 1);
local $ENV{CONVERT_PHENO_OHDSI_DB_DIR} = $dir;
is(lookup_omop_concept(12)->{state}, 'unavailable', 'missing vocabulary is explicit');
my $search = {database => 'ohdsi', column => 'label', query => 'Synthetic'};
eval { search_terms($search) };
my $missing = $@;
ok(is_service_error($missing) && $missing->status == 503 && $missing->code eq 'missing_resource',
    'a missing vocabulary is not an empty search result');
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/ohdsi.db", '', '', {RaiseError => 1});
eval { search_terms($search) };
my $invalid_db = $@;
is(lookup_omop_concept(12)->{state}, 'unavailable', 'missing concept table is not a missing concept');
ok(is_service_error($invalid_db) && $invalid_db->status == 503 && $invalid_db->code eq 'resource_error',
    'a database missing its concept table is not an empty result');
$dbh->do('CREATE TABLE OHDSI_table (concept_id INTEGER, label TEXT, id TEXT, domain_id TEXT)');
$dbh->do('CREATE INDEX concept_lookup ON OHDSI_table(concept_id)');
$dbh->do('INSERT INTO OHDSI_table VALUES (12, ?, ?, ?)', undef, 'Synthetic measurement', 'TEST:12', 'Measurement');
my $before = $dbh->selectall_arrayref('SELECT * FROM OHDSI_table');
my $result = lookup_omop_concept(12);
is($result->{state}, 'found', 'exact identifier is found');
is($result->{concept}{label}, 'Synthetic measurement', 'canonical database label is returned');
is($result->{concept}{domain_id}, 'Measurement', 'available metadata is returned');
ok(!exists $result->{concept}{standard_concept}, 'missing metadata is not invented');
is(lookup_omop_concept(13)->{state}, 'not_found', 'no approximate identifier matching');
is(lookup_omop_concept(0)->{state}, 'not_assigned', 'zero has OMOP-specific explanation');
for my $invalid ('12 OR 1=1', -1, '1.5', 2147483648, {}, undef) {
    my $ok = eval { lookup_omop_concept($invalid); 1 };
    ok(!$ok, 'invalid identifiers are rejected');
}
is_deeply($dbh->selectall_arrayref('SELECT * FROM OHDSI_table'), $before, 'inspection leaves records unchanged');
$dbh->do('INSERT INTO OHDSI_table SELECT * FROM OHDSI_table');
is(lookup_omop_concept(12)->{state}, 'unavailable', 'ambiguous identifiers are not silently selected');

subtest 'interactive search distinguishes prefixes, codes and numeric IDs' => sub {
    my $insert = $dbh->prepare('INSERT INTO OHDSI_table VALUES (?, ?, ?, ?)');
    $insert->execute($_, "Test $_", "T$_", 'Measurement') for 100..125;
    $insert->execute(126, 'Test_50%!', 'T126', 'Measurement');
    my $by_id = search_terms({%$search, column => 'concept_id', query => ' 126 '});
    is_deeply($by_id->{rows}, [lookup_omop_concept(126)->{concept}], 'numeric lookup matches inspection');
    my $miss = search_terms({%$search, column => 'id', query => '126'});
    is_deeply($miss->{rows}, [], 'a concept ID is not a vocabulary code');
    my $prefix = search_terms({%$search, query => 'test'});
    is(scalar @{$prefix->{rows}}, 25, 'returns at most 25 preview rows');
    ok($prefix->{truncated}, 'indicates when there are more matches');
    my $literal = search_terms({%$search, query => 'Test_50%!'});
    is_deeply([map { $_->{id} } @{$literal->{rows}}], ['T126'], 'search accepts literal punctuation');
    ok(!$literal->{truncated}, 'a single result is complete');
    is_deeply(search_terms({%$search, query => 'Test%' })->{rows}, [], 'percent is not a wildcard');
    is_deeply(search_terms({%$search, column => 'id', query => 't126'})->{rows}, $literal->{rows},
        'exact vocabulary codes ignore case');
};

subtest 'invalid searches fail before opening a database' => sub {
    for my $bad (undef, [], {}, {%$search, database => 'absent'}, {%$search, query => []}) {
        eval { search_terms($bad) };
        my $error = $@;
        ok(is_service_error($error) && $error->status == 422, 'need a registered database and scalar search fields');
    }
    for my $input (
        {database => '../ohdsi'}, {database => 'ncit', column => 'concept_id', query => '12'},
        {column => 'unknown'}, {query => '  '}, {query => "a\tb"}, {query => 'x' x 257},
        {column => 'concept_id', query => '12.3'}, {column => 'concept_id', query => '2147483648'},
    ) {
        eval { search_terms({%$search, %$input}) };
        my $error = $@;
        ok(is_service_error($error) && $error->status == 422, 'invalid search rejected') or diag explain $input;
    }
};

$dbh->disconnect;
done_testing;
