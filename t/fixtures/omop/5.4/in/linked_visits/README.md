# Desktop OMOP example

These five CSVs come from the [adapted Eunomia dump](../../README.md).
Many drug exposures in Eunomia refer to missing visits or visits for
another person (see [Eunomia #38](https://github.com/OHDSI/Eunomia/issues/38)).
No visits were invented or reassigned.

- Keep a drug exposure only if both `person_id` and `visit_occurrence_id`
  match a visit and the drug start date falls within the visit dates, inclusive.
  Of 67,707 exposures, 165 qualify. They span 150 visits; 15 have two treatments.
- Keep the 150 people with those visits, plus person 1 for the two synthetic
  [specimens](../SPECIMEN.csv). Leave `preceding_visit_occurrence_id` blank
  when the previous visit is outside the subset. SQL nulls become empty cells.
- Include all 23 nonzero concept IDs used here. Twelve came from the dump
  and eleven from the [v0 OHDSI vocabulary](../../../../../../share/db/README)
  (Athena, 29 August 2022).

To rebuild from the repository root, run
`perl scripts/generate-omop-linked-visits.pl`. Only rebuilding requires
`share/db/v0/ohdsi.db`. The example itself uses `CONCEPT.csv`.
