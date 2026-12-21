# Beacon 2.0.0 fixtures

- [in/individuals.json](in/individuals.json) contains ten individuals from the
  [CINECA synthetic cohort](https://github.com/CNAG-Biomedical-Informatics/beacon2-cbi-tools/tree/main/CINECA_synthetic_cohort_EUROPE_UK1/current).
  Its OPCS4 procedures test lookup by label.
- [in/roundtrip/individuals.json](in/roundtrip/individuals.json) contains the
  first three individuals converted from the synthetic
  [Eunomia SQL export](../../omop/5.4/in/omop_cdm_eunomia.sql).
  Their SNOMED codes and visit links test the round trip back to OMOP.
- [in/local-terms.json](in/local-terms.json) and [in/terminology.yaml](in/terminology.yaml)
  use two invented terms to test mapping overrides.
