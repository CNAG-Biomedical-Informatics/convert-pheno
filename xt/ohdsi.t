#!/usr/bin/env perl
use strict;
use warnings;
use lib qw(./lib ../lib t/lib);

use Test::More;
use Test::ConvertPheno
  qw(build_convert has_ohdsi_db temp_output_file structured_files_match);

plan skip_all => "the current share/db bundle must contain ohdsi.db"
  unless has_ohdsi_db();

my $tmp_file = temp_output_file();
my $convert  = build_convert(
    in_files => [
        't/fixtures/omop/5.4/in/CONCEPT.csv',
        't/fixtures/omop/5.4/in/DRUG_EXPOSURE.csv',
        't/fixtures/omop/5.4/in/PERSON.csv',
    ],
    out_file => $tmp_file,
    ohdsi_db => 1,
    method   => 'omop2bff',
);

ok( $convert->omop2bff, 'omop2bff runs with OHDSI db' );
ok(
    structured_files_match( 't/fixtures/omop/5.4/out/bff/2.3.0/ohdsi.json', $tmp_file ),
    'omop2bff with OHDSI db matches reduced fixture'
);

done_testing();
