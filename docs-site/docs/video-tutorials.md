---
id: video-tutorials
title: Video Tutorials
slug: /video-tutorials
---

Short demonstrations of **Convert-Pheno Desktop**, using synthetic data.

[Watch the Desktop tutorial playlist on YouTube](https://www.youtube.com/playlist?list=PLIMAoZdq9jK0).
You can also visit the
[YouTube channel](https://www.youtube.com/channel/UC1bjHxoYV9uGJaTyd3bZnEA).

## Tutorials

| Video | What it shows |
| --- | --- |
| Overview | Purpose, interfaces and Desktop navigation: conversions, sources, runs, outputs and resources |
| Phenopackets to Beacon | Open Desktop, load an example and inspect individuals and biosamples |
| OMOP to Beacon | Select a folder of OMOP tables, inspect output and find the OHDSI resource controls |
| CSV to OMOP | Load a mapping, review terminology, correct an alias and check the generated tables |

## Video 03: CSV to OMOP

[Download the CSV and both mapping files (ZIP)](/examples/csv-to-omop.zip)

Use the downloaded files instead of **Load synthetic example**. All three
fictional patients have the same misspelling in `Diagnosis`: `Ashtma`.

1. Install [ohdsi.db](graphical-interface#ohdsi-terminology-database) if needed.
2. Unzip the files. Select **CSV → OMOP-CDM**, then open `patients.csv` and `mapping-before.yaml`.
3. Enable **Create terminology audit** and run the conversion.
4. Open **Terminology Review**. Compare **Unique terms** with **All occurrences** to see how many records share the unresolved diagnosis.
5. In **Terminology search**, select `ncit.db` and **Label starts with**. Look up `Asthma` to check the intended label.
6. Add the alias shown in the video or load `mapping-after.yaml`. Run again with the same CSV.

In `CONDITION_OCCURRENCE.csv`, `condition_concept_id` should change from
`0` to `317009` (Asthma) for all three patients. The separate
[omop-csv-validator](https://github.com/CNAG-Biomedical-Informatics/omop-csv-validator)
checks the exported columns and data types, not whether the diagnosis is correct.

For installation and written instructions, see the
[Desktop guide](graphical-interface). The [mapping guide](mapping-files) and
[terminology search guide](terminology-search) explain the settings used in the
CSV tutorial.
