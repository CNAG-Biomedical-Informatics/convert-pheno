#!/usr/bin/env perl

# mrueda : Oct-18-22
# This test is meant to be run locally during develpment
# Otherwise we will need to unnecessarily deploy Inline/protobuff/Python,etc

use strict;
use warnings;
use lib qw(./lib ../lib t/lib);

use Test::More;

# Check optional dependencies before Inline's compile-time import below. Normal
# installations do not need the Python bridge used by this development test.
BEGIN {
    eval { require Inline; require Inline::Python; 1 }
      or plan skip_all => 'Phenopackets validation requires Inline and Inline::Python';
    eval {
        Inline::Python::py_eval('from google.protobuf.json_format import Parse; from phenopackets import Phenopacket');
        1;
    } or plan skip_all => 'Phenopackets validation requires the Python protobuf and phenopackets packages';
}

plan tests => 7;

my %cases = (
    bff2pxf => {
        out => 't/fixtures/bff/2.0.0/out/pxf/2.0.0/pxf.json'
    },
    omop2pxf => {
        out => 't/fixtures/omop/5.4/out/pxf/2.0.0/pxf.json'
    },
    redcap2pxf => {
        out => 't/fixtures/redcap/out/pxf/2.0.0/pxf.json'
    },
    cdiscodm2pxf => {
       out => 't/fixtures/cdisc-odm/1.3/out/pxf/2.0.0/pxf.json'
    },
    datasetjson2pxf => {
       out => 't/fixtures/dataset-json/1.1/out/pxf/2.0.0/pxf.json'
    },
    fhir2pxf => {
       out => 't/fixtures/fhir/r4/out/pxf/2.0.0/pxf.json'
    },
    openehr2pxf => {
       out => 't/fixtures/openehr/out/pxf/2.0.0/pxf.json'
    }
);

for my $method ( sort keys %cases ) {
    ok( validate_pxf( $cases{$method}{out} ), qq(protobuff -> $method) );
}

use Inline Python => <<'END_OF_PYTHON_CODE';

from google.protobuf.json_format import Parse
from phenopackets import Phenopacket
import json
#from pprint import pprint
#import sys
#print(sys.path)

def validate_pxf(input_file):

    # Opening JSON file
    f = open(input_file)

    # returns JSON object as 
    # a dictionary
    data = json.load(f)
    if isinstance(data, dict):
        data = [data]

    # Iterating through the json list
    for i, row in enumerate(data):
    #    print('Row %4d:' % i)
    #    pprint(row)
        phenopacket = Parse(message=Phenopacket(), text=json.dumps(row))

    # Closing file
    f.close()

    # Parsing phenopackets from json
    #with open('pxf.json', 'r') as jsfile:
    #    phenopacket = Parse(message=Phenopacket(), text=jsfile.read())

    # Return 1 for Perl
    return 1

END_OF_PYTHON_CODE
