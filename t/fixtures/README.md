# Conversion fixtures

Start with the input format. For example, [OMOP 5.4](omop/5.4/) has:

- [`in/`](omop/5.4/in/): the files used by the tests and Desktop examples.
- [`out/bff/2.3.0/`](omop/5.4/out/bff/2.3.0/): default Beacon output.
- [`out/bff/2.0.0/`](omop/5.4/out/bff/2.0.0/): output with `--output-version 2.0.0`.
- [`out/pxf/2.0.0/`](omop/5.4/out/pxf/2.0.0/): expected Phenopackets output.

The [5.4 SQL fixture](omop/5.4/) adapts Eunomia 5.3.1 to the 5.4 schema.
The [5.5 example](omop/5.5/) tests source codes, date values and specimen visits.

Versions identify the data models under test. The README next to the inputs
describes their origin. Formats without a specific version, such as
[CSV](csv/), go straight to `in/` and `out/`. Each output directory contains
its own references. Tests never fall back to another version.

See the [example commands](../README.md). If a script uses paths like
`t/omop2bff/in/`, the [0.36 tag](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/tree/0.36/t)
has the previous layout.

## Shared test data

`ohdsi-concepts.tsv` is the minimal exact-match subset of the Athena-OHDSI
concept table required by the active regression suite. Tests generate a
temporary indexed `ohdsi.db` from this text file, so active CI does not depend
on the optional 2.2 GB database.

Labels that exercise fallback behavior are intentionally absent. Extended
tests under `xt/` continue to use the complete database when it is available.

`http-omop-request.json` is a compact table-oriented OMOP request used to test
the shared HTTP conversion service. It is synthetic and contains no participant
data from a real study.
