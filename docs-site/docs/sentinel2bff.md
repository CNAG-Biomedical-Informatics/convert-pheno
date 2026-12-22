---
title: Sentinel CDM to BFF
sidebar_label: Sentinel to BFF
---

import MappingVersions, {BffPath} from '@site/src/components/MappingVersions';

<MappingVersions conversion="sentinel2bff">

:::warning[Mapping status]
Tests cover the Sentinel CDM table profile with synthetic fixtures.
Data-partner extensions may require additional mapping review.
:::

The route joins supported clinical tables to `DEMOGRAPHIC` by `PATID` and
creates one BFF `individuals` record per patient.

## Patient

| Sentinel source | BFF target | Behavior |
| --- | --- | --- |
| `DEMOGRAPHIC.PATID` | `id` | Required and unique |
| `SEX`, fallback `SEX_AT_BIRTH`, `GENDER` | `sex` | Male, female, other, and unknown values use Beacon-compatible defaults |
| `BIRTH_DATE`, fallback `BIRTHDATE`, `DATE_OF_BIRTH` | `info.phenopacket.dateOfBirth` | Supported dates become UTC timestamps for later PXF conversion |
| `ETHNICITY`, `ETHNIC`, or `HISPANIC` | `ethnicity` | Retained as a source-derived Sentinel term; common Hispanic indicators receive readable labels |
| `DEATH.DEATH_DATE`, fallback `DOD`, `DATE_OF_DEATH` | `info.phenopacket.vitalStatus` | A death row sets `DECEASED`; a supported date becomes `timeOfDeath.timestamp` |
| `RACE` | source provenance only | Race is not interpreted as Beacon ethnicity |

## Diagnoses And Procedures

| Sentinel source | BFF target | Behavior |
| --- | --- | --- |
| `DIAGNOSIS.DX`, fallback diagnosis code fields | `diseases[].diseaseCode` | `DX_TYPE` or equivalent identifies a recognized code system when possible |
| `PROCEDURE.PX`, fallback procedure code fields | `interventionsOrProcedures[].procedureCode` | Procedure type and label fields are retained |
| `PX_DATE`, fallback `PROCEDURE_DATE` | `interventionsOrProcedures[].dateOfProcedure` | Supported date component is retained |

## Measurements

| Sentinel source | BFF target | Behavior |
| --- | --- | --- |
| `LAB_RESULT.LAB_LOINC` | <BffPath path="measurements[].assayCode" /> | Uses `LOINC:`; laboratory name fields supply the label |
| laboratory name or test code without LOINC | <BffPath path="measurements[].assayCode" /> | Retained as a source-derived Sentinel laboratory term |
| numeric result and unit | <BffPath path="measurements[].measurementValue" legacy="measures[].measurementValue.quantity" /> | Keeps the value, unit and reference range. For a single limit, see [reference ranges](bff#bff-as-output) |
| qualitative or text result | categorical <BffPath path="measurements[].measurementValue" /> | Used when no numeric result is available |
| `VITAL_SIGNS` height, weight, BMI, systolic, diastolic | <BffPath path="measurements[]" /> | Uses built-in LOINC assay codes and retains supplied values and units |
| result, specimen, laboratory, or order date | <BffPath path="measurements[].date" /> | First supported date is retained |

## Treatments

| Sentinel source | BFF target | Behavior |
| --- | --- | --- |
| `PRESCRIBING`, `DISPENSING`, `INPATIENT_PHARMACY` | `treatments[]` | One treatment is emitted for each row with a usable code |
| `RXNORM_CUI`, fallback `RXCUI` | `treatmentCode` | Uses `RxNorm:` |
| `NDC` | `treatmentCode` | Uses `NDC:` |
| generic medication code and type | `treatmentCode` | A recognized type selects the prefix; otherwise a source-derived Sentinel term is used |
| route fields | `routeOfAdministration` | Retained as a source-derived Sentinel term |

## Encounter Context

`ENCOUNTERID`, `ENCOUNTER_NUM`, or `VISIT_ID` links a clinical row to
`ENCOUNTER`. Convert-Pheno attaches available dates and encounter type to the
mapped event through the private `_visit` extension. `_visit` is not a native
Beacon v2 or Phenopackets property.

## Terminology And Provenance

Recognized type values map to ICD-9-CM, ICD-10-CM, ICD-10-PCS, ICD-11, SNOMED
CT, LOINC, RxNorm, NDC, CVX, CPT-4, or HCPCS prefixes. Existing CURIEs are
retained. Ambiguous values receive a `Sentinel:` source identifier rather than
an unverified ontology assignment.

By default, source rows are copied to `info.sentinel`. Use `--no-source-info`
to omit this raw copy. For OMOP output, the second conversion stage resolves
supported terms against Athena-OHDSI; use `--term-audit` to inspect the result.

See the [Sentinel CDM format guide](sentinel) for accepted packages, commands,
and memory behavior.

</MappingVersions>
