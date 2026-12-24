---
title: OMOP to BFF
sidebar_label: OMOP to BFF
---

import MappingVersions, {BffPath, Omop55} from '@site/src/components/MappingVersions';

<span id="version-036" />

<MappingVersions conversion="omop2bff">

One OMOP person becomes one Beacon individual. A `SPECIMEN` row can also
produce a linked biosample. See [OMOP input](omop-cdm#omop-as-input) and
[Beacon output](bff#bff-as-output) for file options.

**Need a dataset ID?** See the [mapping file and command](mapping-files#compact-dataset-and-cohort-metadata).
Add `--include-dataset-id` only if your backend needs `datasetId` on each record.

<details>
<summary>Visits, biosamples and source records</summary>

Beacon v2 requires some fields that have no direct OMOP equivalent. The mapping
tables identify the defaults used in those cases.

OMOP `SPECIMEN` rows can be emitted as first-class Beacon `biosamples` in
entity-aware BFF mode, for example
`-obff --entities individuals biosamples --out-dir out/`.

The implementation is covered by regression and schema-validation tests. It
has been evaluated with fewer external datasets than the individuals mapping.

With `--stream`, OMOP BFF output is line-delimited JSON. Stream mode supports
`individuals`, `biosamples`, or both, with one file per entity under
`--out-dir`. It does not produce `datasets` or `cohorts`.

Requesting `biosamples` without a `SPECIMEN` table is an error. An empty
`SPECIMEN` table produces an empty `biosamples` collection.


::::warning[People and visits]

The OMOP-to-BFF route writes one BFF `individuals` object per OMOP person and
aggregates that person's longitudinal events within it. Where available,
`VISIT_OCCURRENCE` context is attached to individual events through the private
`_visit` extension. Both `visit_occurrence_id` and `person_id` must match.
Otherwise the event is kept without the visit details.

This differs from snapshot representation, where one JSON object is written per
person and visit or timepoint. Do not use the number of BFF objects as a visit
count, and do not remove `_visit` if encounter-level provenance must be
preserved.

See [Mapping steps](mapping-steps) for the full distinction between person and
snapshot representations.

::::

By default, raw OMOP rows are preserved under `OMOP_columns` provenance blocks so
converted `BFF` can be audited against the source data and source-specific OMOP
values remain queryable. Use `--no-source-info` to omit these raw provenance
payloads.

Use **Report** in Desktop or `--conversion-report report.json` in the CLI
to check event counts, dates, terms and visit links. For example, in the
repository's synthetic EUNOMIA SQL dump, all 67,707 drug exposures become
treatments. **Fields** still flags one event before birth. The original drug
exposure is dated `1970-06-10` and the birth date is `1976-04-09`.
Use `--max-lines-sql 0` to read the whole dump.

See [Development Validation](development-validation) for how we check
file structure and review the meaning of a mapping.

For the evaluated OMOP-CDM to Beacon v2 workflow, see the
[published study](https://doi.org/10.1186/s12911-026-03649-0) and its
[tutorial repository](https://github.com/CNAG-Biomedical-Informatics/omop-cdm-2-beacon-v2).

</details>

<details>
<summary>Schema references</summary>

* OMOP CDM tables: [5.4](https://ohdsi.github.io/CommonDataModel/cdm54.html) and [5.5](https://ohdsi.github.io/CommonDataModel/cdm55.html)
* [Beacon v2 Models - individuals](https://docs.genomebeacons.org/schemas-md/individuals_defaultSchema)
* [Beacon v2 Models - biosamples](https://docs.genomebeacons.org/schemas-md/biosamples_defaultSchema)

</details>

## Terms

### diseases
| Source field | Target field | Notes |
| --- | --- | --- |
| `CONDITION_OCCURRENCE.condition_concept_id` | `diseases.diseaseCode` | Mapped through OHDSI concepts |
| `CONDITION_OCCURRENCE.condition_start_date` + `PERSON.birth_datetime` | <BffPath path="diseases.ageOfOnset.iso8601duration" legacy="diseases.ageOfOnset.age.iso8601duration" /> | Derived age |
| `CONDITION_OCCURRENCE.condition_status_concept_id` | `diseases.stage` | Defaulted when absent |
| `CONDITION_OCCURRENCE.*` | `diseases._info.CONDITION_OCCURRENCE.OMOP_columns` | Provenance payload |
| `VISIT_OCCURRENCE` context | `diseases._visit` | Added when visit context is available |
| missing `CONDITION_OCCURRENCE.condition_status_concept_id` | `diseases.stage` | Defaults to `NCIT:C126101` / `Not Available` |

### ethnicity
| Source field | Target field | Notes |
| --- | --- | --- |
| `PERSON.race_source_value` | `ethnicity` | Normalized through ontology lookup |

### exposures
| Source field | Target field | Notes |
| --- | --- | --- |
| `OBSERVATION.observation_concept_id` | `exposures.exposureCode` | Only observations classified as exposures are used |
| `OBSERVATION.observation_date` + `PERSON.birth_datetime` | <BffPath path="exposures.ageAtExposure.iso8601duration" legacy="exposures.ageAtExposure.age.iso8601duration" /> | Derived age |
| `OBSERVATION.observation_date` | `exposures.date` | Direct |
| `OBSERVATION.unit_concept_id` | `exposures.unit` | Defaulted when absent |
| `OBSERVATION.value_as_number` | `exposures.value` | `\N` is converted to `-1` |
| `DEFAULT` | `exposures.duration` | Added for Beacon completeness |
| `OBSERVATION.*` | `exposures._info.OBSERVATION.OMOP_columns` | Provenance payload |
| missing `OBSERVATION.unit_concept_id` | `exposures.unit` | Defaults to `NCIT:C126101` / `Not Available` |
| `DEFAULT` | `exposures.duration` | Defaults to `P0Y` in the OMOP-specific path |
| `OBSERVATION.value_as_number = \N` | `exposures.value` | Defaults to `-1` |

### geographicOrigin
| Source field | Target field | Notes |
| --- | --- | --- |
| `OBSERVATION.value_as_concept_id` | `geographicOrigin` | Preferred when the observation represents `Country of birth`; normalized through ontology lookup |
| `OBSERVATION.value_as_string` | `geographicOrigin` | Preferred string fallback when the observation represents `Country of birth` |
| `OBSERVATION.value_source_value` | `geographicOrigin` | Preferred string fallback when the observation represents `Country of birth` |
| `PERSON.ethnicity_source_value` | `geographicOrigin` | Fallback when no `Country of birth` observation can be resolved |

### id
| Source field | Target field | Notes |
| --- | --- | --- |
| `PERSON.person_id` | `id` | Stringified in Beacon output |

### info
| Source field | Target field | Notes |
| --- | --- | --- |
| `PERSON.*` | `info.PERSON.OMOP_columns` | Raw OMOP row is preserved |
| `PERSON.birth_datetime` | `info.dateOfBirth` | Timestamp form |
| `convertPheno` | `info.convertPheno` | Emitted outside `--test` mode |
| missing `PERSON.gender_concept_id` | none | The participant is skipped entirely in this direction |

### interventionsOrProcedures
| Source field | Target field | Notes |
| --- | --- | --- |
| `PROCEDURE_OCCURRENCE.procedure_concept_id` | `interventionsOrProcedures.procedureCode` | Mapped through OHDSI concepts |
| `PROCEDURE_OCCURRENCE.procedure_date` + `PERSON.birth_datetime` | <BffPath path="interventionsOrProcedures.ageAtProcedure.iso8601duration" legacy="interventionsOrProcedures.ageAtProcedure.age.iso8601duration" /> | Derived age |
| `PROCEDURE_OCCURRENCE.procedure_date` | `interventionsOrProcedures.dateOfProcedure` | Direct |
| `DEFAULT` | `interventionsOrProcedures.bodySite` | Added for Beacon completeness |
| `PROCEDURE_OCCURRENCE.*` | `interventionsOrProcedures._info.PROCEDURE_OCCURRENCE.OMOP_columns` | Provenance payload |
| `VISIT_OCCURRENCE` context | `interventionsOrProcedures._visit` | Added when visit context is available |
| `DEFAULT` | `interventionsOrProcedures.bodySite` | Defaults to `NCIT:C126101` / `Not Available` |

### karyotypicSex
NA

### Measurements {#measures}
| Source field | Target field | Notes |
| --- | --- | --- |
| `MEASUREMENT.measurement_concept_id` | <BffPath path="measurements.assayCode" /> | Mapped through OHDSI concepts |
| `MEASUREMENT.measurement_date` | <BffPath path="measurements.date" /> | Direct |
| `MEASUREMENT.value_as_concept_id` | <BffPath path="measurements.measurementValue" /> | Used for ontology-valued measurements |
| `MEASUREMENT.value_as_source_concept_id` <Omop55 /> | <BffPath path="measurements._info.MEASUREMENT.OMOP_columns" /> | Original result code, kept separately from the standard concept |
| `MEASUREMENT.value_as_number` | <BffPath path="measurements.measurementValue.value" /> | Used for numeric measurements |
| `MEASUREMENT.unit_concept_id` | <BffPath path="measurements.measurementValue.unit" /> | Defaulted when absent |
| `MEASUREMENT.operator_concept_id` | <BffPath path="measurements._operator" /> | Convert-Pheno extension. For `>4`, the operator is `>` and the numeric value is `4` |
| `MEASUREMENT.range_low`, `range_high` | <BffPath path="measurements.measurementValue.referenceRange" /> | Laboratory limits for numeric results. Beacon 2.3.0 uses the private `_referenceRange` when only one limit is available |
| `MEASUREMENT.measurement_date` + `PERSON.birth_datetime` | <BffPath path="measurements.observationMoment.iso8601duration" legacy="measures.observationMoment.age.iso8601duration" /> | Derived age |
| `MEASUREMENT.measurement_date` + `PERSON.birth_datetime` | <BffPath path="measurements.procedure.ageAtProcedure.iso8601duration" legacy="measures.procedure.ageAtProcedure.age.iso8601duration" /> | Mirrors `observationMoment` |
| `MEASUREMENT.measurement_date` | <BffPath path="measurements.procedure.dateOfProcedure" /> | Direct |
| `MEASUREMENT.measurement_type_concept_id` | <BffPath path="measurements.procedure.procedureCode" /> | Mapped through OHDSI concepts |
| `DEFAULT` | <BffPath path="measurements.procedure.bodySite" /> | Added for Beacon completeness |
| `MEASUREMENT.*` | <BffPath path="measurements._info.MEASUREMENT.OMOP_columns" /> | Provenance payload |
| `VISIT_OCCURRENCE` context | <BffPath path="measurements._visit" /> | Added when visit context is available |
| missing `MEASUREMENT.unit_concept_id` | <BffPath path="measurements.measurementValue.unit" /> | Defaults to `NCIT:C126101` / `Not Available` |
| `MEASUREMENT.value_as_number = \N` and no `value_as_concept_id` | <BffPath path="measurements.measurementValue" /> | Defaults to quantity `-1` with `Not Available` unit and `-1/-1` reference range |
| missing `MEASUREMENT.measurement_concept_id` | none | The row is skipped rather than emitting a default measure |
| `DEFAULT` | <BffPath path="measurements.procedure.bodySite" /> | Defaults to `NCIT:C126101` / `Not Available` |

### pedigrees
NA

### phenotypicFeatures
| Source field | Target field | Notes |
| --- | --- | --- |
| `OBSERVATION.observation_concept_id` | `phenotypicFeatures.featureType` | Only non-exposure observations are used |
| `OBSERVATION.observation_date` + `PERSON.birth_datetime` | `phenotypicFeatures.onset` | Derived age |
| `OBSERVATION.*` | `phenotypicFeatures._info.OBSERVATION.OMOP_columns` | Provenance payload |
| `VISIT_OCCURRENCE` context | `phenotypicFeatures._visit` | Added when visit context is available |

<Omop55 /> For both features and exposures, the original observation row keeps
`value_as_date`, `unit_source_concept_id` and `value_as_source_concept_id`.
`value_as_date` is the recorded value, not the date of the observation.
`--no-source-info` omits this copy.

### sex
| Source field | Target field | Notes |
| --- | --- | --- |
| `PERSON.gender_concept_id` | `sex` | Mapped through OHDSI concepts and then normalized to Beacon terms |
| missing `PERSON.gender_concept_id` | none | The participant is skipped before an individual is emitted |

### treatments
| Source field | Target field | Notes |
| --- | --- | --- |
| `DRUG_EXPOSURE.drug_concept_id` | `treatments.treatmentCode` | Mapped through OHDSI concepts |
| `DRUG_EXPOSURE.drug_exposure_start_date` + `PERSON.birth_datetime` | <BffPath path="treatments.ageAtOnset.iso8601duration" legacy="treatments.ageAtOnset.age.iso8601duration" /> | Derived age |
| `DEFAULT` | `treatments.routeOfAdministration` | Placeholder |
| `DEFAULT` | `treatments.doseIntervals` | Initialized as an empty list |
| `DRUG_EXPOSURE.*` | `treatments._info.DRUG_EXPOSURE.OMOP_columns` | Provenance payload |
| `VISIT_OCCURRENCE` context | `treatments._visit` | Added when visit context is available |
| `DEFAULT` | `treatments.routeOfAdministration` | Defaults to `NCIT:C126101` / `Not Available` |
| `DEFAULT` | `treatments.doseIntervals` | Defaults to an empty list |

## Biosamples

### biosamples
| Source field | Target field | Notes |
| --- | --- | --- |
| `SPECIMEN.specimen_id` | `biosamples.id` | Stringified in Beacon output |
| `SPECIMEN.person_id` | `biosamples.individualId` | Stringified in Beacon output |
| `SPECIMEN.specimen_concept_id` | `biosamples.sampleOriginType` | Mapped through OHDSI concepts; defaulted when absent |
| `SPECIMEN.anatomic_site_concept_id` | `biosamples.sampleOriginDetail` | Mapped through OHDSI concepts when present |
| `SPECIMEN.specimen_type_concept_id` | `biosamples.obtentionProcedure.procedureCode` | Mapped through OHDSI concepts when present |
| `SPECIMEN.specimen_date` | `biosamples.collectionDate` | Direct |
| `SPECIMEN.visit_occurrence_id`, `visit_detail_id` <Omop55 /> | `biosamples._visit.occurrence_id`, `biosamples._visit.detail_id` | Only for a visit in `VISIT_OCCURRENCE` belonging to the same person |
| `SPECIMEN.specimen_date` + `PERSON.birth_datetime` | `biosamples.collectionMoment` | Derived age |
| `SPECIMEN.disease_status_concept_id` | `biosamples.histologicalDiagnosis` | Mapped through OHDSI concepts when present |
| `SPECIMEN.quantity` | <BffPath path="biosamples.measurements.measurementValue.value" /> | Emitted as a sample-level measurement when numeric |
| `SPECIMEN.unit_concept_id` | <BffPath path="biosamples.measurements.measurementValue.unit" /> | Mapped through OHDSI concepts when present |
| `SPECIMEN.unit_source_value` | <BffPath path="biosamples.measurements.measurementValue.unit.label" /> | Used as fallback unit label when no unit concept is available |
| `OMOP:SPECIMEN.quantity` | `biosamples.measurements.assayCode` | Local valid CURIE identifying the OMOP source field; OMOP `SPECIMEN` has no `measurement_concept_id` equivalent |
| `SPECIMEN.specimen_source_id` / `SPECIMEN.specimen_source_value` | none | Kept only in provenance; not promoted to Beacon schema fields by default |
| `DEFAULT` | `biosamples.biosampleStatus` | Defaulted for Beacon completeness |
| `convertPheno` | `biosamples.info.convertPheno` | Emitted outside `--test` mode |
| `SPECIMEN.*` | `biosamples.info.SPECIMEN.OMOP_columns` | Provenance payload |
| missing `SPECIMEN.specimen_concept_id` | `biosamples.sampleOriginType` | Defaults to `NCIT:C126101` / `Not Available` |
| `DEFAULT` | `biosamples.biosampleStatus` | Defaults to `NCIT:C126101` / `Not Available` |

`SPECIMEN.quantity` is promoted conservatively. OMOP provides the value and unit,
but the `SPECIMEN` table does not include a `measurement_concept_id` equivalent
for the measured sample property. For this reason, `Convert-Pheno` uses the
valid local CURIE `OMOP:SPECIMEN.quantity` with label `Specimen quantity` as the
Beacon `assayCode`, while the original OMOP columns remain available under
`biosamples.info.SPECIMEN.OMOP_columns`.

When ontology ids are generated from OMOP `CONCEPT.vocabulary_id` and
`CONCEPT.concept_code`, whitespace in the vocabulary prefix is replaced with
underscores. For example, `Type Concept` becomes `Type_Concept`, producing ids
such as `Type_Concept:OMOP4976929`.

:::tip[About `exposures`]
`exposures` terms are obtained from this [CSV file](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/share/db/concepts_candidates_2_exposure.csv). You can use a different csv file with the option `--exposures-file`.
:::

</MappingVersions>
