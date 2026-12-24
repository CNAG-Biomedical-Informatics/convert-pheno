# Convert-Pheno Desktop

The graphical interface runs **only in Tauri**, including during development.
There is no browser application or browser preview. Vite compiles the interface
into local assets; Tauri loads those assets without a frontend HTTP server.

## Development

Install the repository's Perl dependencies, Node.js 24, Rust 1.90 and the
native Tauri build prerequisites for your platform. Then, from this directory:

```sh
npm install
npm run desktop
```

This builds the interface and opens the native application. After changing
frontend code, restart this command to rebuild the embedded assets.
The development command enables Tauri's `custom-protocol` feature so the
executable contains the interface. Do not use `tauri dev` for this workflow:
it can compile a temporary development-server address into the executable,
which then fails to load its interface when launched on its own.

The development application starts the repository's Mojolicious API using the
installed Perl interpreter. It selects a loopback port and generates credentials
for that session. Native file dialogs authorize file handles through the API;
conversion logic remains in Perl. Closing the application stops its engine and
active worker. Run history is stored in the platform application-data directory.

## Appearance And Menus

The Desktop toolbar, About dialog and repository README use
`public/convert-pheno-mark.svg`. After editing it, run `npm run icons` here to
regenerate the native icons and the PNG used by the documentation site.

Settings > Appearance offers Light, Dark, and System themes, plus visibility
controls for the explorer, inspector, and task panel. Preferences persist on this
device. Project output folder applies only to the current project.
Open Settings from the application menu on macOS or the Edit menu elsewhere.

File, Edit, View, Conversion, and Help are native menus. Standard editing commands
act on the focused editor. Open/save project and run shortcuts use Command on
macOS and Control on Windows/Linux.

## Projects

File offers New Project, Open Project, Save Project, Save Project As and Close
Project. A `.cpheno` file records conversion settings, input references, output
destination and run IDs. A companion `.cpheno.data` folder holds pasted data,
bundled example files and mapping edits, including unfinished edits. Keep both
together. Large external input files are referenced, not copied; their paths are
relative to the project where possible. This is not a portable dataset archive.

Opening a trusted project authorizes its referenced inputs through the native
API. Missing files are listed with Locate missing file; missing companion text
is reported rather than silently dropped. Unvalidated mapping edits still need
Validate and use copy before conversion. Saving does not validate or run data.

An asterisk marks unsaved changes. New, Open, Close and Quit offer Save, Discard
or Cancel when needed. Cancelling a save or encountering a save error leaves
the current project intact. Project changes do not stop jobs or hide global run
history. Quitting with queued or running jobs requires a separate confirmation.
Run IDs refer to history on this computer; output files remain in their existing
locations. Saves use new companion snapshots and atomically replace the project
manifest, keeping previous snapshots intact.

## Runs And Output Files

Start the conversion from Review and convert, below its configuration summary,
or use the native Conversion menu. Data flow shows the steps for the selected
route. Report shows record counts, field changes, terminology decisions and
any person or visit checks. The report is enabled by default where available.
Choose Configure output > Keep field examples in
Report to see sample input and output values. These may include identifiers
and stay in local run history, not in the JSON report. Built-in examples
enable this option automatically. With a terminology audit, select Review
terms next to an outcome to inspect its decisions, then Back to report.

Completed runs show the output file count, total size and warning count, and
automatically preview the first data file. The toolbar identifies the selected
run while inspecting results; returning to Conversion restores the draft context.

The Runs sidebar keeps the active job first, followed by queued jobs and history.
Queued runs display their queue position. Filter by conversion, run ID, status,
or source filename. One conversion runs at a time by default. Change the limit
in Settings > Jobs.

Each run has its own controls. Cancel a running conversion, remove a queued one,
or cancel all pending runs without stopping the active conversion. These actions
ask for confirmation. Each run has a three-dot actions menu with icons.
Completed runs offer Open output folder. Delete from history hides a finished
run from the list, including after restarting the app; source files and generated
outputs remain on disk. Delete run and output files permanently removes the run
and its generated output folder after confirmation; original inputs and copies
saved elsewhere remain untouched. Unexpected files in the output folder block
deletion, as do active runs using those outputs. Cancel active or queued runs
before deleting their entry.
The toolbar and native Runs menu also offer bulk history or disk deletion. Bulk
disk deletion includes finished runs previously hidden from history; active runs
are kept, and any files that cannot be safely deleted are reported.

For a failed or cancelled run, Set up again restores the conversion options but
does not immediately start a job. Reselect the inputs and any custom destination;
the application does not retain payloads solely to support retries.

Configure output shows the full parent folder before submission. Default output
goes into a separate `<run-id>/outputs` folder under the application data folder.
Choosing another parent creates a `convert-pheno-<run-id>` subfolder there. Each
run displays its exact planned destination, then the saved location on completion.

## Inspecting records

For mapping-based conversions, load an example or select your mapping
file, then open Mapping. For CSV and REDCap, start with the source columns.
Preview conversion checks the draft and converts up to five rows. Validate mapping
skips the conversion. Open Advanced editor for rule details or YAML.
Save as writes a new file without overwriting the original.

