# No specific version needed

# bin and lib
requires 'JSON::XS';
requires 'YAML::XS';
requires 'YAML::PP', 'v0.38.0';
requires 'Path::Tiny';
requires 'Term::ANSIColor';
requires 'Text::CSV_XS';
requires 'Text::Similarity';
requires 'Text::Levenshtein::XS';
requires 'Sort::Naturally';
requires 'DBI';
requires 'Moo';
requires 'DBD::SQLite';
requires 'Mojolicious::Lite';
requires 'XML::Fast';
requires 'JSON::Validator';
requires 'IO::Socket::SSL';
requires 'Types::Standard';
requires 'File::ShareDir::ProjectDistDir';
requires 'Hash::Fold';
requires 'Devel::Size';
requires 'DateTime::Format::ISO8601';
# Older readers can carry bytes from a skipped ZIP entry into the next table.
requires 'IO::Uncompress::Unzip', '2.103';
requires 'Excel::Writer::XLSX', '>= 1.12';

# t
requires 'Test::Deep';
requires 'Test::Exception';
requires 'Test::Warn';
#requires 'Inline::Python';      # for t/protobuff.t (only local dev)

# api
requires 'Mojolicious::Plugin::OpenAPI';
#requires 'Future::AsyncAwait';  # for async/wait     
