use strict;
use warnings;
use Test::More;
use Test::Exception;
use File::Temp qw(tempdir);
use IO::Compress::Gzip qw(gzip $GzipError);
use IO::Compress::Zip qw($ZipError);
use Path::Tiny qw(path);
use Convert::Pheno::Source::TablePackage qw(load_table_package normalize_table_name);

my $dir = path(tempdir(CLEANUP => 1));

subtest 'table aliases depend on the input format' => sub {
    is( normalize_table_name('pcornet_lab-result.tsv.gz', 'pcornet'), 'LAB_RESULT_CM', 'PCORnet' );
    is( normalize_table_name('SCDM-lab_result_cm.csv', 'sentinel'), 'LAB_RESULT', 'Sentinel' );
    is( normalize_table_name('patient.txt', 'i2b2'), 'PATIENT_DIMENSION', 'i2b2' );
    is( normalize_table_name('patient.txt'), 'PATIENT', 'no alias without a profile' );
    my $pkg = load_table_package({data => {tables => {patient => [{'Patient num' => ' 001 '}]}}}, 'i2b2');
    is_deeply( $pkg->{tables}, {PATIENT_DIMENSION => [{PATIENT_NUM => '001'}]}, 'nested memory table' );
    is_deeply( $pkg->{sources}{PATIENT_DIMENSION}, ['memory:patient'], 'source uses the supplied name' );
};

subtest 'ambiguous or malformed memory tables' => sub {
    for my $bad (
        [[], qr/object keyed by table/],
        [{patient => [], patient_dimension => []}, qr/more than once/],
        [{patient => {}}, qr/array of row objects/],
        [{patient => ['not a row']}, qr/only row objects/],
        [{patient => [{age => [1]}]}, qr/column <AGE> must contain scalar/],
        [{patient => [{age => 5, AGE => 6}]}, qr/duplicate normalized column <AGE>/],
    ) {
        throws_ok { load_table_package({data => $bad->[0]}, 'i2b2') } $bad->[1];
    }
};

subtest 'mixed formats can contribute to one table but must agree on headers' => sub {
    my $plain = $dir->child('patient.csv');
    my $gz = $dir->child('patient_dimension.tsv.gz');
    $plain->spew_utf8("\x{FEFF}patient num;name\r\n001;\"A; B\"\r\n");
    gzip \"patient_num\tname\n002\tC\n" => "$gz" or die $GzipError;
    my $pkg = load_table_package({in_files => ["$plain", "$gz"]}, 'i2b2');
    is_deeply( $pkg->{tables}{PATIENT_DIMENSION},
        [{PATIENT_NUM => '001', NAME => 'A; B'}, {PATIENT_NUM => '002', NAME => 'C'}],
        'handles BOM, quoting, delimiters and gzip without coercing identifiers' );
    is( scalar @{$pkg->{sources}{PATIENT_DIMENSION}}, 2, 'both filenames reported' );
    $plain->spew_utf8("name|patient num\nX|001\n");
    throws_ok { load_table_package({in_file => "$dir"}, 'i2b2') } qr/inconsistent headers/;
};

subtest 'invalid file inputs fail before conversion' => sub {
    my $empty = $dir->child('empty');
    $empty->mkpath;
    my $readme = $empty->child('README.md');
    $readme->spew_raw("Study\n");
    throws_ok { load_table_package({}) } qr/profile is required/;
    throws_ok { load_table_package({}, 'i2b2') } qr/requires table files/;
    for my $bad (undef, '', []) {
        throws_ok { load_table_package({in_files => [$bad]}, 'i2b2') } qr/input path is missing/;
    }
    throws_ok { load_table_package({in_file => "$empty"}, 'i2b2') } qr/does not contain any CSV/;
    throws_ok { load_table_package({in_file => "$readme"}, 'i2b2') } qr/must be a CSV/;
    my $file = $dir->child('demographic.csv');
    for my $bad (
        ["", qr/no header row/], ["PATID,,SEX\n", qr/empty column/],
        ["PATID,Sex,SEX\n", qr/duplicate normalized column/],
        ["PATID,NAME\n1,\xff\n", qr/not valid UTF-8/],
    ) {
        $file->spew_raw($bad->[0]);
        throws_ok { load_table_package({in_file => "$file"}, 'sentinel') } $bad->[1];
    }
};

subtest 'Unicode text survives plain files and gzip members inside a ZIP' => sub {
    my $file = $dir->child('lab_result.csv');
    my $name = "\x{3b2}-hCG, s\x{e9}rum";
    $file->spew_utf8("PATID,LAB_NAME\n001,\"$name\"\n");
    my $bytes = $file->slurp_raw;
    gzip \$bytes => \my $compressed or die $GzipError;
    my $archive = $dir->child('study.zip');
    my $zip = IO::Compress::Zip->new("$archive", Name => 'export/README.md') or die $ZipError;
    $zip->print('Study');
    $zip->newStream(Name => 'export/lab_result.csv.gz') or die $ZipError;
    $zip->print($compressed);
    $zip->close or die $ZipError;
    for my $input ($file, $archive) {
        my $pkg = load_table_package({in_file => "$input"}, 'sentinel');
        is( $pkg->{tables}{LAB_RESULT}[0]{LAB_NAME}, $name, 'preserves non-ASCII assay name' );
    }
};

done_testing;
