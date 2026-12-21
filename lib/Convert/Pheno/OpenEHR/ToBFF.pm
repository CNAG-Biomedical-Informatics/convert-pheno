package Convert::Pheno::OpenEHR::ToBFF;

use strict;
use warnings;
use autodie;

use Exporter 'import';
use JSON::PP ();

use Convert::Pheno::Context;
use Convert::Pheno::Model::Bundle;
use Convert::Pheno::Utils::Default qw(get_defaults);

our @EXPORT_OK = qw(
  do_openehr2bff
  run_openehr_to_bundle
  extract_openehr_compositions
  resolve_openehr_embedded_patient_id
  resolve_openehr_patient_id
);
my $DEFAULT = get_defaults();

sub do_openehr2bff {
    my ( $self, $data ) = @_;
    my $bundle = run_openehr_to_bundle( $self, $data, $self->{conversion_context} );
    return $bundle->primary_entity('individuals');
}

sub run_openehr_to_bundle {
    my ( $self, $data, $context ) = @_;

    $context ||= Convert::Pheno::Context->from_self(
        $self,
        {
            source_format => 'openehr',
            target_format => 'beacon',
            entities      => $self->{entities} || ['individuals'],
        }
    );

    my $bundle = Convert::Pheno::Model::Bundle->new(
        {
            context  => $context,
            entities => $context->entities,
        }
    );

    my $compositions = extract_openehr_compositions($data);
    _validate_compositions($compositions);

    my $id     = resolve_openehr_patient_id( $self, $data, $compositions );
    my $report = $self->{_report} && $self->{_report}->for_entity('individuals');
    my $sex    = _resolve_sex($compositions, $report);
    my $mapped = _map_first_class_arrays( $compositions, $report, $self->{source_info} // 1 );

    die "The input <openEHR> data could not be resolved to a patient id; please provide one composition set with a stable patient identifier in the payload or envelope\n"
      unless defined $id && length $id;
    die "The input <openEHR> data could not be resolved to <sex>; please include a demographic composition carrying administrative gender\n"
      unless defined $sex;

    my $individual = {
        id  => $id,
        sex => $sex,
    };
    if ($report) {
        $report->records( 'COMPOSITION', 'individuals', scalar @$compositions, 1,
            note => 'Compositions grouped by patient' );
        $report->copied( 'Patient identifier', 'id', $id, $individual->{id} );
    }

    if ( $self->{source_info} // 1 ) {
        $individual->{info}{openehr}{compositions} = $compositions;
    }
    else {
        _remove_source_info($mapped);
    }

    for my $field ( qw(diseases measurements phenotypicFeatures interventionsOrProcedures treatments) ) {
        next unless exists $mapped->{$field} && @{ $mapped->{$field} };
        $individual->{$field} = $mapped->{$field};
    }

    unless ( $self->{test} ) {
        $individual->{info}{convertPheno} = $self->{convertPheno}
          if defined $self->{convertPheno};
    }

    $bundle->add_entity( individuals => $individual );
    return $bundle;
}

sub _remove_source_info {
    my ($node) = @_;
    return unless ref($node);

    if ( ref($node) eq 'HASH' ) {
        if ( ref( $node->{_info} ) eq 'HASH' ) {
            delete $node->{_info}{openEHR};
            delete $node->{_info} unless keys %{ $node->{_info} };
        }
        _remove_source_info($_) for values %{$node};
        return;
    }

    if ( ref($node) eq 'ARRAY' ) {
        _remove_source_info($_) for @{$node};
    }
    return;
}

sub extract_openehr_compositions {
    my ($data) = @_;

    return [] unless defined $data;

    if ( ref($data) eq 'HASH' && exists $data->{compositions} ) {
        return $data->{compositions} if ref( $data->{compositions} ) eq 'ARRAY';
        return [ $data->{compositions} ];
    }

    return $data if ref($data) eq 'ARRAY';
    return [$data];
}

sub _validate_compositions {
    my ($compositions) = @_;
    die "The input <openEHR> payload does not contain any compositions\n"
      unless defined $compositions && ref($compositions) eq 'ARRAY' && @{$compositions};

    for my $composition ( @{$compositions} ) {
        die "Each openEHR input item must be a JSON object\n"
          unless ref($composition) eq 'HASH';
        die "Each openEHR input item must be a canonical <COMPOSITION> JSON document\n"
          unless defined $composition->{_type} && $composition->{_type} eq 'COMPOSITION';
    }

    return 1;
}

sub resolve_openehr_patient_id {
    my ( $self, $data, $compositions ) = @_;

    $compositions ||= extract_openehr_compositions($data);

    if ( ref($data) eq 'HASH' ) {
        return $data->{patient}{id}
          if exists $data->{patient}
          && ref( $data->{patient} ) eq 'HASH'
          && defined $data->{patient}{id}
          && length $data->{patient}{id};

        return $data->{id}
          if defined $data->{id} && !ref( $data->{id} ) && length $data->{id};

        my $ehr_status_subject_id = _extract_party_proxy_external_ref_id( $data->{ehr_status}{subject} )
          if exists $data->{ehr_status} && ref( $data->{ehr_status} ) eq 'HASH';
        return $ehr_status_subject_id
          if defined $ehr_status_subject_id && length $ehr_status_subject_id;

        my $ehr_id = _extract_identifier_value( $data->{ehr_id} );
        return $ehr_id if defined $ehr_id && length $ehr_id;
    }

    if ( ref($compositions) eq 'ARRAY' ) {
        for my $composition ( @{$compositions} ) {
            my $subject_id = _find_party_self_external_ref_id($composition);
            return $subject_id if defined $subject_id && length $subject_id;
        }
    }

    return;
}

sub resolve_openehr_embedded_patient_id {
    my ( $data, $compositions ) = @_;

    $compositions ||= extract_openehr_compositions($data);

    if ( ref($data) eq 'HASH' ) {
        my $ehr_status_subject_id = _extract_party_proxy_external_ref_id( $data->{ehr_status}{subject} )
          if exists $data->{ehr_status} && ref( $data->{ehr_status} ) eq 'HASH';
        return $ehr_status_subject_id
          if defined $ehr_status_subject_id && length $ehr_status_subject_id;
    }

    if ( ref($compositions) eq 'ARRAY' ) {
        for my $composition ( @{$compositions} ) {
            my $subject_id = _find_party_self_external_ref_id($composition);
            return $subject_id if defined $subject_id && length $subject_id;
        }
    }

    return;
}

sub _extract_identifier_value {
    my ($value) = @_;
    return unless defined $value;

    return $value
      if !ref($value) && length $value;

    return $value->{value}
      if ref($value) eq 'HASH'
      && defined $value->{value}
      && !ref( $value->{value} )
      && length $value->{value};

    return;
}

sub _extract_party_proxy_external_ref_id {
    my ($party) = @_;
    return unless ref($party) eq 'HASH';
    return unless exists $party->{external_ref} && ref( $party->{external_ref} ) eq 'HASH';
    return _extract_identifier_value( $party->{external_ref}{id} );
}

sub _find_party_self_external_ref_id {
    my ($node) = @_;
    return unless defined $node;

    if ( ref($node) eq 'HASH' ) {
        if ( ( $node->{_type} || '' ) eq 'PARTY_SELF' ) {
            my $id = _extract_party_proxy_external_ref_id($node);
            return $id if defined $id && length $id;
        }

        for my $value ( values %{$node} ) {
            my $id = _find_party_self_external_ref_id($value);
            return $id if defined $id;
        }

        return;
    }

    if ( ref($node) eq 'ARRAY' ) {
        for my $entry ( @{$node} ) {
            my $id = _find_party_self_external_ref_id($entry);
            return $id if defined $id;
        }
    }

    return;
}

sub _resolve_sex {
    my ($compositions, $report) = @_;

    for my $composition ( @{$compositions} ) {
        my $code = _find_gender_code($composition);
        next unless defined $code;
        my $term = _map_gender_code($code);
        $report->pair( 'field', 'Administrative gender', 'sex', $code, $term,
            'transformed', 'Mapped to a Beacon sex term' ) if $report;
        return $term;
    }

    return;
}

sub _find_gender_code {
    my ($node) = @_;
    return unless defined $node;

    if ( ref($node) eq 'HASH' ) {
        if ( exists $node->{name}
            && ref( $node->{name} ) eq 'HASH'
            && defined $node->{name}{value}
            && _matches_administrative_gender_name( $node->{name}{value} )
            && exists $node->{value}
            && ref( $node->{value} ) eq 'HASH'
            && exists $node->{value}{defining_code}
            && ref( $node->{value}{defining_code} ) eq 'HASH'
            && defined $node->{value}{defining_code}{code_string} )
        {
            return $node->{value}{defining_code}{code_string};
        }

        for my $value ( values %{$node} ) {
            my $code = _find_gender_code($value);
            return $code if defined $code;
        }

        return;
    }

    if ( ref($node) eq 'ARRAY' ) {
        for my $entry ( @{$node} ) {
            my $code = _find_gender_code($entry);
            return $code if defined $code;
        }
    }

    return;
}

sub _map_gender_code {
    my ($code) = @_;
    return unless defined $code;
    $code = lc $code;

    return { %{ $DEFAULT->{sex}{male} } } if $code eq 'male';
    return { %{ $DEFAULT->{sex}{female} } } if $code eq 'female';
    return { %{ $DEFAULT->{sex}{other} } } if $code eq 'other';
    return { %{ $DEFAULT->{sex}{unknown} } } if $code eq 'unknown';

    return;
}

sub _matches_administrative_gender_name {
    my ($name) = @_;
    return 0 unless defined $name && length $name;

    return 1 if $name =~ /Administratives Geschlecht/i;
    return 1 if $name =~ /Administrative gender/i;

    return 0;
}

my %ENTRY_MAPPERS = (
    'openEHR-EHR-OBSERVATION.lab_test-result.v1'        => [ measurements => \&_map_lab_measure ],
    'openEHR-EHR-OBSERVATION.laboratory_test_result.v1' => [ measurements => \&_map_lab_measure ],
    'openEHR-EHR-OBSERVATION.body_temperature.v2'       => [ measurements => \&_map_temperature_measure ],
    'openEHR-EHR-OBSERVATION.symptom_sign_screening.v0' => [ phenotypicFeatures => \&_map_phenotypic_feature ],
    'openEHR-EHR-EVALUATION.problem_diagnosis.v1'       => [ diseases => \&_map_disease ],
    'openEHR-EHR-ACTION.procedure.v1'                   => [ interventionsOrProcedures => \&_map_procedure ],
    'openEHR-EHR-ACTION.medication.v1'                  => [ treatments => \&_map_treatment ],
);

sub _map_first_class_arrays {
    my ( $compositions, $report, $source_info ) = @_;
    my %mapped;
    for my $composition ( @{$compositions} ) {
        _walk_nodes(
            $composition,
            sub {
                my ($node) = @_;
                my $archetype = $node->{archetype_node_id} // '';
                my $rule = $ENTRY_MAPPERS{$archetype};
                unless ($rule) {
                    # Count clinical entries, not nested values. Demographic
                    # context is handled separately, outside the event mapper.
                    my $type = $node->{_type} // '';
                    if ( $report && $type =~ /\A(?:ACTION|EVALUATION|OBSERVATION|INSTRUCTION)\z/
                        && $archetype ne 'openEHR-EHR-EVALUATION.gender.v1' ) {
                        $report->records( "Other $type", 'No event mapping', 1, 0,
                            skipped => 1, note => 'No separate Beacon event for this entry type' );
                    }
                    return;
                }
                my ( $field, $mapper ) = @$rule;
                my $item = $mapper->( $node, $report );
                push @{ $mapped{$field} }, $item if defined $item;
                if ($report) {
                    $report->records( $archetype, $field, 1, defined $item ? 1 : 0,
                        skipped => defined $item ? 0 : 1,
                        note => defined $item ? undef : 'Skipped entries lack a required value' );
                    _check_entry( $report, $archetype, $field, $item, $source_info ) if $item;
                }
            }
        );
    }
    return \%mapped;
}

# A code supplied by the source and a local identifier generated from text
# are both legal Beacon identifiers. Neither implies an OHDSI match.
sub _check_entry {
    my ( $report, $archetype, $field, $entry, $source_info ) = @_;
    for my $key (qw(diseaseCode treatmentCode routeOfAdministration procedureCode bodySite featureType assayCode)) {
        my $term = $entry->{$key} or next;
        my $id = $term->{id} // '';
        # _term_from_value and _term_from_text keep the source text as label.
        $report->pair( 'terminology', $archetype, "$field.$key", $term->{label}, $term,
            !$id ? ( 'label_only', 'No identifier' )
          : $id =~ /^openEHR:/ ? ( 'derived_id', 'Local identifier built from source text' )
          : ( 'source_code', 'Kept the supplied code' ) );
    }
    if ($field eq 'measurements') {
        my $unit = $entry->{measurementValue}{quantity}{unit};
        $report->pair( 'terminology', 'DV_QUANTITY.units', 'measurements.measurementValue.quantity.unit',
            $unit->{label}, $unit, 'label_only', 'Unit supplied as text' ) if $unit && !$unit->{id};
    }
    elsif ($field eq 'interventionsOrProcedures') {
        $report->pair( 'field', 'Procedure time', "$field.dateOfProcedure",
            ($entry->{_info}{openEHR}{time} || {})->{value}, $entry->{dateOfProcedure},
            defined $entry->{dateOfProcedure} ? ('transformed', 'Calendar date taken from procedure time')
              : ('missing', 'No usable procedure date') );
    }
    elsif ($field eq 'treatments' && defined( ($entry->{_info}{openEHR}{time} || {})->{value} )) {
        my $time = $entry->{_info}{openEHR}{time}{value};
        $report->pair( 'field', 'Medication action time', $source_info ? 'treatments._info.openEHR' : $field,
            $time, $source_info ? $time : undef,
            $source_info ? ('source_only', 'Action time kept in the source entry, not a dose interval')
              : ('unmapped', 'Action time does not establish a dose interval') );
    }
}

sub _walk_nodes {
    my ( $node, $callback ) = @_;
    return unless defined $node;

    if ( ref($node) eq 'HASH' ) {
        $callback->($node);
        _walk_nodes( $_, $callback ) for values %{$node};
        return;
    }

    if ( ref($node) eq 'ARRAY' ) {
        _walk_nodes( $_, $callback ) for @{$node};
    }

    return;
}

sub _map_lab_measure {
    my ( $node, $report ) = @_;

    my $assay =
         _find_first_element_value( $node, 'Test result name', 'Test name', 'Analyte name' )
      || _find_first_named_cluster_code( $node, 'Result group' )
      || _term_from_text( _node_name($node), $node );

    my $quantity = _find_first_quantity_value( $node, $report, 'Result value', 'Temperatur' );
    my $time     = _find_first_datetime_value($node);

    return unless defined $assay && defined $quantity;

    return _measure( $node, $assay, $quantity, $time, $report );
}

sub _map_temperature_measure {
    my ( $node, $report ) = @_;
    my $quantity = _find_first_quantity_value( $node, $report, 'Temperatur' );
    my $time     = _find_first_datetime_value($node);

    return unless defined $quantity;

    return _measure( $node, _term_from_text( _node_name($node), $node ), $quantity, $time, $report );
}

sub _measure {
    my ( $node, $assay, $quantity, $time, $report ) = @_;
    my $measure = {
        assayCode => $assay,
        measurementValue => {
            quantity => $quantity,
        },
        _info => {
            openEHR => $node,
        },
    };

    $measure->{timeObserved} = { timestamp => $time } if defined $time;
    if ($report) {
        $report->copied( 'OBSERVATION.time', 'measurements.timeObserved.timestamp',
            $time, ( $measure->{timeObserved} || {} )->{timestamp} );
    }
    return $measure;
}

sub _map_phenotypic_feature {
    my ($node, $report) = @_;

    my $feature_name =
         _find_first_text_value( $node, 'Bezeichnung des Symptoms oder Anzeichens.' )
      || _node_name($node);
    return unless defined $feature_name;

    my $presence = _find_first_element_value( $node, 'Vorhanden?' );
    my $excluded = _excluded_from_presence($presence);

    my $feature = {
        featureType => _term_from_text( $feature_name, $node ),
        _info       => {
            openEHR => $node,
        },
    };

    $feature->{excluded} = $excluded if defined $excluded;
    $report->pair( 'field', 'Symptom presence', 'phenotypicFeatures.excluded',
        ($presence || {})->{label}, $excluded,
        defined $excluded ? ('transformed', 'Presence mapped to an exclusion flag')
          : ('missing', 'No recognized presence or absence value') ) if $report;

    return $feature;
}

sub _map_disease {
    my ($node) = @_;
    my $code = _find_first_element_value( $node, 'Problem/Diagnosis name' );
    return unless defined $code;

    return {
        diseaseCode => $code,
        _info       => {
            openEHR => $node,
        },
    };
}

sub _map_procedure {
    my ($node) = @_;
    my $code = _find_first_element_value( $node, 'Procedure name' );
    return unless defined $code;

    my $procedure = {
        procedureCode => $code,
        _info         => {
            openEHR => $node,
        },
    };

    my $body_site = _find_first_element_value( $node, 'Body site' );
    $procedure->{bodySite} = $body_site if defined $body_site;

    my $date = _extract_date( $node->{time}{value} );
    $procedure->{dateOfProcedure} = $date if defined $date;

    return $procedure;
}

sub _map_treatment {
    my ($node) = @_;

    my $code =
         _find_first_element_value( $node, 'Name' )
      || _find_first_element_value( $node, 'Medication item', 'Immunisation item' );
    return unless defined $code;

    my $treatment = {
        treatmentCode => $code,
        _info         => {
            openEHR => $node,
        },
    };

    my $route = _find_first_element_value( $node, 'Route' );
    $treatment->{routeOfAdministration} = $route if defined $route;

    return $treatment;
}

sub _find_first_element_value {
    my ( $node, @names ) = @_;
    my %wanted = map { $_ => 1 } @names;
    my $found;

    _walk_nodes(
        $node,
        sub {
            my ($cursor) = @_;
            return if defined $found;
            return unless ref($cursor) eq 'HASH';
            return unless ( $cursor->{_type} || '' ) eq 'ELEMENT';

            my $name = _node_name($cursor);
            return unless defined $name && $wanted{$name};

            $found = _term_from_value( $cursor->{value}, $cursor );
        }
    );

    return $found;
}

sub _find_first_text_value {
    my ( $node, @names ) = @_;
    my %wanted = map { $_ => 1 } @names;
    my $found;

    _walk_nodes(
        $node,
        sub {
            my ($cursor) = @_;
            return if defined $found;
            return unless ref($cursor) eq 'HASH';
            return unless ( $cursor->{_type} || '' ) eq 'ELEMENT';

            my $name = _node_name($cursor);
            return unless defined $name && $wanted{$name};
            return unless ref( $cursor->{value} ) eq 'HASH';
            return unless defined $cursor->{value}{value};

            $found = $cursor->{value}{value};
        }
    );

    return $found;
}

sub _find_first_quantity_value {
    my ( $node, $report, @names ) = @_;
    my %wanted = map { $_ => 1 } @names;
    my $found;

    _walk_nodes(
        $node,
        sub {
            my ($cursor) = @_;
            return if defined $found && !$report;
            return unless ref($cursor) eq 'HASH';
            return unless ( $cursor->{_type} || '' ) eq 'ELEMENT';

            my $name = _node_name($cursor);
            return unless defined $name && $wanted{$name};
            return unless ref( $cursor->{value} ) eq 'HASH';
            return unless ( $cursor->{value}{_type} || '' ) eq 'DV_QUANTITY';

            if (defined $found) {
                $report->pair( 'field', 'DV_QUANTITY.magnitude', 'measurements.measurementValue.quantity.value',
                    $cursor->{value}{magnitude}, undef,
                    'unmapped', 'Only the first matching quantity in an observation is used' );
                return;
            }
            $found = _quantity_from_dv_quantity( $cursor->{value} );
            if ( $report && $found ) {
                $report->copied( 'DV_QUANTITY.magnitude', 'measurements.measurementValue.quantity.value',
                    $cursor->{value}{magnitude}, $found->{value} );
                $report->copied( 'DV_QUANTITY.units', 'measurements.measurementValue.quantity.unit.label',
                    $cursor->{value}{units}, ( $found->{unit} || {} )->{label} );
            }
        }
    );

    return $found;
}

sub _find_first_named_cluster_code {
    my ( $node, $cluster_name ) = @_;
    my $found;

    _walk_nodes(
        $node,
        sub {
            my ($cursor) = @_;
            return if defined $found;
            return unless ref($cursor) eq 'HASH';
            return unless ( $cursor->{_type} || '' ) eq 'CLUSTER';
            return unless defined _node_name($cursor) && _node_name($cursor) eq $cluster_name;

            if ( ref( $cursor->{items} ) eq 'ARRAY' ) {
                for my $item ( @{ $cursor->{items} } ) {
                    next unless ref($item) eq 'HASH';
                    my $name = $item->{name};
                    next unless ref($name) eq 'HASH';
                    next unless ( $name->{_type} || '' ) eq 'DV_CODED_TEXT';
                    $found = _term_from_value( $name, $item );
                    last if defined $found;
                }
            }
        }
    );

    return $found;
}

sub _find_first_datetime_value {
    my ($node) = @_;
    my $found;

    _walk_nodes(
        $node,
        sub {
            my ($cursor) = @_;
            return if defined $found;
            return unless ref($cursor) eq 'HASH';

            if ( exists $cursor->{time}
                && ref( $cursor->{time} ) eq 'HASH'
                && defined $cursor->{time}{value} )
            {
                $found = $cursor->{time}{value};
                return;
            }

            if ( exists $cursor->{origin}
                && ref( $cursor->{origin} ) eq 'HASH'
                && defined $cursor->{origin}{value} )
            {
                $found = $cursor->{origin}{value};
                return;
            }
        }
    );

    return $found;
}

sub _term_from_value {
    my ( $value, $source_node ) = @_;
    return unless defined $value;

    if ( ref($value) eq 'HASH' ) {
        if ( defined $value->{value} ) {
            my %term = ( label => $value->{value} );
            my $id = _term_id_from_defining_code( $value->{defining_code} );
            $id ||= _synthetic_term_id( $value->{value}, $source_node );
            $term{id} = $id if defined $id;
            return \%term;
        }
        return;
    }

    return {
        id    => _synthetic_term_id( $value, $source_node ),
        label => $value,
      }
      if !ref($value) && length $value;
    return;
}

sub _term_from_text {
    my ( $text, $source_node ) = @_;
    return unless defined $text && length $text;
    return {
        id    => _synthetic_term_id( $text, $source_node ),
        label => $text,
    };
}

sub _term_id_from_defining_code {
    my ($code) = @_;
    return unless ref($code) eq 'HASH';
    return unless defined $code->{code_string};
    return unless ref( $code->{terminology_id} ) eq 'HASH';
    return unless defined $code->{terminology_id}{value};

    my $terminology = $code->{terminology_id}{value};
    return if $terminology eq 'local' || $terminology eq 'openehr';

    return $terminology . ':' . $code->{code_string};
}

sub _quantity_from_dv_quantity {
    my ($value) = @_;
    return unless ref($value) eq 'HASH';
    return unless defined $value->{magnitude};

    my %quantity = ( value => $value->{magnitude} );
    $quantity{unit} = { label => $value->{units} }
      if defined $value->{units} && length $value->{units};

    if ( ref( $value->{normal_range} ) eq 'HASH' ) {
        my %range;
        if ( ref( $value->{normal_range}{lower} ) eq 'HASH'
            && defined $value->{normal_range}{lower}{magnitude} )
        {
            $range{low} = $value->{normal_range}{lower}{magnitude};
            $range{unit} = { label => $value->{normal_range}{lower}{units} }
              if defined $value->{normal_range}{lower}{units};
        }
        if ( ref( $value->{normal_range}{upper} ) eq 'HASH'
            && defined $value->{normal_range}{upper}{magnitude} )
        {
            $range{high} = $value->{normal_range}{upper}{magnitude};
            $range{unit} = { label => $value->{normal_range}{upper}{units} }
              if defined $value->{normal_range}{upper}{units} && !exists $range{unit};
        }
        $quantity{referenceRange} = \%range if %range;
    }

    return \%quantity;
}

sub _excluded_from_presence {
    my ($presence) = @_;
    return unless defined $presence && ref($presence) eq 'HASH';

    return JSON::PP::true() if defined $presence->{label}
      && $presence->{label} =~ /Nicht vorhanden/i;
    return JSON::PP::false() if defined $presence->{label}
      && ( $presence->{label} =~ /Vorhanden/i || $presence->{label} =~ /Present/i );

    return;
}

sub _synthetic_term_id {
    my ( $text, $source_node ) = @_;
    return unless defined $text && length $text;

    my @parts = ('openEHR');
    if ( ref($source_node) eq 'HASH' ) {
        push @parts, $source_node->{archetype_node_id}
          if defined $source_node->{archetype_node_id} && length $source_node->{archetype_node_id};
        push @parts, $source_node->{_type}
          if defined $source_node->{_type} && length $source_node->{_type};
        if ( ref( $source_node->{name} ) eq 'HASH'
            && defined $source_node->{name}{value}
            && length $source_node->{name}{value} )
        {
            push @parts, _normalize_term_id_component( $source_node->{name}{value} );
        }
    }
    push @parts, _normalize_term_id_component($text);

    return join ':', grep { defined && length } @parts;
}

sub _normalize_term_id_component {
    my ($text) = @_;
    return unless defined $text;

    $text =~ s/^\s+|\s+$//g;
    $text =~ s/\s+/_/g;
    $text =~ s/[^A-Za-z0-9_.:-]+/_/g;
    $text =~ s/_+/_/g;
    $text =~ s/^_+|_+$//g;

    return length $text ? $text : 'term';
}

sub _extract_date {
    my ($datetime) = @_;
    return unless defined $datetime;
    return $1 if $datetime =~ /^(\d{4}-\d{2}-\d{2})/;
    return;
}

sub _node_name {
    my ($node) = @_;
    return unless ref($node) eq 'HASH';
    return unless ref( $node->{name} ) eq 'HASH';
    return $node->{name}{value};
}

1;
