---
title: Dataset-JSON to BFF
sidebar_label: Dataset-JSON to BFF
---

import MappingVersions, {BffPath} from '@site/src/components/MappingVersions';

<MappingVersions conversion="datasetjson2bff">

:::warning[Mapping status]
Dataset-JSON v1.1 SDTM support was added in **v0.33**. Current coverage is
limited to the domains and fixtures described below.
:::

Domain rows are grouped by `USUBJID`. Each `DM` participant becomes one Beacon
`individuals` record, with `datasets` and `cohorts` synthesized from study
metadata when requested.

The structural targets below are built in. Term-bearing fields can be enriched
through the optional SDTM terminology mapping described under
[Terminology And Provenance](#terminology-and-provenance).

## Demographics

| SDTM source | BFF target | Behavior |
| --- | --- | --- |
| `DM.USUBJID` | `id` | Required and unique within `DM` |
| `DM.SEX` | `sex` | `M`, `F`, and `UNDIFFERENTIATED`/`OTHER` use Beacon-compatible NCIT terms; other values use the unknown-sex default |
| `DM.ETHNIC` | `ethnicity` | Retained as a source-derived CDISC term |
| `DM.COUNTRY` | `geographicOrigin` | Two- or three-letter values use `ISO3166-1:`; other values use a source-derived CDISC term |
| `DM.BRTHDTC` | `info.phenopacket.dateOfBirth` | A date becomes a UTC midnight timestamp; supported timestamps are retained |
| `DM.DTHFL`, `DM.DTHDTC` | `info.phenopacket.vitalStatus` | `Y` or a death date sets `DECEASED`; a supported death date also becomes `timeOfDeath.timestamp` for later PXF conversion |

## Clinical Domains

| SDTM source | BFF target | Behavior |
| --- | --- | --- |
| `MH.MHDECOD`, fallback `MH.MHTERM` | `diseases[].diseaseCode` | Reported term is preferred as the label |
| `AE.AEDECOD`, fallback `AE.AETERM` | `phenotypicFeatures[].featureType` | Adverse events are emitted with `excluded: false` |
| `AE.AESEV` | `phenotypicFeatures[].severity` | Retained as a source-derived CDISC term |
| `AE.AESTDTC` | <BffPath path="phenotypicFeatures[].onset" legacy="phenotypicFeatures[].onset.timestamp" /> | Start of the adverse event |
| `AE.AEENDTC` | <BffPath path="phenotypicFeatures[].resolution" legacy="phenotypicFeatures[].resolution.timestamp" /> | End of the adverse event |
| `LB.LBTESTCD`, fallback `LB.LBTEST` | <BffPath path="measurements[].assayCode" /> | `LBTEST` is preferred as the label |
| `VS.VSTESTCD`, fallback `VS.VSTEST` | <BffPath path="measurements[].assayCode" /> | `VSTEST` is preferred as the label |
| `LB/VS.STRESN`, `.STRESU` | <BffPath path="measurements[].measurementValue" legacy="measures[].measurementValue.quantity" /> | Keeps the value, unit and reference limits (`STNRLO`, `STNRHI`). For a single limit, see [reference ranges](bff#bff-as-output) |
| `LB/VS.STRESC` | <BffPath path="measurements[].measurementValue" /> | Used as a categorical ontology term when no numeric result is available |
| `LB.LBDTC`, `VS.VSDTC` | <BffPath path="measurements[].date" /> | Date component is retained |
| `CM.CMDECOD`, fallback `CM.CMTRT` | `treatments[].treatmentCode` | Reported treatment is preferred as the label |
| `EX.EXTRT` | `treatments[].treatmentCode` | Exposure treatment is retained as a source-derived term |
| `CM.CMROUTE`, `EX.EXROUTE` | `treatments[].routeOfAdministration` | Route is retained as a source-derived term |
| `PR.PRDECOD`, fallback `PR.PRTRT` | `interventionsOrProcedures[].procedureCode` | Reported procedure is preferred as the label |
| `PR.PRLOC`, `PR.PRSTDTC` | procedure body site and date | Body site becomes a source-derived term; supported dates are retained |

## Study Metadata

| Dataset-JSON source | BFF entity metadata | Behavior |
| --- | --- | --- |
| `studyOID` | dataset id and cohort id | Cohort id receives a `-cohort` suffix |
| `TS.TSPARMCD=TITLE` and `TS.TSVAL` | dataset and cohort name | Falls back to `studyOID` when no title is supplied |
| Dataset metadata and subject-independent domains | `datasets[].info.datasetJson` | Included unless `--no-source-info` is used |

## Terminology And Provenance

Term-bearing SDTM fields use the following precedence:

1. A curated mapping `term` or matching entry in `terms`
2. A supported NCI identifier from optional Define-XML metadata
3. A mapping-file query by label or exact ID, including reviewed aliases
4. A source-derived CDISC term

The [SDTM mapping](mapping-files#compact-sdtm-terminology-mapping) uses
`source.profile: sdtm`. List the fields to look up under `terminology`.
For example, `LB.LBTESTCD` can map the local code `ALT` to the label
`Alanine Aminotransferase Measurement` or, with `column: id`, to `NCIT:C64433`.

If no configured or source-authoritative resolution applies, field/value pairs
are encoded as source-derived CURIEs such as `CDISC:LBTESTCD.ALT` or
`CDISC:LBSTRESC.NEGATIVE`. Whitespace and punctuation are normalized for
API-safe identifiers. These fallbacks preserve source identity and are not
evidence of external terminology resolution.

Use `--term-audit` to review source values, labels, lookup inputs, emitted
terms, match provenance, and fallbacks. See [Terminology Search](terminology-search)
for the complete contract.

The checked-in references deliberately include both the [baseline fallback
output](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/t/fixtures/dataset-json/1.1/out/bff/2.3.0/individuals.json)
and an [output using the reviewed terminology
mapping](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/t/fixtures/dataset-json/1.1/out/bff/2.3.0/terminology/individuals.json).

All supplied subject-level rows are copied under `info.datasetJson.domains` by
default. Domains without a first-class mapping are also named in
`info.datasetJson.unmappedDomains`. `--no-source-info` removes this raw copy,
not the mapped fields.

The current first-class domain set is `DM`, `MH`, `AE`, `LB`, `VS`, `CM`, `EX`,
and `PR`. See the [Dataset-JSON guide](dataset-json) for input constraints,
commands, and memory behavior.

</MappingVersions>
