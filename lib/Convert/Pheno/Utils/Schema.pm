package Convert::Pheno::Utils::Schema;

use strict;
use warnings;
use autodie;
use feature qw(say);
use Moo;
use File::ShareDir::ProjectDistDir qw(dist_dir);
use File::Spec::Functions qw(catfile);
use Term::ANSIColor qw(:constants);
use Convert::Pheno::IO::FileIO;

# Declate attribute classes
has data => (
    is       => 'ro',
    required => 1
);
has debug => (
    is       => 'ro',
    required => 1
);
has schema_file => (
    is       => 'ro',
    required => 1
);

# The BUILD method is called after an object is created
sub BUILD {
    my $self = shift;
    $self->{schema} =
      io_yaml_or_json( { filepath => $self->{schema_file}, mode => 'read' } )
      ;    # setter
}

#########################
#########################
#  SCHEMA VALIDATION    #
#########################
#########################

sub json_validate {
    require JSON::Validator;
    my $self   = shift;
    my $data   = $self->{data};
    my $schema = $self->{schema};
    my $debug  = $self->{debug};

    # DEBUG => we self-validate the schema
    self_validate($schema) if $debug;

    # Create object and load schema
    my $jv = JSON::Validator->new;

    # Load schema in object
    $jv->schema($schema);

    # Validate data
    my @errors = $jv->validate($data);

    # Show error if any
    say_errors( \@errors ) and die if @errors;
    return 1;
}

sub self_validate {
    require JSON::Validator::Schema;
    my $validator = JSON::Validator::Schema->new(shift);
    my $draft = 'https://json-schema.org/draft/2020-12/schema';
    if ($validator->specification eq $draft) {
        # JSON::Validator would otherwise fetch the meta-schema and its vocabularies.
        my $share = $ENV{CONVERT_PHENO_SHARE_DIR} || dist_dir('Convert-Pheno');
        my $file = catfile($share, 'schema', 'json-schema', 'draft-2020-12.json');
        $validator->store->add($draft, read_json($file));
    }
    die "The schema does not follow JSON Schema specification\nSee $draft\n"
      if $validator->is_invalid;
}

sub say_errors {
    my $errors = shift;
    if ( @{$errors} ) {
        say BOLD RED( join "\n", @{$errors} ), RESET;
    }

    #else {
    #    say BOLD GREEN 'Hurray! No errors found', RESET;
    #}
    return 1;
}
1;
