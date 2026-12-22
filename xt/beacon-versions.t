use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use IO::Uncompress::Gunzip qw(gunzip $GunzipError);
use Path::Tiny qw(path);
use Convert::Pheno::BFF::Schema qw(beacon_versions);
use Test::ConvertPheno qw(load_data_file write_json_file run_command_capture);

my $tools = $ENV{BFF_TOOLS};
($tools) = grep { -f $_ && -x _ } map { File::Spec->catfile($_, 'bff-tools') } File::Spec->path
    unless $tools;
plan skip_all => 'Set BFF_TOOLS to the version-aware bff-tools executable' unless $tools;

# These are validation failures, not valid examples. Compare the number and
# kind of issues at each field, so a new oneOf error is not silently ignored.
my $ibd = { 'diseases.ageOfOnset' => 36, 'interventionsOrProcedures.ageAtProcedure' => 19 };
my $sdtm = { 'measures.measurementValue' => 1,
    'phenotypicFeatures.onset' => 2, 'phenotypicFeatures.resolution' => 2 };
my $pxf = {
    'diseases.ageOfOnset' => 6, 'interventionsOrProcedures.ageAtProcedure' => 4,
    'measures.observationMoment' => 15, 'phenotypicFeatures.onset' => 64,
    'diseases.ageOfOnset timestamp' => 1, 'measures.observationMoment timestamp' => 1,
    'phenotypicFeatures.onset timestamp' => 5,
};
my %legacy = (
    'bff/2.0.0/in/roundtrip/individuals.json' => { 'diseases.ageOfOnset' => 8,
        'interventionsOrProcedures.ageAtProcedure' => 8, 'phenotypicFeatures.onset' => 1 },
    'cdisc-odm/1.3/out/bff/2.0.0/individuals.json' => $ibd,
    'redcap/out/bff/2.0.0/individuals.json' => $ibd,
    'csv/out/bff/2.0.0/individuals.json' => { 'diseases.ageOfOnset' => 60 },
    'dataset-json/1.1/out/bff/2.0.0/individuals.json' => $sdtm,
    'dataset-json/1.1/out/bff/2.0.0/terminology/individuals.json' => $sdtm,
    'dataset-xml/1.0/out/bff/2.0.0/individuals.json' => { 'measures.measurementValue' => 1 },
    'fhir/r4/out/bff/2.0.0/individuals.json' => { 'diseases.ageOfOnset' => 1,
        'measures.measurementValue' => 1, 'phenotypicFeatures.onset' => 1 },
    'omop/5.4/out/bff/2.0.0/individuals.json' => {
        'diseases.ageOfOnset' => 492, 'interventionsOrProcedures.ageAtProcedure' => 433,
        'measures.observationMoment' => 104, 'measures.procedure.ageAtProcedure' => 104,
        'phenotypicFeatures.onset' => 79 },
    'pxf/2.0.0/out/bff/2.0.0/biosamples.json' => {
        'measurements.observationMoment' => 1, 'obtentionProcedure.ageAtProcedure' => 2 },
    'pxf/2.0.0/out/bff/2.0.0/individuals.json' => $pxf,
    'pxf/2.0.0/out/bff/2.0.0/individuals.yaml' => $pxf,
);

my $tmp = path(tempdir(CLEANUP => 1));
sub collection_file {
    my ($file) = @_;
    return $file if $file->basename =~ /^(individuals|biosamples|datasets|cohorts)\.json$/;
    # Named variants, YAML and compressed streams are all individual records.
    # bff-tools requires a collection filename and one JSON array.
    my $target = $tmp->child('individuals.json');
    if ($file =~ /\.gz$/) {
        gunzip "$file" => \my $stream or die $GunzipError;
        $target->spew_raw('[', join(',', split /\n/, $stream), ']');
    }
    elsif ($file =~ /\.yaml$/) {
        write_json_file("$target", load_data_file("$file"));
    }
    else {
        $file->copy($target);
    }
    return $target;
}

my $root = path('t/fixtures');
my $files = $root->iterator({recurse => 1});
my (%checked, %findings);
while (my $file = $files->()) {
    my $name = $file->relative($root)->stringify;
    next unless $name =~ m{(?:^bff/([^/]+)/in/(?:.*/)?[^/]+\.json|/out/bff/([^/]+)/.*\.(?:json(?:\.gz)?|yaml))$};
    my $version = $1 // $2;
    my $input = collection_file($file);
    my ($exit, $out, $err) = run_command_capture(command => [
        $tools, 'validate', '--schema-version', $version, '--check-schema',
        '--no-color', '--no-emoji', '-i', "$input",
    ]);
    if (exists $legacy{$name}) {
        my %issues;
        while ($out =~ /^  row \d+: ([^:\r\n]+): (.*)$/mg) {
            my ($field, $message) = ($1, $2);
            $field =~ s/\.\d+(?=\.)//g;
            if ($message =~ / is valid under each of /) {
                ++$issues{$field};
            } elsif ($message =~ /^'\d{4}-\d\d-\d\dT[^']+' is not of type 'object'/) {
                ++$issues{"$field timestamp"};
            } else {
                fail("$name: $field: " . substr($message, 0, 180));
            }
        }
        is($exit, 1, "$name: legacy schema rejected the file") or diag $err;
        $findings{$name} = \%issues;
    } else {
        ok($exit == 0 && $out =~ /^Validation passed;/m, "$name validates")
            or diag substr("$err$out", 0, 1000);
    }
    ++$checked{$version}{$input->basename};
}
is_deeply(\%findings, \%legacy, 'Beacon 2.0.0: only the documented historical findings');
for my $version (beacon_versions()) {
    is_deeply([sort keys %{$checked{$version} // {}}],
        [qw(biosamples.json cohorts.json datasets.json individuals.json)],
        "checked all four Beacon $version collections");
}
diag scalar(keys %findings) . ' Beacon 2.0.0 files have known validation failures (not schema passes).';
done_testing();
