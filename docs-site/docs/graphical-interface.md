---
id: graphical-interface
title: Desktop Application
slug: /graphical-interface
---

Use Desktop to convert files, edit mappings and inspect results on your computer.
It uses the **same conversion engine as the CLI**.

import Link from '@docusaurus/Link';
import DocFigure from '@site/src/components/DocFigure';

<div id="install">
  Install Desktop for{' '}
  <Link id="macos" to="/download-and-installation?platform=macos#desktop-application">macOS</Link>,{' '}
  <Link id="windows" to="/download-and-installation?platform=windows#desktop-application">Windows</Link> or{' '}
  <Link id="linux" to="/download-and-installation?platform=linux#desktop-application">Linux</Link>.{' '}
  <Link id="update-or-uninstall-desktop" to="/download-and-installation#update-or-uninstall-desktop">Update or uninstall Desktop</Link>.
</div>

Start with the example below or follow the [Desktop video tutorials](video-tutorials).

## First conversion

Try **Beacon v2 to CSV** first. You don't need your own files, a mapping or
an extra database.

1. In **Conversion**, choose **Beacon v2** as the source and **CSV** as the target.
2. Select **Load example**. The input is ready. To see the original
   records, select **Preview input**, then **Back to conversion**.
3. Check **Output location**. To write the results elsewhere, select **Choose folder...**.
4. Select **Run conversion**. Follow the run in **Runs** on the left.
5. In **Outputs**, open the CSV and compare the identifiers with the input.
   Use **Open containing folder** to find the file or **Save a copy...** to put a copy elsewhere.

<DocFigure src="/img/desktop-output-preview.png" alt="A completed synthetic BFF-to-CSV conversion" />

<details>
<summary>Where the examples come from</summary>

The Beacon example uses synthetic data. REDCap and CDISC-ODM show the same
36 visits from eight fictional participants. The cBioPortal example comes from the public
[`acyc_mgh_2016` study](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/t/fixtures/cbioportal/in/acyc_mgh_2016/README.md).

</details>

## Use your own files

Choose the source and target first. **Add your input** lists the files for
that conversion. Use **Browse...** for each required file.

