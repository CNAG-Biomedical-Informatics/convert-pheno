package Convert::Pheno::JSONLD;

use strict;
use warnings;
use Carp qw(croak);
use Encode qw(encode_utf8);
use Exporter 'import';
use Mojo::Util qw(url_escape);
use Storable qw(dclone);
use Convert::Pheno::Mapping::Shared qw(ontology_iri_prefix);

our @EXPORT_OK = qw(do_bff2jsonld do_pxf2jsonld);

# These are model properties, not predicates from a clinical ontology.
my $vocabulary = 'https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld#';
my %record_type = ( bff => 'Individual', pxf => 'Phenopacket' );

# Only link ontology classes at known locations. For example, a Phenopacket
# variationDescriptor (like a patient) can have both an id and a label.
my @bff_measure = qw(
    assayCode observationMoment observationMoment.ontologyClass measurementValue
    measurementValue.ontologyClass measurementValue.unit measurementValue.referenceRange.unit
    measurementValue.quantity.unit measurementValue.quantity.referenceRange.unit
    measurementValue.typedQuantities.quantityType measurementValue.typedQuantities.quantity.unit
    measurementValue.typedQuantities.quantity.referenceRange.unit
    procedure.procedureCode procedure.bodySite procedure.ageAtProcedure
);
my @bff_disease = qw(ageOfOnset ageOfOnset.ontologyClass diseaseCode severity stage
                     diseaseStage primarySite clinicalTnmFinding);
my @pxf_events = qw(
    phenotypicFeatures.type phenotypicFeatures.severity phenotypicFeatures.modifiers
    phenotypicFeatures.onset.ontologyClass phenotypicFeatures.resolution.ontologyClass
    phenotypicFeatures.evidence.evidenceCode
    measurements.assay measurements.value.ontologyClass measurements.value.quantity.unit
    measurements.value.quantity.referenceRange.unit measurements.timeObserved.ontologyClass
    measurements.complexValue.typedQuantities.type measurements.complexValue.typedQuantities.quantity.unit
    measurements.complexValue.typedQuantities.quantity.referenceRange.unit
    measurements.procedure.code measurements.procedure.bodySite measurements.procedure.performed.ontologyClass
);
my $variation = 'interpretations.diagnosis.genomicInterpretations.variantInterpretation.variationDescriptor';
my %term_paths = (
    bff => { map { $_ => 1 } (
        qw(ethnicity geographicOrigin sex exposures.exposureCode exposures.unit
           interventionsOrProcedures.procedureCode interventionsOrProcedures.ageAtProcedure
           interventionsOrProcedures.bodySite pedigrees.members.role
           phenotypicFeatures.featureType phenotypicFeatures.onset phenotypicFeatures.resolution
           phenotypicFeatures.onset.ontologyClass phenotypicFeatures.resolution.ontologyClass
           phenotypicFeatures.evidence.evidenceCode phenotypicFeatures.modifiers phenotypicFeatures.severity
           treatments.treatmentCode treatments.routeOfAdministration treatments.doseIntervals.scheduleFrequency
           treatments.doseIntervals.quantity.unit treatments.doseIntervals.quantity.referenceRange.unit
           treatments.cumulativeDose.unit treatments.cumulativeDose.referenceRange.unit),
        (map { ("measures.$_", "measurements.$_") } @bff_measure),
        (map { ("diseases.$_", "pedigrees.disease.$_") } @bff_disease),
    ) },
    pxf => { map { $_ => 1 } (
        qw(subject.gender subject.taxonomy subject.timeAtLastEncounter.ontologyClass
           subject.vitalStatus.causeOfDeath subject.vitalStatus.timeOfDeath.ontologyClass
           diseases.term diseases.diseaseStage diseases.clinicalTnmFinding diseases.primarySite
           diseases.laterality diseases.onset.ontologyClass diseases.resolution.ontologyClass
           biosamples.sampledTissue biosamples.sampleType biosamples.taxonomy biosamples.timeOfCollection.ontologyClass
           biosamples.histologicalDiagnosis biosamples.tumorProgression biosamples.tumorGrade
           biosamples.pathologicalStage biosamples.pathologicalTnmFinding biosamples.diagnosticMarkers
           biosamples.materialSample biosamples.sampleProcessing biosamples.sampleStorage
           biosamples.procedure.code biosamples.procedure.bodySite biosamples.procedure.performed.ontologyClass
           interpretations.diagnosis.disease
           medicalActions.procedure.code medicalActions.procedure.bodySite medicalActions.procedure.performed.ontologyClass
           medicalActions.treatment.agent medicalActions.treatment.routeOfAdministration
           medicalActions.treatment.doseIntervals.quantity.unit medicalActions.treatment.doseIntervals.quantity.referenceRange.unit
           medicalActions.treatment.doseIntervals.scheduleFrequency medicalActions.treatment.cumulativeDose.unit
           medicalActions.treatment.cumulativeDose.referenceRange.unit medicalActions.radiationTherapy.modality
           medicalActions.radiationTherapy.bodySite medicalActions.therapeuticRegimen.ontologyClass
           medicalActions.therapeuticRegimen.startTime.ontologyClass medicalActions.therapeuticRegimen.endTime.ontologyClass
           medicalActions.treatmentTarget medicalActions.treatmentIntent medicalActions.responseToTreatment
           medicalActions.adverseEvents medicalActions.treatmentTerminationReason),
        "$variation.structuralType", "$variation.allelicState",
        (map { ($_, "biosamples.$_") } @pxf_events),
    ) },
);

