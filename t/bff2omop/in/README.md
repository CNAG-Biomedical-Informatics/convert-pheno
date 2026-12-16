# BFF-to-OMOP fixtures

- [individuals.json](individuals.json) contains the first three individuals
  converted from the synthetic [Eunomia SQL export](../../omop2bff/in/omop_cdm_eunomia.sql).
  Their SNOMED codes and visit links test the round trip back to OMOP.
- [local-terms.json](local-terms.json) and [terminology.yaml](terminology.yaml)
  use two invented terms to test mapping overrides.

Desktop uses a [different BFF example](../../bff2pxf/in/individuals.json)
with ten individuals and OPCS4 procedures to test lookup by label.
