---
title: PXF to BFF
sidebar_label: PXF to BFF
---

import MappingVersions, {BffPath} from '@site/src/components/MappingVersions';

<span id="version-036" />

<MappingVersions conversion="pxf2bff">

:::note[PXF to BFF - Schemas]
* [Phenopacket v2 schema](https://phenopacket-schema.readthedocs.io/en/latest/phenopacket.html)
* [Beacon v2 Models - individuals](https://docs.genomebeacons.org/schemas-md/individuals_defaultSchema)

:::
:::info[Required Beacon fields]
Beacon v2 requires some fields that may be absent from a Phenopacket. The
mapping tables identify the documented defaults used in those cases.

:::
**Output model:** BFF

**Entities:** individuals, biosamples

:::note[Field names]
Field names in the tables use the canonical `camelCase` JSON form used by Beacon and Phenopackets examples. The parser may still accept some protobuf-style `snake_case` aliases on input for compatibility, but those aliases are not documented as the primary form here.

:::
## Individuals

### diseases
| Source field | Target field | Notes |
| --- | --- | --- |
| `diseases.term` | `diseases.diseaseCode` | Renamed ontology term |
| `diseases.onset` | `diseases.ageOfOnset` | Supported Phenopackets time elements are unwrapped |
| `diseases.excluded` / `diseases.negated` | `diseases.excluded` / `diseases.negated` | Preserved when present; no fallback is added |

### ethnicity
NA

### exposures
| Source field | Target field | Notes |
| --- | --- | --- |
| `exposures.type` | `exposures.exposureCode` | Legacy PXF field; renamed |
| `exposures.occurrence.timestamp` | `exposures.date` | Date only |
| `exposures.occurrence.age` | `exposures.ageAtExposure` | Unwrapped when present |
| `exposures.occurrence` | `exposures.info.phenopacket.occurrence` | Preserved when not directly representable |
| `exposures.value` | `exposures.value` | Preserved when present |
| `exposures.unit` | `exposures.unit` | Preserved when present; defaulted when absent |
| `DEFAULT` | `exposures.duration` | Added for Beacon validation |
| missing `exposures.ageAtExposure` | `exposures.ageAtExposure` | Defaults to `P999Y` |
| missing `exposures.unit` | `exposures.unit` | Defaults to `NCIT:C126101` / `Not Available` |
| missing `exposures.duration` | `exposures.duration` | Defaults to `P999Y` |

### geographicOrigin
NA

### id
| Source field | Target field | Notes |
| --- | --- | --- |
| `subject.id` | `id` | Direct |
| missing `subject.id` | `id` | Omitted; no surrogate id is generated in this direction |

### info
| Source field | Target field | Notes |
| --- | --- | --- |
| `subject.dateOfBirth` | `info.phenopacket.dateOfBirth` | Preserved; top-level alias is also accepted |
| `subject.vitalStatus` | `info.phenopacket.vitalStatus` | Preserved for round-trip restoration |
| `genes` | `info.phenopacket.genes` | Preserved |
| `interpretations` | `info.phenopacket.interpretations` | Preserved |
| `metaData` | `info.phenopacket.metaData` | Preserved |
| `variants` | `info.phenopacket.variants` | Preserved |
| `files` | `info.phenopacket.files` | Preserved |
| `pedigree` | `info.phenopacket.pedigree` | Preserved |
| `biosamples` | `info.phenopacket.biosamples` | Preserved in the individuals-only output path |
| `cohort` | `info.cohort` | Preserved when present at the top level |
| `family` | `info.family` | Preserved when present at the top level |

### interventionsOrProcedures
| Source field | Target field | Notes |
| --- | --- | --- |
| `medicalActions.procedure.code` | `interventionsOrProcedures.procedureCode` | Renamed |
| `medicalActions.procedure.performed.age` | `interventionsOrProcedures.ageAtProcedure` | Unwrapped age form |
| `medicalActions.procedure.performed.ageRange` | `interventionsOrProcedures.ageAtProcedure` | Unwrapped age-range form |
| `medicalActions.procedure.performed.gestationalAge` | `interventionsOrProcedures.ageAtProcedure` | Unwrapped gestational-age form |
| `medicalActions.procedure.performed.interval` | `interventionsOrProcedures.ageAtProcedure` | Unwrapped interval form |
| `medicalActions.procedure.performed.ontologyClass` | `interventionsOrProcedures.ageAtProcedure` | Unwrapped ontology-term form |
| `medicalActions.procedure.performed.timestamp` | `interventionsOrProcedures.dateOfProcedure` | Date only |
| `medicalActions.procedure.performed` | `interventionsOrProcedures.info.phenopacket.performed` | Preserved when not mapped directly |
| missing directly mappable `medicalActions.procedure.performed` | `interventionsOrProcedures.info.phenopacket.performed` | Preserved instead of defaulting a date or age |

### karyotypicSex
| Source field | Target field | Notes |
| --- | --- | --- |
| `subject.karyotypicSex` | `karyotypicSex` | Direct |

### Measurements {#measures}
| Source field | Target field | Notes |
| --- | --- | --- |
| `measurements.assay` | <BffPath path="measurements.assayCode" /> | Renamed |
| `measurements.value.quantity` | <BffPath path="measurements.measurementValue" legacy="measures.measurementValue.quantity" /> | Numeric result with its unit |
| `measurements.value.ontologyClass` | <BffPath path="measurements.measurementValue" /> | Categorical result |
| `measurements.complexValue` | <BffPath path="measurements.measurementValue" /> | Used when `value` is absent |
| `measurements.complexValue.typedQuantities.type` | <BffPath path="measurements.measurementValue.typedQuantities.quantityType" /> | Inner key renamed |
| `measurements.timeObserved` | <BffPath path="measurements.observationMoment" /> | Supported Phenopackets time elements are unwrapped |
| `measurements.procedure` | <BffPath path="measurements.procedure" /> | Nested procedure is remapped with the same rules |
| missing `measurements.value` and `measurements.complexValue` | <BffPath path="measurements.measurementValue" /> | Defaults to `-1` |

### pedigrees
NA

### phenotypicFeatures
| Source field | Target field | Notes |
| --- | --- | --- |
| `phenotypicFeatures.type` | `phenotypicFeatures.featureType` | Renamed |
| `phenotypicFeatures.negated` | `phenotypicFeatures.excluded` | Renamed to the Beacon field |
| `phenotypicFeatures.onset` | `phenotypicFeatures.onset` | Supported Phenopackets time elements are unwrapped |
| `phenotypicFeatures.evidence[0]` | `phenotypicFeatures.evidence` | Beacon individuals expects one object |
| `phenotypicFeatures.evidence[]` | `phenotypicFeatures.evidence.info.phenopacket.evidence` | Full source array is preserved |
| missing `phenotypicFeatures.excluded` / `negated` | `phenotypicFeatures.excluded` | Omitted; no boolean default is added in this direction |

### sex
| Source field | Target field | Notes |
| --- | --- | --- |
| `subject.sex` | `sex` | Normalized through ontology lookup |
| missing or empty `subject.sex` | `sex` | Omitted; no fallback sex is generated |

### treatments
| Source field | Target field | Notes |
| --- | --- | --- |
| `medicalActions.treatment.agent` | `treatments.treatmentCode` | Renamed |
| `medicalActions.treatment.routeOfAdministration` | `treatments.routeOfAdministration` | Preserved |
| `medicalActions.treatment.doseIntervals` | `treatments.doseIntervals` | Preserved; nested defaults may be added for validation |
| missing `medicalActions.treatment.doseIntervals` | `treatments.doseIntervals` | Omitted; no empty list is forced in this direction |

## Biosamples

These rows apply when `PXF` biosamples are emitted as a first-class Beacon `biosamples` entity.

### biosamples
| Source field | Target field | Notes |
| --- | --- | --- |
| `biosamples.id` | `biosamples.id` | Direct |
| `biosamples.individualId` | `biosamples.individualId` | Direct |
| missing `biosamples.individualId` | `biosamples.individualId` | Defaults to the enclosing phenopacket `subject.id` |
| `biosamples.materialSample` | `biosamples.biosampleStatus` | Renamed; defaulted when absent |
| `biosamples.sampleType` | `biosamples.sampleOriginType` | Renamed; defaulted when absent |
| `biosamples.sampledTissue` | `biosamples.sampleOriginDetail` | Renamed |
| `biosamples.timeOfCollection.timestamp` | `biosamples.collectionDate` | Date only |
| `biosamples.timeOfCollection.interval.start` | `biosamples.collectionDate` | Start date only |
| `biosamples.timeOfCollection.age.iso8601duration` | `biosamples.collectionMoment` | Age at collection |
| `biosamples.description` | `biosamples.notes` | Renamed free text |
| `biosamples.diagnosticMarkers` | `biosamples.diagnosticMarkers` | Direct |
| `biosamples.histologicalDiagnosis` | `biosamples.histologicalDiagnosis` | Direct |
| `biosamples.pathologicalStage` | `biosamples.pathologicalStage` | Direct |
| `biosamples.pathologicalTnmFinding` | `biosamples.pathologicalTnmFinding` | Direct |
| `biosamples.tumorGrade` | `biosamples.tumorGrade` | Direct |
| `biosamples.tumorProgression` | `biosamples.tumorProgression` | Direct |
| `biosamples.sampleProcessing` | `biosamples.sampleProcessing` | Direct |
| `biosamples.sampleStorage` | `biosamples.sampleStorage` | Direct |
| missing `biosamples.materialSample` | `biosamples.biosampleStatus` | Defaults to `NCIT:C126101` / `Not Available` |
| missing `biosamples.sampleType` | `biosamples.sampleOriginType` | Defaults to `NCIT:C126101` / `Not Available` |
| `biosamples.phenotypicFeatures.type` | `biosamples.phenotypicFeatures.featureType` | Renamed |
| `biosamples.phenotypicFeatures.evidence[].reference.description` | `biosamples.phenotypicFeatures.evidence[].reference.notes` | Renamed |
| `biosamples.measurements.assay` | `biosamples.measurements.assayCode` | Renamed |
| `biosamples.measurements.value.quantity` | <BffPath path="biosamples.measurements.measurementValue" legacy="biosamples.measurements.measurementValue.quantity" /> | Numeric result with its unit |
| `biosamples.measurements.value.ontologyClass` | `biosamples.measurements.measurementValue` | Categorical result |
| `biosamples.measurements.complexValue` | `biosamples.measurements.measurementValue` | Used when `value` is absent |
| `biosamples.measurements.complexValue.typedQuantities.type` | `biosamples.measurements.measurementValue.typedQuantities.quantityType` | Inner key renamed |
| `biosamples.measurements.procedure` | `biosamples.measurements.procedure` | Same rules as for individual measurements |
| `biosamples.measurements.timeObserved` | `biosamples.measurements.observationMoment` | Renamed |
| `biosamples.procedure.code` | `biosamples.obtentionProcedure.procedureCode` | Renamed |
| `biosamples.procedure.performed.age` | `biosamples.obtentionProcedure.ageAtProcedure` | Unwrapped age form |
| `biosamples.procedure.performed.timestamp` | `biosamples.obtentionProcedure.dateOfProcedure` | Date only |
| `biosamples.derivedFromId` | `biosamples.info.phenopacket.derivedFromId` | Preserved |
| `biosamples.files` | `biosamples.info.phenopacket.files` | Preserved |
| `biosamples.taxonomy` | `biosamples.info.phenopacket.taxonomy` | Preserved |
| `biosamples.timeOfCollection` | `biosamples.info.phenopacket.timeOfCollection` | Raw source payload is preserved |
| `biosamples.procedure` | `biosamples.info.phenopacket.procedure` | Raw source payload is preserved |
| `biosamples.measurements` | `biosamples.info.phenopacket.measurements` | Raw source payload is preserved |

</MappingVersions>
