# OMOP CDM 5.5

The [tables](in/) describe one synthetic person and one outpatient visit.
They follow the [OHDSI 5.5 field definitions](https://ohdsi.github.io/CommonDataModel/cdm55.html).

- The specimen belongs to visit 41. The export includes the visit detail ID, not the detail table.
- The measurement records a negative result: the source code is LOINC (45878583), while the standard result is SNOMED (9189).
- The observation was recorded on 2026-11-12. Its **value** is a different date, 2021-01-01.

The clinical rows were written for these tests, not taken from Eunomia.
The vocabulary subset comes from Athena-OHDSI. The CDM version concept
(902984) comes from [OHDSI's GiBleed 5.5 archive](https://github.com/OHDSI/EunomiaDatasets/tree/main/datasets/GiBleed).