| Starting with | What to select |
|---|---|
| Phenopackets | Choose a JSON file or **Paste JSON**. For Beacon output, select **biosamples** as well as **individuals** if you need both collections. |
| OMOP-CDM | Choose a SQL export, a ZIP archive or **Folder...** for CSV tables. To produce Beacon biosamples, include the `SPECIMEN` table. |
| CSV or REDCap | Select the data file and any required dictionary. Load a mapping or [create one from your columns](#editing-a-mapping). |

Select a file under **Sources** to inspect it. Select a previous run under
**Runs** to see its results. **Conversion** takes you back to the current setup.

## Projects

Use **File > Save Project** and **Open Project...** to keep and reopen a setup.
Keep the **`.cpheno` file and `.cpheno.data` folder together**. Examples, pasted
JSON, and edited mappings are preserved; external inputs are referenced, not
duplicated. Locate them again if they move.

The project name appears in the window title; `*` marks unsaved changes.
Opening or closing a project prompts you to save or discard changes.

## Conversion options

Open **Configure output → Advanced options**. The settings depend on the
input and output formats.

For [Beacon input](bff#bff-as-input), **Auto-detect** accepts both versions.
**Report** and **Outputs** show how the version was identified, for example
**Beacon 2.0.0 (inferred from `measures`)**. This is not a warning.

For **OMOP to Beacon**, leave **OMOP input version** on **Auto-detect** to
read the [export](omop-cdm#omop-as-input). **Beacon output version** shows
**2.3.0 (default)** or the version in your mapping, for example **2.0.0 (mapping)**.
If you [choose a version](bff#bff-as-output) yourself, it must match the mapping.
After the run, **Outputs** shows the version used even if you turned off the report.

**Converting OMOP to Beacon with a dataset ID?** Load the
[small metadata mapping](mapping-files#compact-dataset-and-cohort-metadata) under
**Dataset and cohort metadata**. Enable **Include datasetId in records** only
when your backend also requires that field on individuals and biosamples.

<details>
<summary>Provenance, datasetId, terminology, and OMOP settings</summary>

| Setting | Purpose |
| --- | --- |
| **Include source provenance** | Keep or omit original source-field copies in `info`; mapped fields remain |
| **Include datasetId in records** | Copy `beacon.datasets.defaults.id` to individuals and biosamples for backends requiring this non-standard extension; off by default |
| **Default vital status** | PXF status used when the source has none |
| **Conversion report** | Count records and check selected fields, terms and record relationships in each supported step |
| **Terminology search** | Exact, mixed, or fuzzy; similarity controls appear for mixed/fuzzy |
| **OMOP processing limit** | Limit participants in non-streaming processing and rows per table in SQL imports; `0` means unlimited |
| **OMOP input tables** | Choose tables, or leave empty for all supported tables |
| **Use installed OHDSI vocabulary** | Use the installed database instead of the input CONCEPT table |
| **Stream OMOP input** | Reduce memory use and write line-delimited JSON for supported BFF entities |

OMOP also accepts a **Custom exposure concepts** file; otherwise the supplied
list is used. See [Mapping Files](mapping-files#compact-dataset-and-cohort-metadata)
for dataset metadata and [Terminology Search](terminology-search) for matching.

<DocFigure src="/img/desktop-advanced-options.png" alt="OMOP input version, Beacon output version and optional files in Advanced options" />

</details>

## Editing a mapping

For CSV and REDCap, the mapping tells Desktop which columns to use for each
Beacon field. You can start with your own file or explore the built-in example.

### Create a mapping from your columns

1. Add your CSV or REDCap data under **Conversion** and select **Create mapping**.
2. Enter a **Project ID** for the mapping. For **Individual ID** and **Sex**,
   choose the corresponding columns in your file.
3. If each row represents a visit, choose **Visit ID** to combine the person
   and visit identifiers. Leave it empty for one record per person.
4. Select **Create draft**. The initial rule looks up sex labels in NCIT.
   Check how your values are interpreted before converting the full file.

### Follow a field from input to output

Choose **CSV → Beacon v2** and **Load example**.
This loads both the CSV and its mapping. Open **Mapping** to see
which Beacon fields use each CSV column.

<DocFigure src="/img/desktop-mapping.png" alt="Source columns, mapping actions and Beacon destinations" />

Select **PatientId** and open **Rule details**. The example combines
`PatientId` and `EventName` to make the individual ID.

<DocFigure src="/img/desktop-mapping-rules.png" alt="PatientId and EventName mapped to individuals.id" />

<details>
<summary>See all the rules in one diagram</summary>

In **Advanced editor → Rule details**, change **Input column** to **Whole mapping**.
Choose **Diagram** to follow the connections or **Table** to read the rules.

<DocFigure src="/img/desktop-mapping-diagram.png" alt="Whole mapping with source columns, actions and Beacon destinations" />

**YAML** shows the same draft as text. **Back to columns** returns to the
source fields. Undo and redo work across views.

</details>

### Check a draft before a full run

- **Validate mapping** checks the rules and available column names without converting rows.
- **Preview conversion** also converts up to five CSV or REDCap rows to Beacon individuals. It does not write output files.

<details>
<summary>Check the sample results and adjust a terminology rule</summary>

<DocFigure src="/img/desktop-mapping-preview.png" alt="Sample results showing the input values and what the mapping did with them" />

Select a database in the results to investigate a match. Set **Match by** to
**Label** or **Exact ID**.

When a value belongs to one editable rule, **Use label** or **Use ID**
changes the lookup for that value. **Save term** keeps both the ID and
label without searching next time. Select **Apply to draft** and preview again.
See [Mapping Files](mapping-files#from-search-to-a-reviewed-mapping) for examples.

</details>

After either action succeeds, the next conversion uses the checked draft.
**Save as...** writes a separate mapping file for reuse.

## Output folders and run history

:::info[Long conversions run in the background]
**Keep Desktop open** until the run finishes. You can inspect earlier results
or queue another conversion. Follow progress under **Runs**.

By default, Desktop runs one job at a time. To run several at once, use
**Settings → Jobs → Maximum concurrent jobs**. Each extra job needs more memory.
:::

Each run writes to its own folder. Choose **Settings → Project output folder**
to change where this project's next runs are saved. Existing files stay in place.

Use a run's three-dot menu to cancel it, **Delete from history** (keep files),
or **Delete run and output files**. The **Runs** menu offers bulk deletion.
These actions never delete original inputs.

## Inspecting output

In **Input** or **Outputs**, choose **Records** to browse JSON fields or
**Diagram** to follow a branch, such as a disease and its code. Use the expand
icon for a larger diagram. **Text / JSON** shows the original preview text.

<details>
<summary>Browse a Beacon record as a diagram</summary>

<DocFigure src="/img/desktop-record-diagram.png" alt="Expanded diagram of the first CSV example record with diseases, treatments and measurements" />

</details>

In **Table**, select **View details** to inspect a nested value. Drag the
inspector's left edge to resize it. Select an OMOP concept ID to look it up
in the installed OHDSI database.

**Compare** shows run settings, output filenames, and audit counts, not
record-by-record differences. Resize or collapse the left navigation as needed;
choose **Light**, **Dark** or **System** in **Settings → Appearance**.

## Data flow

Open **Data flow** to see how records move from input to output.
For example, openEHR to OMOP uses Beacon v2 (BFF) as its **internal target**.
The intermediate record stays in memory. No BFF file is written.

<DocFigure src="/img/desktop-data-flow.png" alt="Four openEHR compositions grouped into one Beacon individual and then written to OMOP tables" />

The drawing shows how records are grouped. CSV and REDCap produce one Beacon
individual per mapped row, so two visits for one person can produce two objects.
OMOP groups events by `person_id` unless you enable [streaming](omop-cdm#memory-and-streaming).

For a completed run, select **View report** beside a step to see its checks.

## Conversion report

Open **Report** after converting to Beacon, Phenopackets or OMOP-CDM.
If the conversion goes through Beacon, you'll see both steps. The report
shows the schema version for Beacon or OMOP files written to disk.

Select a count under **Review first** to see just the entries to check in
that step. Select **All** to see the rest. **Info** rows explain what the
conversion did. Try **openEHR to OMOP-CDM**:

1. **openEHR to Beacon** groups four compositions into one individual.
   Open **Records → Skipped entries** to see which entries lacked a required
   value or had no event mapping.
2. In **Beacon to OMOP**, open **Records → Excluded by rule**. Four of the
   seven findings were marked absent, so only three became `OBSERVATION` rows.

<DocFigure src="/img/desktop-conversion-report.png" alt="Desktop report summarizing both steps of the openEHR to OMOP example" />

| View | What to look for |
| --- | --- |
| **Records** | How many entries were read, written, excluded by a rule or skipped. **Partial results** lists any OMOP tables or individuals cut short by a processing limit. |
| **Fields** | Select **Defaulted** to see where a placeholder was used. **Source only** means a value survives in the original data attached to the record but has no separate Beacon field. |
| **Terminology** | How often a lookup succeeded. Repeated terms count each time. Source codes, local IDs and terms assigned in the mapping file don't count as lookups. |
| **Person IDs / People and visits** | Three measurements for one person count as three person ID checks. Visit IDs are checked separately. |
| **Visit information** | When converting Beacon to Phenopackets, this row appears only for entries with `_visit`. It counts omitted visit links, not distinct visits. |

**Input** and **Written** can differ without losing data. In the PCORnet
example, one `VITAL` row produces four measurements. The i2b2 example has a
modifier row that describes an existing event, so it appears under **Excluded by rule**.

In the openEHR example, compare the values in **Fields**. The measurement
timestamp `2014-02-05T12:54:54` became `2014-02-05` (**Transformed**).
The missing onset date became `1900-01-01` (**Defaulted**).

<details>
<summary>See the input and output values in Fields</summary>

<DocFigure src="/img/desktop-report-fields.png" alt="The OMOP measurement date comes from a timestamp. The missing onset date defaults to 1900-01-01." />

</details>

Built-in examples show these values automatically. For your own files, select
**Configure output → Keep field examples in Report** before running.
Desktop keeps one example per check where available (up to 200 per run)
in local run history. **Examples can include patient identifiers.**

In the example, **2 of 16** term occurrences matched a standard OMOP concept.
Open **Terminology → Unresolved** in the second step. With **Create terminology
audit** enabled, select **Review term** beside a source label to see the lookup.
**Back to report** returns to the same row and filter.

Repeated terms share a row. **Count** shows how often the term occurred.
If the preview shows only one example for a group, open **Terminology Review →
Save full Excel report** for every lookup.

**Conversion report** is on by default in **Advanced options**.
`conversion-report.json` contains counts and field names, not patient values.
The report checks selected fields. Use it to [review your mapping](development-validation#reviewing-a-mapping)
against a few known records, not as proof that the mapping is correct.

## OHDSI terminology database

In **Resources**, check **Resource folder**. To use another location, expand
it and select **Change folder...**. Under **Athena OHDSI vocabulary**, select
**Download and install**.
The app downloads, verifies, and installs `ohdsi.db`. Keep it open until finished.
Already have the file? Use **Install from file**.

<DocFigure src="/img/desktop-resources.png" alt="Resources page with the OHDSI download and installation controls" />

The folder is remembered. Changing it does not move existing files; wait for
active downloads and conversions to finish first.

## Search local terminology databases

Open **Terminology search** in the left panel. You can search without
starting a conversion. Try selecting `ncit.db` under **Local databases**:

1. Set **Match by** to **Label starts with**, enter `asthma` and select **Search**.
2. Switch to **Exact code** and search for `NCIT:C28397` to check that specific entry.

Use **Databases** to search several installed vocabularies at once. For a
numeric OMOP identifier, select only `ohdsi.db` and choose **OMOP concept ID**.
Searching here does not change your mapping or previous results.

## Terminology review

Check **Create terminology audit** before converting. Bundled examples
enable it automatically when available. Open **Terminology Review** on the
completed run; **Unique terms** groups repeated decisions across individuals.

### Check a term in the CSV example

Choose **CSV → Beacon v2** and **Load example**. The example loads
both the data and its mapping. Select the CSV under **Sources** to inspect it:

<DocFigure src="/img/desktop-csv-input.png" alt="CSV example with participant and visit columns" />

Select **Back to conversion**, then **Run conversion** with **Create terminology audit** checked.
In **Outputs**, open `individuals.json` and select **View details** in the first
`diseases` cell. The inspector shows the code and label for each diagnosis.
The Excel audit is under **Reports**.

<DocFigure src="/img/desktop-csv-output.png" alt="Beacon individuals and the first person's diagnoses, including Asthma (NCIT:C28397)" />

Open **Terminology Review** and find `Asthma`. Select **Evidence** to see
which query matched `NCIT:C28397`. If the same term occurs in many records,
use **Unique terms** to review it once.

<DocFigure src="/img/desktop-terminology-review.png" alt="Evidence for Asthma: an exact NCIT label match used for four occurrences" />

For OMOP output, **Used source ID** in **Report → Fields** means the label
exceeded 50 characters. In **Terminology Review**, open **Evidence** for the
full label. In Excel, hover over the `source_label` cell to read the note.

### Correct a value and compare runs

After converting CSV or REDCap to Beacon or Phenopackets, open the latest
run and select **Evidence → Search & edit mapping**. For example, if your
dictionary says `LOCAL-A` means asthma, search for `Asthma` in `ncit.db`
and check the ID.

- **Use label** or **Use ID** changes what the rule looks up on the next run.
- **Save term** assigns the ID and label directly, without repeating that lookup.

Select **Apply to draft**. The change applies to every occurrence of that
value in the selected rule. You can undo it before choosing **Check & rerun**.
The original files and results stay intact. To keep a separate mapping file,
choose **Mapping → Save as...**.

In **Outputs**, select **Compare with original run**. Counts cover both
full runs. The table pairs only decisions visible in both previews.
Use **Save Excel report...** in each run for the complete audits.

If more than one rule could match, edit the rule in **Mapping** instead.
For OMOP output, the audit shows the OHDSI lookup. To review the source
values first, run the same mapping with **Beacon v2** as the target.

<details>
<summary>What do the review actions mean?</summary>

- **Source fallback:** a source-derived term was retained without a lookup.
- **Review mapping:** the label matched an inactive or non-standard OMOP concept.
  Open **Evidence** to see possible replacements. **Inspect suggestion** opens
  the suggested ID in terminology search without changing the output.
- **Unresolved:** a lookup found no accepted match; review the fallback or mapping.
- **Preserved:** source text was deliberately retained without needing a lookup.

For example, geographic origin is not an OMOP ethnicity concept. An OMOP concept
ID of `0` alone does not prove a failed search.
See [Terminology Search](terminology-search) for decision details.

</details>

<details>
<summary>Reporting a problem</summary>

Include the app version, operating system, processor, failed step, and error.
Try a bundled example first. Do not attach participant data or screenshots
containing sensitive records.

</details>

<details>
<summary>Development: run from source</summary>

With Node.js 24, Rust 1.86, Tauri's platform libraries, Perl, and Convert-Pheno's
dependencies installed:

```bash
cd app
npm ci
npm run desktop
```

</details>

The [original Web App](https://convert-pheno.cnag.cat/) is a legacy demonstration,
not this desktop application, and does not reflect current conversion support.
