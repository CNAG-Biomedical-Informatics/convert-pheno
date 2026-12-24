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

## Output checks {#validation-methods}

We run these checks on example outputs during development.

| Output | Structural check |
| --- | --- |
| Beacon (BFF) | `bff-tools validate` from [beacon2-cbi-tools](https://github.com/CNAG-Biomedical-Informatics/beacon2-cbi-tools) checks each entity against its JSON schema. |
| Phenopackets (PXF) | We use `pxf-tools` during development. The extended test `xt/protobuff.t` separately parses the JSON into the Phenopackets protobuf model. |
| OMOP-CDM | [omop-csv-validator](https://github.com/CNAG-Biomedical-Informatics/omop-csv-validator) checks CSV tables against the PostgreSQL table definitions (DDL) for the selected version, 5.4 or 5.5. |
| [JSON-LD](json-ld) | [jsonld.js](https://github.com/digitalbazaar/jsonld.js) checks JSON-LD syntax and reads the output as an RDF graph. We check that findings link to ontology terms and patient IDs remain local identifiers. |

:::note[BFF collections]
`bff-tools validate` expects a JSON array and reads the entity type from the
filename, for example `individuals.json` or `biosamples.json`. If a
single-patient conversion returned one object, wrap it in an array for this check.

Use the version shown in **Outputs**, for example
`bff-tools validate --schema-version 2.3.0 -i individuals.json`.
:::

In some Beacon 2.0.0 examples, ages and measurements match more than one
alternative in a `oneOf` rule. Two files also contain timestamps where the
schema expects objects. `xt/beacon-versions.t` tracks these known errors
and fails on new ones in either Beacon version.

<details>
<summary>Run the JSON-LD checks</summary>

From the repository root, with the CLI dependencies and Node.js installed:

```bash
npm ci --prefix scripts/jsonld --ignore-scripts
npm test --prefix scripts/jsonld
```

The test reads the exported files offline. It checks the links and compares
the records with the original BFF and PXF data. It does not check whether
the chosen term is clinically correct.

</details>

## Reviewing a mapping

For **semantic review**, start with a few records where you know what the output should contain.
Compare the source and converted records side by side. For a measurement,
check the test, value, unit, date and person, not just the number of results.

Where available, the [conversion report](graphical-interface#conversion-report)
helps narrow the review to skipped events, default values, unresolved terms
and missing links. Even a successful lookup needs review if the source term
has more than one possible meaning.

## OMOP-CDM to Beacon {#omop-cdm-to-beacon-validation}

In the [OMOP-to-Beacon study](https://doi.org/10.1186/s12911-026-03649-0),
we compared the output with expected results from synthetic EUNOMIA data.
Domain experts reviewed representative mappings by hand. The IMASIS data
owners helped us identify cases that the synthetic data didn't cover.

### What to check {#omop-mapping-considerations}

- **Source values.** Compare the [mapped fields](omop2bff) with the original OMOP
  values under `info` or `_info`. These copies are present by default unless you use
  `--no-source-info`.
- **Exposures.** Only selected OMOP concept IDs become Beacon `exposures`.
  Check the [list of exposure concepts](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/share/db/concepts_candidates_2_exposure.csv)
  before treating a missing exposure as an error.

## What the tests cover {#implementation-and-validation-evidence}

Regression tests compare the results with [reference files](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/tree/main/t/fixtures).
They cover the examples below, not every possible source file or mapping.
See [Supported Formats](supported-formats) for the full list of conversions.

| Conversion | Examples and checks |
| --- | --- |
| [Phenopackets to Beacon](pxf2bff) | Individuals and biosamples, including checks against both Beacon schemas. |
| [Beacon to Phenopackets](bff2pxf) | Round trips and parsing with the Phenopackets v2 protobuf model. |
| [Beacon to OMOP](bff2omop) | CSV tables, required fields and data types for OMOP-CDM 5.4 and 5.5. |
| [OMOP to Beacon](omop2bff) | Grouping events by person, resolving concepts and mapping `SPECIMEN` rows to biosamples. |
| [CSV](csv) and [REDCap](redcap) | Mapping source columns and coded values. Each project needs its own review. |
| [CDISC-ODM](cdisc-odm) | REDCap exports and synthetic OpenClinica 1.3.2 and ODM 2.0 snapshots with embedded metadata and repeated groups. |
| [JSON-LD export](json-ld) | Graphs from both Beacon versions and Phenopackets v2, including distinct findings that share a code. |

<details>
<summary>Examples for experimental inputs</summary>

| Input | What the examples cover |
| --- | --- |
| [cBioPortal](cbioportal) | A public DataHub study checked with the cBioPortal validator. We check the resulting Beacon entities and OMOP tables separately. |
| [CDISC Dataset-JSON](dataset-json) | Version 1.1 study data, input structure and participant grouping across SDTM domains. |
| [CDISC Dataset-XML](dataset-xml) | Version 1.0 datasets, references to Define-XML 2.x and the same participant grouping used for Dataset-JSON. |
| [FHIR R4](fhir) | References between resources in generic and official mCODE 4.0 Bundles. |
| [openEHR](openehr) | EHRbase compositions, the resulting Beacon collections and six OMOP tables. |
| [i2b2](i2b2) | Synthetic tables with patient identifiers, observations, concepts and visits. |
| [PCORnet CDM](pcornet) and [Sentinel CDM](sentinel) | Synthetic demographic and clinical tables, including the PCORnet v7 layout. |

</details>
