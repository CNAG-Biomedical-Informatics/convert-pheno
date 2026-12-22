#!/usr/bin/env perl

# mrueda : Oct-18-22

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

# A source format may have its own version directory before out/.
my @files = glob 't/fixtures/{*,*/*}/out/pxf/2.0.0/*.json';
ok(@files > 0, 'found Phenopackets 2.0.0 output fixtures');
for my $file (sort @files) {
    ok( eval { validate_pxf($file) }, "Phenopackets v2 protobuf: $file" ) or diag $@;
}
done_testing();

use Inline Python => <<'END_OF_PYTHON_CODE';

from google.protobuf.json_format import Parse
from phenopackets import Phenopacket
import json

def validate_pxf(input_file):
    with open(input_file, encoding='utf-8') as f:
        data = json.load(f)
    if isinstance(data, dict):
        data = [data]
    for row in data:
        Parse(message=Phenopacket(), text=json.dumps(row))
    return 1

END_OF_PYTHON_CODE
