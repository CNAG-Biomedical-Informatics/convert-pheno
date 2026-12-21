# OMOP input fixtures

## Desktop example

Desktop loads the four semicolon-separated CSV files in this directory.
To reproduce the sample:

1. For `DRUG_EXPOSURE.csv`, take the first 500 drug exposures in the
   [Eunomia](https://github.com/OHDSI/Eunomia) dump (`omop_cdm_eunomia.sql`).
   They refer to 101 people.
2. Include the two synthetic specimens in `SPECIMEN.csv`. Both belong to
   `person_id = 1`, who is not in the drug sample.
3. For `PERSON.csv`, collect the distinct `person_id` values from both files.
   Select the 102 matching rows from the **full** `PERSON` table in dump order.
4. In `CONCEPT.csv`, keep the 67 nonzero concept IDs used by these files,
   including the specimen codes from OHDSI Athena. No `ohdsi.db` is needed.

With streaming off, selecting **individuals** and **biosamples** gives
102 individuals, 500 treatments and 2 biosamples. Every treatment and
specimen links to a person. The 495 drug exposures with a visit ID refer to
438 distinct visits. Only two exposures have a matching visit in the full
dump, so the CSV example omits `VISIT_OCCURRENCE`. The report counts
events without visit details, not missing treatments.

## Other fixtures

- `omop_cdm_eunomia.sql`: Eunomia SQL dump with concept 5001 added.
  The default 500-row limit applies separately to each SQL table.
  Use `--max-lines-sql 0` to read the full tables.
- `gz/`: separate compressed SQL and tab-delimited fixtures for streaming tests.
- `mimic_specimen/`: selected records from the [MIMIC-IV OMOP demo](https://physionet.org/content/mimic-iv-demo-omop/0.9/).
  Birth dates use January 1 of the supplied birth year.
