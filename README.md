<p align="left">
  <a href="https://github.com/cnag-biomedical-informatics/convert-pheno"><img src="https://raw.githubusercontent.com/cnag-biomedical-informatics/convert-pheno/main/docs-site/static/img/CP-logo.png" width="180" alt="Convert-Pheno"></a>
  <a href="https://github.com/cnag-biomedical-informatics/convert-pheno"><img src="https://raw.githubusercontent.com/cnag-biomedical-informatics/convert-pheno/main/docs-site/static/img/CP-text.png" width="500" alt="Convert-Pheno"></a>
</p>
<p align="center">
    <em>A software toolkit for the interconversion of standard data models for phenotypic data</em>
</p>

[![Build and Test](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/build-and-test.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/build-and-test.yml)
[![Coverage Status](https://coveralls.io/repos/github/CNAG-Biomedical-Informatics/convert-pheno/badge.svg?branch=main)](https://coveralls.io/github/CNAG-Biomedical-Informatics/convert-pheno?branch=main)
[![CPAN Publish](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/cpan-publish.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/cpan-publish.yml)
![version](https://img.shields.io/badge/version-0.36-blue)
[![DOI](https://img.shields.io/badge/DOI-10.1016%2Fj.jbi.2023.104558-blue)](https://doi.org/10.1016/j.jbi.2023.104558)
[![Docker Native Multi-Arch](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/docker-build-native.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/docker-build-native.yml)
[![Docker Pulls](https://badgen.net/docker/pulls/manuelrueda/convert-pheno?icon=docker&label=pulls)](https://hub.docker.com/r/manuelrueda/convert-pheno/)
[![Documentation Status](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/documentation.yml/badge.svg)](https://github.com/cnag-biomedical-informatics/convert-pheno/actions/workflows/documentation.yml)
[![License](https://img.shields.io/badge/License-Artistic%202.0-0298c3.svg)](https://opensource.org/licenses/Artistic-2.0)

---

**[💻 Download Desktop](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/latest)** ·
[Installation](https://cnag-biomedical-informatics.github.io/convert-pheno/graphical-interface#install) ·
[Video tutorials](https://cnag-biomedical-informatics.github.io/convert-pheno/video-tutorials) ·
[📘 Documentation](https://cnag-biomedical-informatics.github.io/convert-pheno) ·
[Command line](#command-line)

# Convert-Pheno

Convert clinical and phenotypic records between **Beacon v2 (BFF)**,
**Phenopackets v2 (PXF)** and **OMOP-CDM**. You can also start from CSV,
REDCap, CDISC, FHIR R4, openEHR, cBioPortal, i2b2, PCORnet CDM or Sentinel CDM.
[See supported conversions](https://cnag-biomedical-informatics.github.io/convert-pheno/supported-formats).

## Desktop Application

Start with **Convert-Pheno Desktop** for macOS, Windows or Linux. It runs locally
and includes the conversion engine. No terminal or separate CLI installation is needed.

Try **CSV to Beacon v2** with the built-in example:

1. Choose **CSV** as the source and **Beacon v2** as the target.
2. Select **Load synthetic example**. This loads both the CSV and its mapping file.
3. If the input preview opens, select **Back to conversion**. Check **Create terminology audit** and select **Run conversion**.
4. Open `individuals.json` in **Outputs**. In **Terminology Review**, check which ontology terms matched the CSV values.

<p align="center">
  <a href="https://cnag-biomedical-informatics.github.io/convert-pheno/graphical-interface#terminology-review">
    <img src="docs-site/static/img/desktop-csv-output.png" width="900" alt="Convert-Pheno Desktop showing Beacon individuals and the Excel terminology report generated from the synthetic CSV example">
  </a>
</p>

## Command Line

For scripts and batch conversions, [install the CLI locally](non-containerized/README.md)
or [run it with Docker](docker/README.md). Desktop and the CLI use the same conversion engine.

```bash
convert-pheno -ipxf phenopacket.json -obff individuals.json
convert-pheno -ibff individuals.json -opxf phenopackets.json
convert-pheno -iomop omop-export/ -obff individuals.json --ohdsi-db
```

To write separate Beacon files for individuals, biosamples, datasets and cohorts:

```bash
convert-pheno -ipxf phenopacket.json \
  -obff --entities individuals biosamples datasets cohorts \
  --out-dir bff_out/
```

See the [CLI guide](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-a-command-line-interface)
for commands by input format or run `convert-pheno --help`.

[📓 Google Colab](https://colab.research.google.com/drive/1T6F3bLwfZyiYKD6fl1CIxs9vG068RHQ6?usp=sharing) ·
[📦 CPAN](https://metacpan.org/pod/Convert::Pheno) ·
[🐳 Docker](https://hub.docker.com/r/manuelrueda/convert-pheno/tags)

## For Developers

Use the [Perl module or Python binding](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-a-module)
in your own code, or call the [HTTP(s) API](https://cnag-biomedical-informatics.github.io/convert-pheno/use-as-an-api).

The [test directory](t/README.md) contains example inputs and reference outputs.

## Citation

Rueda, M et al. (2024). *Convert-Pheno: A software toolkit for the
interconversion of standard data models for phenotypic data*. Journal of
Biomedical Informatics. <https://doi.org/10.1016/j.jbi.2023.104558>

## Author

Manuel Rueda, PhD. CNAG: <https://www.cnag.eu>
