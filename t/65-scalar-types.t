#!/usr/bin/env perl
use strict;
use warnings;

use lib 't/lib';
use Test::More;
use Test::ConvertPheno qw(build_convert load_json_file test_ohdsi_db_dir);
use File::Temp qw(tempdir);
use IO::Compress::Gzip qw(gzip);
use JSON::XS qw(encode_json);
use Path::Tiny;
use Text::CSV_XS qw(csv);
use Convert::Pheno::CDISC::ODM::Record;
use Convert::Pheno::IO::CSVHandler qw(read_csv read_sqldump);
use Convert::Pheno::IO::FileIO qw(read_yaml);

my $dir = tempdir( CLEANUP => 1 );

# is_deeply alone cannot distinguish the JSON number 4 from the string "4".
subtest 'YAML types survive JSON encoding' => sub {
    my $yaml = qq{- ["000123", '0', "1.25", 0, 4, 1.25, true, false, null]\n};
    my $file = "$dir/data.yaml";
    path($file)->spew_raw($yaml);
    gzip \$yaml => "$file.gz" or die $IO::Compress::Gzip::GzipError;
    for my $input ( $file, "$file.gz" ) {
        is( encode_json( read_yaml($input) ), '[["000123","0","1.25",0,4,1.25,true,false,null]]',
            "quoted strings, numbers, booleans and null in $input" );
    }
};

subtest 'OMOP text columns are not numbers' => sub {
    my @headers = qw(measurement_id person_id measurement_source_value value_source_value value_as_number);
    my @values  = ( '12', '34', '000123', '1.20', '0,25' );
    my $file    = "$dir/MEASUREMENT.csv";
    csv( in => [ \@headers, \@values ], out => $file, sep_char => ';' );
    my $rows = read_csv( { in => $file, sep => ';', omop => 1 } );
    my $sql = "$dir/input.sql";
    path($sql)->spew_raw( 'COPY public.measurement (' . join( ', ', @headers )
        . ") FROM stdin;\n" . join( "\t", @values ) . "\n\\.\n" );
    my ($tables) = read_sqldump( { in => $sql, self => { omop_tables => ['MEASUREMENT'] } } );
    for my $row ( $rows->[0], $tables->{MEASUREMENT}[0] ) {
        is( encode_json( [ @{$row}{@headers} ] ), '[12,34,"000123","1.20",0.25]',
            'interpret the field type, not the spelling of the value' );
    }
};

subtest 'in-memory measurements retain their source type' => sub {
    for my $report ( 0, 1 ) {
        my $data = load_json_file('t/fixtures/http-omop-request.json')->{input}{data};
        my $row = $data->{MEASUREMENT}[0];
        $data->{MEASUREMENT} = [ map { +{ %$row, value_as_number => $_ } } ( 4, '0', '1.50' ) ];
        my $converter = build_convert(
            method => 'omop2bff', in_textfile => 0, data => $data, collect_report => $report,
        );
        my $measurements = $converter->omop2bff->[0]{measurements};
        is( encode_json( [ map { $_->{measurementValue}{value} } @$measurements ] ),
            '[4,0,1.5]', "numeric BFF quantities, report=$report" );
        is( encode_json( [ map { $_->{_info}{MEASUREMENT}{OMOP_columns}{value_as_number} } @$measurements ] ),
            '[4,"0","1.50"]', "unchanged source values, report=$report" );
        is( encode_json( [ map { $_->{value_as_number} } @{$data->{MEASUREMENT}} ] ),
            '[4,"0","1.50"]', "unchanged caller data, report=$report" );
    }
};

subtest 'REDCap ODM identifiers and tabular quantities' => sub {
    my $record = Convert::Pheno::CDISC::ODM::Record->new( {
        record_profile => 'redcap',
        groups => [ { items => [ { itemOID => 'patient', value => '000123' } ] } ],
    } );
    is( $record->value('patient'), '000123', 'ODM keeps raw REDCap identifiers' );
    my $base = 't/fixtures/csv/in';
    my ( $header, $row ) = @{ csv( in => "$base/csv_data.csv" ) };
    my $file = "$dir/values.csv";
    my $convert = sub {
        csv( in => [ $header, $row ], out => $file );
        return build_convert( method => 'csv2bff', in_file => $file, sep => ',',
            mapping_file => "$base/csv_mapping.yaml", collect_report => 1 )->csv2bff->[0];
    };
    @{$row}[ 2, 9, 14 ] = ( '0002', '0,25', '0,50' );
    my $person = $convert->();
    my $measure = $person->{measurements}[0];
    is( $measure->{_visit}{id}, '0002', 'source visit ID is opaque' );
    is( encode_json( [ $measure->{measurementValue}{value},
        $person->{treatments}[0]{doseIntervals}[0]{quantity}{value} ] ), '[0.25,0.5]',
        'decimal comma works for measurements and doses' );
    for my $invalid (qw(NaN Inf 1e999)) {
        $row->[9] = $invalid;
        eval { $convert->() };
        like( $@, qr/finite.*Hemoglobin/i, 'reject non-finite quantities with column context' );
    }
};