For your own files, select Create terminology audit before converting to
produce an Excel report. Bundled examples enable it automatically when
available. CLI and API clients can request TSV or XLSX.
Open the completed run's Terminology Review tab to filter decisions, inspect
evidence and download the complete report. Edit the mapping, validate, then rerun.
The review defaults to Unique terms. Repeated failed lookups are grouped across
individuals even when their raw values differ. Different source fields, queries,
ontologies and resolution evidence remain separate; cache hits do not split groups.
Expand Evidence to see source rows and values, or select
All occurrences. Group counts cover the retained preview only; the complete
occurrence totals and downloadable audit are unchanged.

For CSV or REDCap to Beacon or Phenopackets, select Evidence > Search & edit
mapping on an editable value in the latest run. Apply the change to the draft,
then select Check & rerun. In Outputs, choose Compare with original run.

Use **Help > Check for Updates** to check GitHub for a published Desktop release.
**Settings > Desktop updates** can also check once at startup (off by default).
No conversion data is sent. Only **Install and restart** downloads an update.
Source builds and unsigned compatibility builds link to the manual installers.

On Linux systems without a `/dev/dri` graphics device, such as some virtual
machines, the desktop automatically uses WebKit software compositing. An explicit
`WEBKIT_DISABLE_COMPOSITING_MODE` environment setting is always respected.

Use the left-panel button in the toolbar to collapse or reopen Sources and Runs.
The choice is remembered between launches and also available in View and Settings.
Drag the divider beside the left navigation to resize it, or use the arrow keys
when the divider has focus. Double-click to reset its width. Width is not saved
between launches.

The text/JSON preview and record inspector have copy icons. Objects are copied
as JSON, while plain values are copied as text. Partial previews copy only the
displayed content, not the complete file. Clipboard access is write-only.

In OMOP table previews, concept-ID cells have a database icon. Select one to see
its label and available vocabulary metadata in the right inspector. This uses an
exact, read-only lookup in the installed OHDSI database. It does not change or
validate the output. Missing concepts and an unavailable database are reported
explicitly; concept ID zero means no concept was assigned.

Input and output records are not automatically paired: a conversion may combine
many source rows into one person. Use the existing provenance and terminology
report to review mappings.

## Verification

```sh
npm run typecheck
npm test
cargo test --manifest-path src-tauri/Cargo.toml --offline
```

## Signed Desktop updates

The **Build desktop installers** workflow packages the core engine and runtime.
Manual runs build compatibility prereleases without production keys. A stable
tag builds all five platforms into a **draft**. Only publishing the release as
the latest stable release makes it visible to Desktop. Use a manual installer
to upgrade from 0.36 or earlier.

### One-time setup for maintainers

Use the existing Convert-Pheno key if one exists. Otherwise, from `app/`, run:

```sh
mkdir -p -m 700 ~/.tauri/convert-pheno
npm run tauri signer generate -- -w ~/.tauri/convert-pheno/convert-pheno.key
```

Choose a nonempty password. Back up the key and password securely outside
the checkout. Do not generate a fresh key for each release: installed copies
trust the public key embedded when they were built. If the private key is
lost, those users will need a manual install.

In the repository's **Settings > Secrets and variables > Actions**, set:

| Type | Name | Value |
|---|---|---|
| Variable | `CONVERT_PHENO_UPDATER_PUBLIC_KEY` | Contents of `convert-pheno.key.pub` |
| Secret | `TAURI_SIGNING_PRIVATE_KEY` | Contents of `convert-pheno.key`, not a path |
| Secret | `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` | Signing password |

Alternatively, use GitHub CLI. Enter the signing password at the last prompt:

```sh
repo=CNAG-Biomedical-Informatics/convert-pheno
key=~/.tauri/convert-pheno/convert-pheno.key
gh variable set CONVERT_PHENO_UPDATER_PUBLIC_KEY --repo "$repo" < "$key.pub"
gh secret set TAURI_SIGNING_PRIVATE_KEY --repo "$repo" < "$key"
gh secret set TAURI_SIGNING_PRIVATE_KEY_PASSWORD --repo "$repo"
```

### Before publishing

The installer jobs embed only the public key. The collector signs the final
AppImages and Windows setup file, plus an archive of each inspected Mac app.
It verifies every signature, filename and Desktop version before writing
`latest.json`. This [Tauri signature](https://v2.tauri.app/plugin/updater/)
is separate from Apple notarization and Windows Authenticode.

1. Check that the tag matches `VERSION` and the manifest uses the corresponding
   Desktop version (for example, tag `1.01` means `1.1.0`).
2. Check the draft for five installers, two Mac `.app.tar.gz` files,
   `latest.json` and `SHA256SUMS`. Compare the eight listed hashes with
   GitHub's asset digests. The signatures are inside the manifest.
3. Test upgrades on each OS, including cancellation and an unsaved project.
   The updater must not interrupt a conversion, mapping preview or database
   installation. After restart, check the installed version and run history.

For an offline signing check, install `minisign` and run
`node --test scripts/sign-updates.test.mjs` from `app/`. It generates and
removes disposable keys. It neither contacts GitHub nor installs an update.

## Terminology resources

`ohdsi.db` remains an optional external download because it is approximately
3.2 GB. In Resources, Download and install streams it from Google Drive into a
temporary file, verifies its size and SHA-256, then installs it. Progress and
cancellation are available during the download. Install from file supports an
existing local copy. It is not embedded in the application installers.
Expand Resource folder and choose Change folder to set the destination. The selected location
is saved in `resource-settings.json` under the app-data directory and immediately
applied to the local engine. Existing database files are not moved. Folder changes
are blocked while an installation or queued/running conversion is in progress.