sub _http_iri {
    my ($iri) = @_;
    return defined $iri && !ref $iri
      && $iri =~ m{\Ahttps?://[A-Za-z0-9.-]+(?::[0-9]+)?(?:[/?#][^\s<>"{}|\\^\x60]*)?\z}
      && $iri !~ /%(?![0-9A-Fa-f]{2})|#.*#/
      && $iri !~ m{\Ahttps?://(?:www\.)?fakeurl\.com/}i;
}

sub _packet_prefixes {
    my ($packet) = @_;
    my $metadata = $packet->{metaData} // $packet->{meta_data};
    return {} unless ref $metadata eq 'HASH' && ref $metadata->{resources} eq 'ARRAY';
    my %declared;
    for my $resource ( @{ $metadata->{resources} } ) {
        next unless ref $resource eq 'HASH';
        my $prefix = $resource->{namespacePrefix} // $resource->{namespace_prefix};
        next unless defined $prefix && !ref $prefix && length $prefix;
        my $iri = $resource->{iriPrefix} // $resource->{iri_prefix};
        # A conflicting or invalid declaration must not silently fall back
        # to a different namespace. Keep the original value as a literal.
        $declared{$prefix} = _http_iri($iri)
          && ( !exists $declared{$prefix} || ( $declared{$prefix} // '' ) eq $iri )
          ? $iri : undef;
    }
    return \%declared;
}

sub _concept_iri {
    my ( $id, $declared ) = @_;
    return unless defined $id && !ref $id;
    return $id if _http_iri($id);
    my ( $prefix, $code ) = $id =~ /\A([A-Za-z][A-Za-z0-9_.-]*):([^\s:]+)\z/;
    return unless defined $code && $code !~ /\A(?:NA0000|\.\.?)\z/;
    return if $prefix eq 'OHDSI' && $code !~ /\A[1-9][0-9]*\z/;
    my $base = exists $declared->{$prefix} ? $declared->{$prefix}
      : ontology_iri_prefix( $prefix, $code );
    return unless defined $base;
    return $base . url_escape(encode_utf8($code));
}

my %json_fields = map { $_ => 1 } qw(info extensions individualToFileIdentifiers fileAttributes);

sub _linked_value {
    my ( $value, $path, $format, $declared, $context ) = @_;
    return [ map { _linked_value( $_, $path, $format, $declared, $context ) } @$value ]
      if ref $value eq 'ARRAY';
    return $value unless ref $value eq 'HASH';

    my %copy;
    for my $key (keys %$value) {
        # Do not let source keys introduce JSON-LD keywords or predicates.
        croak "Unsupported JSON-LD source field <$key>; put custom metadata in info"
          unless $key =~ /\A[A-Za-z_][A-Za-z0-9_.-]*\z/ && $key ne 'dcterms';
        my $item = $value->{$key};
        my $field = $key;
        $field =~ s/_([a-z])/uc($1)/ge if $format eq 'pxf';
        if ( $json_fields{$field} || $key =~ /^_/ || $key =~ /\./ ) {
            # Maps and private extensions can contain arbitrary keys, including
            # @context. Preserve them as data, not instructions to a processor.
            $context->{$key} = { '@type' => '@json' };
            $copy{$key} = ref $item ? dclone($item) : $item;
        }
        else {
            my $next = length $path ? "$path.$field" : $field;
            $copy{$key} = _linked_value( $item, $next, $format, $declared, $context );
        }
    }
    if ( $term_paths{$format}{$path} ) {
        my $iri = _concept_iri( $value->{id}, $declared );
        # Link from the individual occurrence. Two records can use different
        # labels for one concept without asserting both as its official label.
        $copy{'dcterms:references'} = { '@id' => $iri } if defined $iri;
    }
    return \%copy;
}

sub _export {
    my ( $document, $format ) = @_;
    return unless defined $document;
    croak 'JSON-LD conversion expects a hashref document' unless ref $document eq 'HASH';

    my $context = {
        '@version'  => 1.1,
        '@vocab'    => "$vocabulary$format-",
        dcterms     => 'http://purl.org/dc/terms/',
        id          => 'dcterms:identifier',
        description => 'dcterms:description',
        label       => 'http://www.w3.org/2000/01/rdf-schema#label',
    };
    my $declared = $format eq 'pxf' ? _packet_prefixes($document) : {};
    my $result = _linked_value( $document, '', $format, $declared, $context );
    $result->{'@context'} = $context;
    $result->{'@type'} = $record_type{$format};
    return $result;
}

sub do_bff2jsonld { return _export( $_[1], 'bff' ) }
sub do_pxf2jsonld { return _export( $_[1], 'pxf' ) }

1;
