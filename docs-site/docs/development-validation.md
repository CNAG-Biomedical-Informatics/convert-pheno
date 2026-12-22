---
title: Development Validation
sidebar_label: Development Validation
---

**Does the file follow the target schema?** We check this during development.
You don't need to run an external validator after every conversion.

**Does the output mean the same thing as the source?** A schema can't tell you
that. For example, when converting [BFF to Phenopackets](bff2pxf), both
`excluded: true` and `excluded: false` are valid. Changing one to the other
would reverse the meaning of a finding without changing the record count.

## Validation Methods

We check reference files against the schema version used to write them.

| Output | Structural check |
| --- | --- |
| Beacon (BFF) | `bff-tools validate` from [beacon2-cbi-tools](https://github.com/CNAG-Biomedical-Informatics/beacon2-cbi-tools) checks each entity against its JSON schema. |
| Phenopackets (PXF) | We use `pxf-tools` during development. The extended test `xt/protobuff.t` separately parses the JSON into the Phenopackets protobuf model. |
| OMOP-CDM | [omop-csv-validator](https://github.com/CNAG-Biomedical-Informatics/omop-csv-validator) checks CSV tables against the PostgreSQL table definitions (DDL) for the selected version, 5.4 or 5.5. |

:::note[BFF collections]
`bff-tools validate` expects a JSON array and reads the entity type from the
filename, for example `individuals.json` or `biosamples.json`. If a
single-patient conversion returned one object, wrap it in an array for this check.

Use the version shown in **Outputs**, for example
`bff-tools validate --schema-version 2.3.0 -i individuals.json`.
:::

The extended test `xt/beacon-versions.t` checks both Beacon versions. Some
2.0.0 fixtures retain known schema errors for compatibility. The test checks
those errors separately and fails on new ones.

## Reviewing a mapping

For **semantic review**, start with a few records where you know what the output should contain.
Compare the source and converted records side by side. For a measurement,
check the test, value, unit, date and person, not just the number of results.

Where available, the [conversion report](graphical-interface#conversion-report)
helps narrow the review to skipped events, default values, unresolved terms
and missing links. Even a successful lookup needs review if the source term
has more than one possible meaning.

## OMOP-CDM to Beacon Validation

In the [OMOP-to-Beacon study](https://doi.org/10.1186/s12911-026-03649-0),
we checked expected results programmatically with synthetic EUNOMIA data.
Domain experts reviewed representative mappings by hand. Working with the
IMASIS data owners helped us identify cases that the synthetic data didn't cover.

The current OMOP-to-Beacon mapping tables are documented in [OMOP to BFF](omop2bff).

## OMOP Mapping Considerations

Two choices are important when reviewing OMOP-derived BFF:

- **Source preservation:** Original OMOP row values are retained under `info` or `_info` provenance blocks by default. This helps domain experts cross-check converted records and allows source-specific OMOP values to remain queryable when BFF is loaded into downstream systems. Use `--no-source-info` if you do not want to carry those raw values forward.
- **Exposure selection:** Beacon `exposures` are populated from a curated set of OMOP `concept_id` values. The candidate list is maintained in [`share/db/concepts_candidates_2_exposure.csv`](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/share/db/concepts_candidates_2_exposure.csv).

## Implementation and Validation Evidence

`Supported` means that the route is implemented and covered by automated regression tests. It does not imply that every source profile or project-specific mapping has been independently reviewed. The validation column records that separate evidence.

| Route | Implementation | Validation experience |
|-------|----------------|-----------------------|
| `PXF -> BFF individuals` | Supported | Regression- and schema-validated core pathway |
| `BFF individuals -> PXF` | Supported | Regression- and protobuf-validated round-trip pathway |
| `OMOP-CDM -> BFF individuals` | Supported | Tested with synthetic and larger OMOP datasets; output depends on available tables and concept lookup |
| `PXF -> BFF biosamples` | Supported | Regression- and schema-validated; independent use remains limited |
| `OMOP SPECIMEN -> BFF biosamples` | Supported | Regression- and schema-validated; broader external validation is pending |
| `CSV -> BFF/PXF/supported OMOP-CDM tables` | Supported | Regression-tested; semantic results depend on the project mapping and terminology review |
| `REDCap -> BFF/PXF/supported OMOP-CDM tables` | Supported | Regression-tested; validation across diverse project structures is ongoing |
| `CDISC-ODM 1.3/2.0 Snapshot -> BFF/PXF/supported OMOP-CDM tables` | Supported REDCap profile; experimental generic profiles | REDCap ODM output is regression-tested against the established fixture; synthetic OpenClinica 1.3.2 and ODM 2.0 fixtures cover version detection, embedded metadata, nested/repeated groups, and occurrence-aware mapping |
| `cBioPortal clinical study -> BFF/PXF/supported OMOP-CDM tables` | Experimental clinical profile | Attributed DataHub package checked with the official cBioPortal validator; generated BFF entities and OMOP tables are checked with their target validators |
| `CDISC Dataset-JSON v1.1 SDTM -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Schema- and semantic-input checks plus regression fixtures; BFF/PXF outputs and OMOP CDM 5.4 CSV tables are validator-checked, while broader study coverage is limited |
| `CDISC Dataset-XML v1.0 SDTM + Define-XML v2 -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Cross-file metadata/reference checks and shared SDTM regression tests; generated target formats are checked with the corresponding external validators |
| `FHIR R4 / mCODE 4.0 Bundle -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Reference-resolution and semantic regression tests using generic and official mCODE Bundles; BFF entities, Phenopackets output, and OMOP CDM 5.4 CSV tables are checked with the corresponding external validators; broader profile coverage is limited |
| `openEHR -> BFF/PXF/OMOP` | Experimental | Tested on selected EHRbase canonical compositions. The example's BFF collections and six OMOP tables passed structural checks. |
| `i2b2 table exports -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Synthetic star-schema fixtures cover patient grouping, concepts, visits, and fact classification; generated BFF fixtures pass schema validation |
| `PCORnet CDM table exports -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Synthetic v7-shaped fixtures cover demographics and major clinical tables; generated BFF fixtures pass schema validation |
| `Sentinel CDM table exports -> BFF/PXF/supported OMOP-CDM tables` | Experimental profile | Synthetic table fixtures cover demographics and major clinical tables; generated BFF fixtures pass schema validation |