subtest 'surrogates never reuse a numeric person or visit ID' => sub {
    my @ids = qw(001 1 SUBJ-A 1.5 2e3 2000 0 2147483648);
    my $data = [ map { +{
        id => $_, sex => { id => 'NCIT:C16576', label => 'Female' },
        diseases => [ { diseaseCode => { id => 'LOCAL:1', label => 'Example' },
            _visit => { occurrence_id => $_ } } ],
    } } @ids ];
    my $converter = build_convert(
        method => 'bff2omop', in_textfile => 0, data => $data,
        ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(), collect_report => 1,
    );
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $tables = $converter->bff2omop;
    is( scalar @warnings, 1, 'one ID warning for the whole conversion' );
    like( $warnings[0], qr/person_id values assigned: 5\b.*PERSON\.person_source_value/,
        'counts new person keys, not visit keys or reserved numbers' );
    unlike( $warnings[0], qr/SUBJ-A|2147483648/, 'no source IDs in warnings' );
    my ($check) = grep { $_->{target} eq 'PERSON.person_id' }
        @{ $converter->conversion_report->{stages}[0]{checks} };
    is( $check->{count}, 5, 'report counts the same assignments as the warning' );
    is( $check->{status}, 'transformed', 'a new key is not a lost record' );
    is( encode_json( [ map { $_->{person_source_value} } @{$tables->{PERSON}} ] ),
        encode_json(\@ids), 'original person IDs retained as text' );
    my @people = map { $_->{person_id} } @{$tables->{PERSON}};
    my @events = @{$tables->{CONDITION_OCCURRENCE}};
    is( encode_json( [ map { $_->{person_id} } @events ] ), encode_json(\@people),
        'events refer to the assigned person' );
    for my $keys ( \@people, [ map { $_->{visit_occurrence_id} } @events ] ) {
        my %distinct = map { $_ => 1 } @$keys;
        is( scalar keys %distinct, scalar @ids, 'distinct keys' );
        is( encode_json( [ @{$keys}[ 1, 5, 6 ] ] ), '[1,2000,0]', 'canonical integers stay numeric' );
        ok( !(grep { !/^\d+$/ || $_ > 2147483647 } @$keys), 'keys fit OMOP integers' );
    }
};

subtest 'OMOP event IDs belong to one export, not the Perl process' => sub {
    my $data = [ map { +{
        id => "$_", sex => {id => 'NCIT:C16576', label => 'Female'},
        diseases => [{diseaseCode => {label => 'Asthma'}}],
        exposures => [{exposureCode => {label => 'Smoking'}}],
        phenotypicFeatures => [{featureType => {label => 'Cough'}}],
        interventionsOrProcedures => [{procedureCode => {label => 'Biopsy'}}],
        measurements => [{assayCode => {label => 'Weight'}, measurementValue => {value => 65, unit => {label => 'kg'}}}],
        treatments => [{treatmentCode => {label => 'Aspirin'}}],
    } } (10, 20) ];
    my $converter = build_convert(
        method => 'bff2omop', in_textfile => 0, data => $data,
        ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
    );
    for my $run (1, 2) {
        my $tables = $converter->bff2omop;
        for my $table (qw(CONDITION_OCCURRENCE OBSERVATION PROCEDURE_OCCURRENCE MEASUREMENT DRUG_EXPOSURE)) {
            my $key = lc($table) . '_id';
            # Exposures and features share the OBSERVATION table.
            my $expected = $table eq 'OBSERVATION' ? '[1,2,3,4]' : '[1,2]';
            is(encode_json([map { $_->{$key} } @{$tables->{$table}}]), $expected,
                "run $run: $key is numeric and unique across people");
        }
    }
};

subtest 'one summary per run even without a conversion report' => sub {
    my $data = [ map { +{ id => $_, sex => { id => 'NCIT:C16576', label => 'Female' } } }
        qw(SUBJ-A SUBJ-B SUBJ-A) ];
    my $converter = build_convert(
        method => 'bff2omop', in_textfile => 0, data => $data,
        ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
    );
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for ( 1 .. 2 ) {
        my $tables = $converter->bff2omop;
        is( encode_json( [ map { $_->{person_id} } @{$tables->{PERSON}} ] ),
            '[1,2,1]', 'identical source IDs reuse the assigned key' );
        is( scalar @warnings, 1, 'one warning, including on a repeat run' );
        like( shift @warnings, qr/person_id values assigned: 2\b/, 'counts distinct assignments' );
    }
    my $numeric = build_convert(
        method => 'bff2omop', in_file => 't/fixtures/bff/2.0.0/in/roundtrip/individuals.json',
        ohdsi_db => 1, path_to_ohdsi_db => test_ohdsi_db_dir(),
    );
    $numeric->bff2omop;
    is_deeply( \@warnings, [], 'no warning when all IDs are reusable integers' );
};

done_testing();
