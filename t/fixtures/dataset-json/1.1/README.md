## Provenance

These Dataset-JSON v1.1 documents are project-authored synthetic fixtures.
They were created for Convert-Pheno regression tests and were not copied from
an external study or repository.

The fixtures follow the CDISC Dataset-JSON exchange structure documented at:

- <https://www.cdisc.org/standards/data-exchange/dataset-json>

Each JSON document represents one SDTM domain in the synthetic
`STUDY-JSON-01` study. Together they cover the first-class `DM`, `MH`, `AE`,
`LB`, `VS`, `CM`, `EX`, and `PR` mappings, study-level `TS` metadata, and an
intentionally unmapped `QS` domain used to test source provenance.

All participant identifiers and clinical values are fictional and exist only
for testing.

## Terminology scenarios

The baseline reference output intentionally runs without an optional mapping
file. Term-bearing values without authoritative identifiers therefore use
source-derived `CDISC:` CURIEs; this tests preservation rather than failed
search.

`sdtm_terminology.yaml` exercises the separate reviewed-enrichment path. It
maps test codes to NCIT measurements, not the substances measured. It uses
the reported history label to retain the diabetes subtype. The paired references are described
in the [Beacon 2.0.0 output notes](out/bff/2.0.0/README.md). Fields not covered by that compact
mapping continue to use source-derived identifiers by design.
