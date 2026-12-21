use strict;
use warnings;
use File::Temp qw(tempdir);
use Test::More;

my $generator = 'scripts/generate-redcap-examples.pl';
plan skip_all => 'Fixture generator requires a source checkout' unless -f $generator;
my $dir = tempdir(CLEANUP => 1);
is(system($^X, $generator, $dir), 0, 'regenerate both examples from the dictionary')
    or BAIL_OUT('Cannot generate the synthetic examples');

sub contents {
    open my $fh, '<:raw', shift or die $!;
    local $/;
    my $text = <$fh>;
    $text =~ s/\r\n/\n/g;
    return $text;
}

# Report only the filename on mismatch, never a diff of potentially real data.
for my $file (qw(fixtures/redcap/in/redcap_data.csv fixtures/cdisc-odm/1.3/in/cdisc_odm_data.xml)) {
    my ($name) = $file =~ m{([^/]+)$};
    ok(contents("t/$file") eq contents("$dir/$name"), "$name matches the synthetic generator");
}
done_testing;
