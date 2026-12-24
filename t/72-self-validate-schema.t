#!/usr/bin/env perl

use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
use Test::ConvertPheno qw(build_convert);
use Convert::Pheno::IO::CSVHandler qw(read_mapping_file);
use Convert::Pheno::Utils::Schema;
use Mojo::UserAgent;

# A missing vocabulary must fail locally, not depend on a web server or SSL.
local $ENV{JSON_VALIDATOR_CACHE_PATH} = '';
no warnings 'redefine';
local *Mojo::UserAgent::start = sub { die "Unexpected network request during schema validation\n" };
use warnings 'redefine';

my $mapping = read_mapping_file({
    mapping_file => 't/fixtures/csv/in/csv_mapping.yaml',
    self_validate_schema => 1,
});
is($mapping->{mappingVersion}, 2, 'the distributed mapping schema validates offline');

my $ok = eval {
    my $convert = build_convert(
        in_file              => 't/fixtures/redcap/in/redcap_data.csv',
        redcap_dictionary    => 't/fixtures/redcap/in/redcap_dictionary.csv',
        mapping_file         => 't/fixtures/redcap/in/redcap_mapping.yaml',
        schema_file          => 't/schema/malformed.json',
        self_validate_schema => 1,
        method               => 'redcap2bff',
    );
    $convert->redcap2bff;
    1;
};

ok( !$ok, 'self_validate_schema rejects malformed JSON Schema' );
like(
    $@,
    qr/does not follow JSON Schema specification/,
    'reports a schema error rather than a download or input error'
);

eval {
    Convert::Pheno::Utils::Schema::self_validate({
        '$schema' => 'https://json-schema.org/draft/2020-12/schema',
        type => 'object',
        properties => { id => { type => 'not-a-type' } },
    });
};
like($@, qr/does not follow JSON Schema specification/, 'nested field definitions are checked too');

done_testing();
