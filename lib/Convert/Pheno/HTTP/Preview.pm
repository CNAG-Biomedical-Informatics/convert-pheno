package Convert::Pheno::HTTP::Preview;

use strict;
use warnings;
use Encode qw(decode FB_DEFAULT);
use Exporter 'import';
use IO::Uncompress::Gunzip ();
use JSON::XS;
use Scalar::Util qw(refaddr);
use Text::CSV_XS;
use Convert::Pheno::HTTP::Service qw(execute_files);
use Convert::Pheno::IO::CSVHandler ();

our @EXPORT_OK = qw(file_preview mapping_preview);
my $JSON = JSON::XS->new->utf8;

# Keep the limit on the bytes after decompression. Reading one extra byte
# distinguishes a complete file from a partial sample without a second pass.
sub _file_prefix {
    my ($file, $limit) = @_;
    my $fh;
    if ($file =~ /\.gz\z/i) {
        $fh = IO::Uncompress::Gunzip->new("$file", MultiStream => 1, Transparent => 0)
          or die "Cannot open compressed preview\n";
    } else {
        open $fh, '<:raw', $file or die "Cannot read selected file\n";
    }
    my $bytes = '';
    while (length($bytes) <= $limit) {
        my $read = read($fh, my $chunk, $limit + 1 - length($bytes));
        die "Cannot read file preview\n" unless defined($read) && $read >= 0;
        last unless $read;
        $bytes .= $chunk;
    }
    close $fh;
    my $truncated = length($bytes) > $limit;
    chop $bytes if $truncated;
    return ($bytes, $truncated);
}

sub file_preview {
    my ($file, $kind) = @_;
    my ($bytes, $truncated) = _file_prefix($file, 262144);
    my $data;
    if (defined $kind && ($kind eq 'json' || $kind eq 'jsonld')) {
        $data = eval { $JSON->decode($bytes) } unless $truncated;
        if (!defined($data) && ($truncated || $bytes =~ /\}\s*\n\s*\{/)) {
            # Arrays and streamed JSON may end partway through a record.
            # Only expose complete objects; never repair or guess missing text.
            my $rest = $bytes;
            my $array = $rest =~ s/\A\s*\[//;
            my @sample;
            while (@sample < 100 && $rest =~ /\A\s*\{/) {
                my ($record, $used) = eval { $JSON->decode_prefix($rest) };
                last unless ref($record) eq 'HASH' && $used;
                push @sample, $record;
                substr($rest, 0, $used, '');
                last if $array ? $rest !~ s/\A\s*,// : $rest !~ s/\A\s*\n//;
            }
            $data = \@sample if @sample;
        }
    }
    return {text => decode('UTF-8',$bytes,FB_DEFAULT), (defined($data) ? (data => $data) : ()),
        truncated => $truncated ? JSON::XS::true : JSON::XS::false, (defined($kind) ? (kind => $kind) : ())};
}

# Preserve the original bytes, including quoted delimiters, newlines and
# leading zeroes. A byte-limited prefix can end in the middle of a CSV row.
sub _sample {
    my ($input, $separator) = @_;
    my ($bytes, $partial) = _file_prefix($input, 262144);
    my $csv = Text::CSV_XS->new({binary=>1, sep_char=>$separator, auto_diag=>0})
      or die "Check the CSV separator in Advanced options.\n";
    open my $fh, '<:raw', \$bytes or die "Cannot open the sample\n";
    my $header = $csv->getline($fh);
    die "Cannot read the input header. Check the column separator.\n"
      unless $header && @$header;
    my ($count, $end) = (0, 0);
    while ($count < 5) {
        my $row = $csv->getline($fh);
        my $position = tell $fh;
        last if $partial && $position >= length($bytes) && (!$row || $bytes !~ /\n\z/);
        unless ($row) {
            # eof is also true if a quoted field reaches EOF without closing.
            my ($code) = $csv->error_diag;
            die "A sample row could not be read. Check the CSV quoting.\n" unless $csv->eof && $code == 2012;
            last;
        }
        die "A sample row has a different number of columns from the header.\n" if @$row != @$header;
        $end = $position;
        $count++;
    }
    close $fh;
    die "No complete input rows in the first 256 KiB. Check the original file.\n" unless $count;
    return (substr($bytes, 0, $end), $count);
}

sub mapping_preview {
    my ($request, $dir) = @_;
    my $profile = $request->{profile};
    my $source = $request->{source};
    my %options = %{$request->{options} || {}};
    die "Choose a single separator character.\n"
      if exists($options{separator}) && (!defined($options{separator}) || ref($options{separator}) || length($options{separator}) != 1);
    my ($separator) = Convert::Pheno::IO::CSVHandler::define_separator($source, $options{separator});
    die "The source file has changed. Select it again.\n" if !-f $source || -l $source;
    my ($bytes, $count) = _sample($source, $separator);
    my $input = $dir->child('sample.csv');
    my $mapping = $dir->child('mapping.yaml');
    $input->spew_raw($bytes);
    $mapping->spew_utf8($request->{text});
    my %files = (
        source => [{filename => 'sample.csv', path=>"$input"}],
        mapping => [{filename => 'mapping.yaml', path=>"$mapping"}],
    );
    if ($profile eq 'redcap') {
        my $file = $request->{dictionary};
        die "Select the REDCap dictionary again.\n" if !-f $file || -l $file;
        my ($data, $partial) = _file_prefix($file, 8 * 1024 * 1024);
        die "The dictionary exceeds the 8 MiB sample limit. Use a full conversion.\n" if $partial;
        my $dictionary = $dir->child('dictionary.csv');
        $dictionary->spew_raw($data);
        $files{dictionary} = [{filename=>'dictionary.csv', path=>"$dictionary"}];
    }
    my $out = $dir->child('outputs');
    $out->mkpath({mode=>0700});
    # Mapping targets Beacon individuals, even on routes that subsequently
    # produce PXF or OMOP. Reuse normal validation, conversion and audit logic.
    my @rows;
    my $delivery = {directory=>"$out", workspace=>"$out", native=>1};
    $delivery->{preview_rows} = \@rows if $request->{reportExamples};
    my $result = execute_files($profile.'2bff',
        {options=>{%options, separator=>$separator, term_audit=>'tsv'}, output=>{entities=>['individuals']}},
        \%files, $delivery);
    my $records = file_preview($out->child('individuals.json'), 'json');
    return {
        inputRows => $count,
        ($request->{reportExamples} ? (rowPreviews => _row_previews(\@rows)) : ()),
        individuals => $records->{data} || [],
        truncated => $records->{truncated},
        audit => $result->{meta}{terminologyAudit},
        warnings => $result->{warnings},
    };
}

sub _row_previews {
    my ($rows) = @_;
    my $next = 0;
    my @previews;
    for my $item (@$rows) {
        my $stage = $item->{report}->summary;
        my $examples = $item->{examples};
        my @checks;
        for my $check (@{$stage->{checks}}) {
            last if @checks >= 200;
            my $example = $examples->{refaddr($check)};
            push @checks, { %$check, ($example ? (example => $example) : ()) };
        }
        my @skips = grep { $_->{excluded} || $_->{skipped} } @{$stage->{records}};
        my $partial = @checks < @{$stage->{checks}} || @skips > 200;
        splice @skips, 200 if @skips > 200;
        push @previews, {
            row => $item->{row}, checks => \@checks, omissions => \@skips,
            ($item->{written} ? (individualIndex => $next++) : ()),
            truncated => $partial ? JSON::XS::true : JSON::XS::false,
        };
    }
    return \@previews;
}

1;
