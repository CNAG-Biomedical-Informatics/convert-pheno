# OMOP CDM 5.4 fixtures

The [SQL dump](in/omop_cdm_eunomia.sql) is a **Convert-Pheno adaptation**
of [Eunomia](https://github.com/OHDSI/Eunomia) 5.3.1, not an official OHDSI
5.4 dataset. It uses the [OMOP 5.4 schema](https://ohdsi.github.io/CommonDataModel/cdm54.html).
The 2,694 people, clinical values and row order are unchanged.

## Desktop example

Desktop loads the five CSVs in [`in/linked_visits/`](in/linked_visits/).
The [selection procedure](in/linked_visits/README.md) keeps 165 treatments
linked to 150 visits. With streaming off, expect 151 individuals and 2 biosamples.

## Regression example without visits

The four CSVs directly under [`in/`](in/) test conversion without a visit table.
To reproduce them:

1. For `DRUG_EXPOSURE.csv`, take the first 500 drug exposures in the
   Eunomia dump (`omop_cdm_eunomia.sql`).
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

## Rebuild the SQL fixture

The [migration](../../../../scripts/generate-eunomia-54.pl) reads the original
dump from tag `0.36`, including the extra concept 5001. It applies the
[5.3 to 5.4 changes](https://ohdsi.github.io/CommonDataModel/cdm54Changes.html)
by column name. It renames visit fields, leaves new optional fields null
and creates empty episode tables. The two obsolete tables were empty.
`CDM_SOURCE` records the new version and links to concept 756265 in `CONCEPT`.
The original vocabulary and incomplete visit references are unchanged.

From the repository root, with tag `0.36` available:

```bash
curl -fsSL https://raw.githubusercontent.com/OHDSI/CommonDataModel/v5.5.0/inst/ddl/5.4/postgresql/OMOPCDM_postgresql_5.4_ddl.sql \
  -o OMOPCDM_postgresql_5.4_ddl.sql
perl scripts/generate-eunomia-54.pl OMOPCDM_postgresql_5.4_ddl.sql t/fixtures/omop/5.4/in
```

Both SQL files contain the same data. The default 500-row limit applies
separately to each SQL table. Use `--max-lines-sql 0` for the full dump.

## Other fixtures

- `in/gz/`: the compressed SQL dump and separate tab-delimited fixtures for streaming tests.
- `in/mimic_specimen/`: selected records from the [MIMIC-IV OMOP demo](https://physionet.org/content/mimic-iv-demo-omop/0.9/).
  Birth dates use January 1 of the supplied birth year.
