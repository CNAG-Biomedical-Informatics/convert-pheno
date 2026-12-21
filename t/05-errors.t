#!/usr/bin/env perl
use strict;
use warnings;

use lib qw(./lib ../lib t/lib);
use Test::More;
use Test::Exception;
use Test::ConvertPheno qw(build_convert is_ld_arch);

BEGIN {
    if ( is_ld_arch() ) {
        require Test::More;
        Test::More::plan(
            skip_all => 'Skipping tests on ld architectures due to known issues'
        );
        exit;
    }
}

my $base = {
    in_file           => 't/fixtures/redcap/in/redcap_data.csv',
    redcap_dictionary => 't/fixtures/redcap/in/redcap_dictionary.csv',
    mapping_file      => 't/fixtures/redcap/in/redcap_mapping.yaml',
    schema_file       => 'share/schema/mapping-v2.json',
    method            => 'redcap2bff',
};

{
    my %err = (
        ERR1 => build_convert( %{$base}, in_file => 'dummy' ),
        ERR2 => build_convert( %{$base}, mapping_file => 'dummy' ),
        ERR3 => build_convert( %{$base}, method => 'foo2bar' ),
        ERR4 => build_convert( %{$base}, schema_file => 'dummy' ),
    );

    for my $name ( sort keys %err ) {
        my $convert = $err{$name};
        dies_ok { $convert->redcap2bff } "dies for $name";
    }
}

{
    my $convert = build_convert(
        in_file       => 't/fixtures/csv/in/csv_data.csv',
        mapping_file  => 't/fixtures/csv/in/csv_mapping.yaml',
        sep           => ';',
        method        => 'csv2bff',
    );
    throws_ok { $convert->csv2bff } qr/--sep <;>/, 'rejects the wrong CSV separator';
}

done_testing();
