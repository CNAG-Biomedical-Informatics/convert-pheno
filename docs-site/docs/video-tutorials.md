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
| CSV to OMOP | Map text to identifiers and labels, review the matches and check the OMOP tables |

## Video 03: CSV to OMOP

[Download the CSV and both mapping files (ZIP)](/examples/csv-to-omop.zip)

Use the downloaded files instead of **Load synthetic example**. The three
fictional patients have the same diagnosis, written three different ways.

1. Install [ohdsi.db](graphical-interface#ohdsi-terminology-database) if needed.
2. Unzip the files. Select **CSV → OMOP-CDM**, then open `patients.csv` and `mapping-before.yaml`.
3. Enable **Create terminology audit** and run the conversion.
4. Open **Terminology Review**. Switch from **Unique terms** to **All occurrences**. Two different inputs reached the OMOP lookup with the same placeholder, `NCIT:NA0000`.
5. In **Terminology search**, select `ncit.db` and **Label starts with**. Look up `Asthma` to check the intended label.
6. Load `mapping-after.yaml` and run again with the same CSV.

### How the two lookups work

Convert-Pheno first maps the CSV text to a **Beacon (BFF) identifier and label**.
It then uses that pair to find an **OMOP concept**. Both steps happen in one run.
You don't need to save a BFF file.

Here's what happens with `mapping-after.yaml` and the rows in the order shown:

| CSV diagnosis | 1. CSV → BFF (NCIT) | 2. BFF → OMOP (OHDSI) |
|---|---|---|
| `Asthma` | Look up the English label in `ncit.db` | Find the condition concept in `ohdsi.db` |
| `Ashtma` | The alias changes the query to `Asthma`, so Desktop reuses the first match | Reuse the first OMOP match |
| `Asma` | Take the reviewed ID and label from `terms`, without searching NCIT | Reuse the first OMOP match |
| **Result for all three** | **NCIT:C28397** (Asthma) | **317009** (Asthma) |

You could fix the typo `Ashtma` at the source. The Spanish spelling `Asma` is
correct. Assigning it a reviewed term skips **only the NCIT search**.

For CSV to OMOP, **Terminology Review shows step 2**. A cache hit means Desktop
reused an earlier result in this run instead of querying the database again.
To inspect step 1 separately, run CSV to Beacon with the same mapping and audit enabled.

In `CONDITION_OCCURRENCE.csv`, the first patient already had `condition_concept_id`
`317009` (Asthma). The other two should now change from `0` to `317009`. The separate
[omop-csv-validator](https://github.com/CNAG-Biomedical-Informatics/omop-csv-validator)
checks the exported columns and data types, not whether the diagnosis is correct.

For installation and written instructions, see the
[Desktop guide](graphical-interface). The [mapping guide](mapping-files) and
[terminology search guide](terminology-search) explain the settings used in the
CSV tutorial.
