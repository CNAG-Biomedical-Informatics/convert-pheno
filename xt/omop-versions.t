use strict;
use warnings;
use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Convert::Pheno::Operations qw(version_option);
use Convert::Pheno::OMOP::Definitions qw(omop_headers_for);
use Test::ConvertPheno qw(cli_script_path run_command_capture test_ohdsi_db_dir);

my $ddl_dir = $ENV{OMOP_DDL_DIR}
    or plan skip_all => 'Set OMOP_DDL_DIR to the directory of versioned PostgreSQL DDL files';
require OMOP::CSV::Validator;
my $validator = OMOP::CSV::Validator->new;

# Exercise the new columns with real exported rows, not just stored headers.
my $tmp = path(tempdir(CLEANUP => 1));
my $people = $tmp->child('individuals.json');
for my $args (
    ['-iomop', 't/fixtures/omop/5.5/in', '-obff', "$people"],
    ['-ibff', "$people", '-oomop', '--out-dir', "$tmp", '--output-version', '5.5',
        '--ohdsi-db', '--path-to-ohdsi-db', test_ohdsi_db_dir()],
) {
    my ($exit, undef, $error) = run_command_capture(command => [
        $^X, '-Ilib', cli_script_path(), @$args, '--test',
    ]);
    is($exit, 0, "OMOP 5.5 round trip: $args->[0]") or diag $error;
}

for my $version (@{version_option('omop', 'output_version')->{values}}) {
    subtest "OMOP $version" => sub {
        my $file = path($ddl_dir, 'OMOPCDM_postgresql_' . $version . '_ddl.sql');
        ok(-f $file, "found $file") or return;
        my $ddl = $file->slurp_utf8;
        my $schemas = $validator->load_schemas_from_ddl($ddl);
        my $headers = omop_headers_for($version);
        for my $table (sort keys %$headers) {
            is_deeply($headers->{$table}, $validator->load_column_order_from_ddl($ddl, $table),
                "$table columns match the DDL in order");
        }
        my @files = map { path($_) } glob "t/fixtures/{*,*/*}/out/omop/$version/*.csv";
        if ($version eq '5.4') {
            push @files, map { path($_) } glob 't/fixtures/omop/5.4/in/linked_visits/*.csv';
        }
        if ($version eq '5.5') {
            push @files, map { path($_) } glob 't/fixtures/omop/5.5/in/*.csv';
            push @files, map { $tmp->child("$_.csv") } qw(PERSON OBSERVATION MEASUREMENT);
        }
        ok(@files > 0, 'found OMOP tables');
        for my $csv (sort @files) {
            my $table = lc $csv->basename('.csv');
            $table =~ s/^(?:csv|eunomia)_//;
            my $schema = $schemas->{$table};
            ok($schema, "found the $table schema") or next;
            is_deeply($validator->validate_csv_file("$csv", $schema, ';'), [], "$csv validates");
        }
    };
}
done_testing();
