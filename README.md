<p align="center">
  <img src="app/public/convert-pheno-mark.svg" width="144" height="144" alt="Convert-Pheno">
</p>

<h1 align="center">Convert-Pheno</h1>

<p align="center">
  Convert clinical and phenotypic data between <strong>Beacon v2</strong>,
  <strong>Phenopackets v2</strong> and <strong>OMOP-CDM</strong>.
</p>

<p align="center">
  <a href="Changes"><img src="https://img.shields.io/badge/version-1.00-blue" alt="Version 1.00"></a>
  <a href="https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/build-and-test.yml"><img src="https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/build-and-test.yml/badge.svg" alt="Build and Test"></a>
  <a href="https://coveralls.io/github/CNAG-Biomedical-Informatics/convert-pheno?branch=main"><img src="https://coveralls.io/repos/github/CNAG-Biomedical-Informatics/convert-pheno/badge.svg?branch=main" alt="Coverage Status"></a>
  <a href="https://doi.org/10.1016/j.jbi.2023.104558"><img src="https://img.shields.io/badge/DOI-10.1016%2Fj.jbi.2023.104558-blue" alt="DOI"></a>
  <a href="https://opensource.org/licenses/Artistic-2.0"><img src="https://img.shields.io/badge/License-Artistic%202.0-0298c3.svg" alt="License"></a>
</p>

<p align="center">
  <strong><a href="https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/latest">💻 Download Desktop</a></strong> ·
  <a href="#command-line">Command line</a> ·
  <a href="https://cnag-biomedical-informatics.github.io/convert-pheno/video-tutorials">Video tutorials</a> ·
  <a href="https://cnag-biomedical-informatics.github.io/convert-pheno/">📘 Documentation</a>
</p>

<p align="center">
  <a href="https://cnag-biomedical-informatics.github.io/convert-pheno/graphical-interface">
    <img src="docs-site/static/img/desktop-conversion.gif" width="100%" alt="CSV to Beacon in Desktop: follow the mapping, inspect individuals.json and review the NCIT match for asthma.">
  </a>
</p>

## Desktop Application

[Install Desktop](https://cnag-biomedical-informatics.github.io/convert-pheno/download-and-installation#desktop-application)
on macOS, Windows or Linux. Conversions run locally. No separate CLI installation is needed.

Try the example shown above:

1. Choose **CSV** and **Beacon v2**, then **Load example**. It includes the data and the mapping file.
2. Open **Mapping** to see how each column is used. For the diagram, choose **Advanced editor** and **Whole mapping**.
3. Select **Back to conversion**, then **Run conversion**.
4. Open `individuals.json` in **Outputs**. In **Terminology Review**, check how
   `Asthma` matched `NCIT:C28397`.

[View the output screenshot](docs-site/static/img/desktop-csv-output.png) ·
[Desktop guide](https://cnag-biomedical-informatics.github.io/convert-pheno/graphical-interface)

## Supported Conversions

| Input | Output |
| --- | --- |
| Beacon v2 individuals (BFF) | Phenopackets v2 (PXF), OMOP-CDM, CSV, flattened JSON or YAML, JSON-LD or YAML-LD |
| Phenopackets v2 (PXF) | BFF, OMOP-CDM, CSV, flattened JSON or YAML, JSON-LD or YAML-LD |
| OMOP-CDM | BFF, PXF |
| CSV, REDCap, CDISC-ODM Snapshot (including OpenClinica) | BFF, PXF, OMOP-CDM |
| CDISC Dataset-JSON, Dataset-XML with Define-XML | BFF, PXF, OMOP-CDM |
| FHIR R4 (including mCODE 4.0), openEHR, cBioPortal | BFF, PXF, OMOP-CDM |
| i2b2, PCORnet CDM, Sentinel CDM | BFF, PXF, OMOP-CDM |

Convert-Pheno reads and writes **Beacon 2.0.0 and 2.3.0** and **OMOP-CDM 5.4 and 5.5**.
Output defaults to Beacon 2.3.0 or OMOP-CDM 5.4. Choose a version in Desktop's
**Advanced options** or with `--output-version` in the CLI.

See [supported formats](https://cnag-biomedical-informatics.github.io/convert-pheno/supported-formats)
for file requirements and experimental conversions, including
[JSON-LD export](https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld).

## Command Line

For scripts and batch jobs, [install the CLI](non-containerized/README.md)
or [use Docker](docker/README.md). Both use the same conversion engine as Desktop.

Try the [sample Phenopacket](docs-site/static/examples/quickstart-phenopacket.json)
from the repository root:

```bash
convert-pheno -ipxf docs-site/static/examples/quickstart-phenopacket.json \
  -obff individuals.json
```

<details>
<summary>More commands: Beacon to Phenopackets, OMOP input and multiple Beacon entities</summary>

Convert Beacon individuals to Phenopackets:

```bash
convert-pheno -ibff individuals.json -opxf phenopackets.json
```

Convert an OMOP export using the [OHDSI vocabulary database](share/db/README):

```bash
convert-pheno -iomop omop-export/ -obff individuals.json --ohdsi-db
```

Write one file per Beacon entity:

```bash
convert-pheno -ipxf phenopacket.json \
  -obff --entities individuals biosamples datasets cohorts \
  --out-dir bff_out/
```

</details>

[CLI guide](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-a-command-line-interface) ·
[📓 Google Colab](https://colab.research.google.com/drive/1T6F3bLwfZyiYKD6fl1CIxs9vG068RHQ6?usp=sharing) ·
[📦 CPAN](https://metacpan.org/pod/Convert::Pheno) ·
[🐳 Docker](https://hub.docker.com/r/manuelrueda/convert-pheno/tags)

## For Developers

Use the [Perl module or Python binding](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-a-module)
in your code, or call the [HTTP(s) API](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-an-api).
The [test directory](t/README.md) contains example inputs and reference outputs.

## Citation

Rueda, M et al. (2024). *Convert-Pheno: A software toolkit for the
interconversion of standard data models for phenotypic data*. Journal of
Biomedical Informatics. <https://doi.org/10.1016/j.jbi.2023.104558>

## Author

Manuel Rueda, PhD. CNAG: <https://www.cnag.eu>

---

[![CPAN Publish](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/cpan-publish.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/cpan-publish.yml)
[![Docker Native Multi-Arch](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/docker-build-native.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/docker-build-native.yml)
[![Docker Pulls](https://badgen.net/docker/pulls/manuelrueda/convert-pheno?icon=docker&label=pulls)](https://hub.docker.com/r/manuelrueda/convert-pheno/)
[![Documentation Status](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/documentation.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/documentation.yml)
