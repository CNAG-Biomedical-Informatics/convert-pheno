---
id: graphical-interface
title: Desktop Application
slug: /graphical-interface
---

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

Convert files locally with the **same core engine as the CLI**. Available from
Convert-Pheno 0.35. Participant data stays on your computer.

[Install Desktop](#install) or try the example below. You can also watch the
[video tutorials](video-tutorials).

## First conversion

Try **Beacon v2 to CSV** first. You don't need your own files, a mapping or
an extra database.

1. In **Conversion**, choose **Beacon v2** as the source and **CSV** as the target.
2. Select **Load synthetic example**. The input is ready. To see the original
   records, select **Preview input**, then **Back to conversion**.
3. Check **Output location**. To write the results elsewhere, select **Choose folder...**.
4. Select **Run conversion**. Follow the run in **Runs** on the left.
5. In **Outputs**, open the CSV and compare the identifiers with the input.
   Use **Open containing folder** to find the file or **Save a copy...** to put a copy elsewhere.

![A completed synthetic BFF-to-CSV conversion](../static/img/desktop-output-preview.png)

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

## Install

Download the installer for your operating system and processor from
[GitHub Releases](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases).
The engine and runtime are included; no separate CPAN or Node.js installation is needed.

<Tabs defaultValue="macos">
<TabItem value="macos" label="macOS">

### macOS

Choose the Apple Silicon or Intel DMG to match **About This Mac**. Drag
**Convert-Pheno** into **Applications**, then launch it there.

:::warning[First launch on macOS]
The macOS build is not Apple-notarized. If macOS blocks its first launch, open
**System Settings > Privacy & Security** and approve the application using
**Open Anyway** after attempting to open it.
:::

</TabItem>
<TabItem value="windows" label="Windows">

### Windows

Download and run `convert-pheno-windows-x86_64-setup.exe`,
then open Convert-Pheno from the Start menu. An unsigned installer may trigger
SmartScreen; check the download source before selecting **More info > Run anyway**.

</TabItem>
<TabItem value="linux" label="Linux">

### Linux

Choose `linux-x86_64` for Intel/AMD or `linux-aarch64` for ARM64. For example:

```bash
chmod +x convert-pheno-linux-x86_64.AppImage
./convert-pheno-linux-x86_64.AppImage
```

:::warning[Older Linux systems]
Build baselines are Ubuntu 22.04 for x86_64 and Ubuntu 24.04 for ARM64.
AppImages still depend on the host's glibc. If an older installation reports
`GLIBC_x.xx not found`, use a compatible OS or the
[containerized CLI](download-and-installation/docker-based).
Do not replace system glibc manually.
:::

</TabItem>
</Tabs>

<details className="alert alert--info">
<summary><strong>Optional checksum verification</strong></summary>

Download `SHA256SUMS` from the same release as the installer. Run the command
for your platform, replacing `FILE` with the installer filename:

| Platform | Command |
|---|---|
| Linux | `sha256sum FILE` |
| macOS | `shasum -a 256 FILE` |
| Windows PowerShell | `Get-FileHash FILE -Algorithm SHA256` |

Compare the result with the matching filename in `SHA256SUMS`. Checksums detect
damaged or changed downloads; they do not replace code signing.

</details>

<details className="alert alert--info">
<summary><strong>Where Desktop stores application data</strong></summary>

Convert-Pheno Desktop stores run history, generated outputs, its engine log,
settings, and the default resource folder separately from the application:

- **Linux:** `~/.local/share/org.cnag.convert-pheno/` (or `$XDG_DATA_HOME/org.cnag.convert-pheno/` when configured)
- **macOS:** `~/Library/Application Support/org.cnag.convert-pheno/`
- **Windows:** `%LOCALAPPDATA%\org.cnag.convert-pheno\`

If you choose another resource folder, `ohdsi.db` is stored there instead.
Saved `.cpheno` projects and their `.cpheno.data` folders stay in the location
you choose. Original input files remain external and are not modified. Quit the
app before manually removing its application-data folder.

</details>

### Update or uninstall Desktop

Quit Convert-Pheno before updating. Replace the app in **Applications** on
macOS, run the newer setup executable on Windows, or replace the AppImage on
Linux.

To uninstall, delete the AppImage on Linux, remove Convert-Pheno from
**Applications** on macOS, or run the Convert-Pheno uninstaller from the Windows
Start menu or **Settings > Apps > Installed apps**.

On Windows, the uninstaller asks whether to **Delete app data**. Leave this
unchecked to preserve settings and run history for a later reinstall. Select it
only when you also want to remove generated outputs and resources in
`%LOCALAPPDATA%\org.cnag.convert-pheno\`. The separately selected resource
folder, saved projects, and original inputs are not removed.

On Linux and macOS, uninstalling the application leaves the application-data
folder listed above in place. Delete it manually only when you also want to
reset local settings and history.

:::caution[Save before removing application data]
Deleting application data permanently removes its local run history and
application-managed outputs. Save projects and copy required outputs first.
:::

## Projects

Use **File > Save Project** and **Open Project...** to keep and reopen a setup.
Keep the **`.cpheno` file and `.cpheno.data` folder together**. Examples, pasted
JSON, and edited mappings are preserved; external inputs are referenced, not
duplicated. Locate them again if they move.

The project name appears in the window title; `*` marks unsaved changes.
Opening or closing a project prompts you to save or discard changes.

## Conversion options

Open **Advanced options** under **Configure output**. Only settings relevant
to your route appear.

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
| **Terminology search** | Exact, mixed, or fuzzy; similarity controls appear for mixed/fuzzy |
| **OMOP processing limit** | Limit participants in non-streaming processing and rows per table in SQL imports; `0` means unlimited |
| **OMOP input tables** | Choose tables, or leave empty for all supported tables |
| **Use installed OHDSI vocabulary** | Use the installed database instead of the input CONCEPT table |
| **Stream OMOP input** | Reduce memory use and write line-delimited JSON for supported BFF entities |

OMOP also accepts a **Custom exposure concepts** file; otherwise the supplied
list is used. See [Mapping Files](mapping-files#compact-dataset-and-cohort-metadata)
for dataset metadata and [Terminology Search](terminology-search) for matching.

![OMOP advanced options and optional metadata and exposure files](../static/img/desktop-advanced-options.png)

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

In Desktop 0.36 or later, choose **CSV → Beacon v2** and **Load synthetic example**.
This loads both the CSV and its mapping. Open **Mapping → Columns** to see
which Beacon fields use each CSV column.

![Source columns, mapping actions and Beacon destinations](../static/img/desktop-mapping.png)

Select **PatientId** and open **Rule details**. This example combines
`PatientId` and `EventName` to make the individual ID.

![PatientId and EventName mapped to individuals.id](../static/img/desktop-mapping-rules.png)

**Columns**, **Rule details** and **YAML** edit the same draft. Use YAML for
shared rules and settings not shown in the form. Undo and redo work across views.

### Check a draft before a full run

- **Check mapping** checks the rules and available column names. It does not convert records or verify terminology matches.
- **Test sample** converts up to five rows to Beacon individuals, including terminology lookups. Select a database in the results to investigate a match.

For a terminology rule, set **Match by** to **Label** or **Exact ID**.

When a value belongs to one editable rule, **Use label** or **Use ID**
changes the lookup for that value. **Save term** keeps both the ID and
label without searching next time. Select **Apply to draft** and test again.
See [Mapping Files](mapping-files#from-search-to-a-reviewed-mapping) for examples.

Select **Check mapping** after editing. The next conversion uses the checked
draft. **Save as...** writes a separate mapping file for reuse.

## Output folders and run history

:::info[Background conversions, including long-running jobs]
Conversions run **asynchronously**, so you can continue using the app while a
job processes your data. Follow its status in **Runs**, inspect earlier results,
or queue another conversion. By default, jobs execute **one at a time**. In
**Settings → Maximum concurrent jobs**, you can allow more conversions to run
simultaneously. Each conversion generally uses one CPU core, and running more
jobs is limited to the detected logical CPU count (up to 16). Running more
jobs also needs more memory; this setting does not reserve CPU cores.
Lowering the limit lets active jobs finish before starting more queued work.
**Keep the app open** until your jobs finish.
:::

Each run writes to its own folder.

Use a run's three-dot menu to cancel it, **Delete from history** (keep files),
or **Delete run and output files**. The **Runs** menu offers bulk deletion.
These actions never delete original inputs.

## Inspecting output

Switch between **Table** and **Text / JSON**. Select **View details** for nested
values; copy icons copy displayed text. OMOP concept-ID cells offer a read-only
lookup in the installed OHDSI database.

**Compare** shows run settings, output filenames, and audit counts, not
record-by-record differences. Resize or collapse the left navigation as needed;
choose light/dark themes in **Settings**.

## OHDSI terminology database

In **Resources**, choose the resource folder, then **Download and install**.
The app downloads, verifies, and installs `ohdsi.db`. Keep it open until finished.
Already have the file? Use **Install from file**.

![Resources page with the OHDSI download and installation controls](../static/img/desktop-resources.png)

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

Check **Create terminology audit** before converting. Synthetic examples
enable it automatically when available. Open **Terminology Review** on the
completed run; **Unique terms** groups repeated decisions across individuals.

### Check a term in the CSV example

Choose **CSV → Beacon v2** and **Load synthetic example**. The example loads
both the data and its mapping. Select the CSV under **Sources** to inspect it:

![Synthetic CSV input with participant and visit columns](../static/img/desktop-csv-input.png)

Select **Back to conversion**, then **Run conversion** with **Create terminology audit** checked.
**Outputs** contains the converted individuals and the Excel report:

![Beacon individuals and audit files produced by the same CSV conversion](../static/img/desktop-csv-output.png)

Open **Terminology Review** and find `Asthma`. Select **Evidence** to see
which query matched `NCIT:C28397`. If the same term occurs in many records,
use **Unique terms** to review it once.

![Terminology decisions from the same synthetic CSV conversion](../static/img/desktop-terminology-review.png)

The preview is limited. **Save Excel report...** exports the complete report.
For mapping corrections, edit **Mapping**, select **Check mapping**,
then rerun. **Save as...** saves the edited mapping separately.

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
Try a synthetic example first. Do not attach participant data or screenshots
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
