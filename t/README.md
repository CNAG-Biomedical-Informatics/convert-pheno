# Regression Fixtures and Runnable Examples

The [fixtures](fixtures/) are runnable examples and test data. Choose a source
format, then look in `in/` for the data and `out/` for the expected results
by target format and version. Some tests deliberately leave terms unmapped.

## Start with Three Core Routes

Run these commands from the repository root. `--test` removes changing runtime
metadata and `-O` permits replacing an earlier local result.

PXF to BFF:

```bash
bin/convert-pheno \
  -ipxf t/fixtures/pxf/2.0.0/in/pxf.json \
  -obff individuals.json \
  --test -O
```

Reference output: [Beacon 2.3.0 individuals](fixtures/pxf/2.0.0/out/bff/2.3.0/individuals.json)

BFF to PXF:

```bash
bin/convert-pheno \
  -ibff t/fixtures/bff/2.3.0/in/individuals.json \
  -opxf pxf.json \
  --test -O
```

Reference output: [Phenopackets 2.0.0](fixtures/bff/2.3.0/out/pxf/2.0.0/pxf.json)

OMOP CSV tables to BFF:

```bash
bin/convert-pheno \
  -iomop \
  t/fixtures/omop/5.4/in/PERSON.csv \
  t/fixtures/omop/5.4/in/CONCEPT.csv \
  t/fixtures/omop/5.4/in/DRUG_EXPOSURE.csv \
  -obff individuals-omop.json \
  --test -O
```

Reference output: [Beacon 2.3.0 individuals](fixtures/omop/5.4/out/bff/2.3.0/individuals_csv.json)

## Fixture Index

| Input files | Expected outputs or tests |
| --- | --- |
| [Beacon 2.0.0](fixtures/bff/2.0.0/in/) | [PXF, OMOP, CSV, flattened JSON](fixtures/bff/2.0.0/out/) |
| [Beacon 2.3.0](fixtures/bff/2.3.0/in/) | [PXF](fixtures/bff/2.3.0/out/), [OMOP comparison](67-beacon-versions.t) |
| [cBioPortal](fixtures/cbioportal/in/) | [Clinical study tests](37-cbioportal.t) |
| [CDISC Dataset-JSON 1.1](fixtures/dataset-json/1.1/in/) | [BFF, PXF, OMOP](fixtures/dataset-json/1.1/out/) |
| [CDISC Dataset-XML 1.0](fixtures/dataset-xml/1.0/in/) | [BFF](fixtures/dataset-xml/1.0/out/), [PXF and OMOP tests](38-datasetxml.t) |
| [CDISC-ODM 1.3](fixtures/cdisc-odm/1.3/in/), [2.0](fixtures/cdisc-odm/2.0/in/) | [BFF and PXF from ODM 1.3](fixtures/cdisc-odm/1.3/out/), [tests for both versions](36-cdisc-odm.t) |
| [CSV](fixtures/csv/in/) | [BFF, PXF, OMOP](fixtures/csv/out/) |
| [FHIR R4](fixtures/fhir/r4/in/) | [BFF, PXF, OMOP](fixtures/fhir/r4/out/) |
| [i2b2](fixtures/i2b2/in/) | [BFF](fixtures/i2b2/out/) |
| [OMOP CDM 5.4](fixtures/omop/5.4/in/) | [BFF, PXF](fixtures/omop/5.4/out/) |
| [openEHR](fixtures/openehr/in/) | [BFF, PXF](fixtures/openehr/out/) |
| [PCORnet 7.0](fixtures/pcornet/7.0/in/) | [BFF](fixtures/pcornet/7.0/out/) |
| [Phenopackets 2.0.0](fixtures/pxf/2.0.0/in/) | [BFF, CSV, flattened JSON](fixtures/pxf/2.0.0/out/) |
| [REDCap](fixtures/redcap/in/) | [BFF, PXF](fixtures/redcap/out/) |
| [Sentinel](fixtures/sentinel/in/) | [BFF](fixtures/sentinel/out/) |

See [the CLI regression tests](19-cli-regression.t) for the exact commands.

## Run the Suite

```bash
prove -lr t
```

The active suite generates a small indexed OHDSI database from
[`fixtures/ohdsi-concepts.tsv`](fixtures/ohdsi-concepts.tsv). This keeps exact
ontology lookup and OMOP-output tests deterministic without requiring the
optional 2.2 GB database. Tests that exercise the complete Athena database
remain under `xt/`.

For a faster local run on machines with several CPU cores:

```bash
prove -j4 -lr t
```

Generated files are written to temporary directories by the tests. Do not
replace files under `t/fixtures/**/out/` unless a deliberate conversion change has been
reviewed and the expected structure has changed.
