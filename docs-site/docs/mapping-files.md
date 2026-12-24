---
id: mapping-files
title: Mapping Files
sidebar_label: Mapping Files
slug: /mapping-files
---

Mapping files describe how project-specific `CSV`, `REDCap`, or `CDISC-ODM`
fields become Beacon v2 records. They can also augment the built-in cBioPortal
mapping or define reviewed terminology decisions for SDTM Dataset-JSON and
Dataset-XML. Built-in BFF routes can use a small optional mapping to describe
their synthesized dataset and cohort. The examples below cover the full
Mapping V2 contract and its smaller profiles.

:::tip[Google Colab version]
A runnable notebook is available in [Google Colab](https://colab.research.google.com/drive/1T6F3bLwfZyiYKD6fl1CIxs9vG068RHQ6), with a local copy in the [repository](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/nb/convert_pheno_cli_tutorial.ipynb).

The notebook clones the latest `main` branch and reports the Convert-Pheno
version and Git commit used.
:::

## Files Required

A REDCap conversion normally uses:

1. The data export in CSV format
2. The REDCap data dictionary in CSV format
3. A Convert-Pheno mapping file in YAML or JSON format

The data dictionary explains REDCap field types, labels, choices, notes, and
ranges. The mapping file makes the project-specific semantic decisions.

CSV needs only the source file and mapping. REDCap-origin ODM uses the same
`redcap` mapping profile and dictionary as REDCap CSV. Standard or OpenClinica
ODM uses `source.profile: cdisc-odm` and resolves labels, data types, and coded
values from metadata embedded in the XML, without a REDCap dictionary.

cBioPortal uses `source.profile: cbioportal`. Its package metadata already
defines patients, samples, study identity, and case-list links, so a mapping is
optional and is used only for additional project-specific clinical columns.

Dataset-JSON and Dataset-XML use `source.profile: sdtm`. Their structural SDTM
mapping is built in, so the optional mapping contains only terminology rules.
Dataset-XML still requires Define-XML independently of this optional mapping.

OMOP, PXF, FHIR, openEHR, i2b2, PCORnet, and Sentinel already have structural
conversion rules in the software. Their optional mapping is a metadata overlay:
it can name synthesized `datasets` and `cohorts`, but cannot replace individual
or biosample field mappings.

## Recipe: CSV To Validated BFF

::::tip[A small end-to-end example]
Suppose a project gives you this semicolon-delimited `clinical.csv`:

```csv
participant_id;sex;diagnosis
P001;Female;ASTHMA_LOCAL
P002;Male;
```

The values are deliberately simple, but the important detail is realistic:
`ASTHMA_LOCAL` is a project label, not an ontology term. A first Mapping V2 file
can translate that label while asking Convert-Pheno to find the actual NCIT
concept:

```yaml title="mapping.yaml"
mappingVersion: 2

source:
  profile: csv

target:
  model: beacon
  schemaVersion: '2.3.0'

project:
  id: csv-bff-recipe
  version: '1.0'

defaults:
  ontology: ncit

records: {}

beacon:
  individuals:
    id:
      sourceFields: [participant_id]
      primaryKey: participant_id
      missingValue: NA

    sex:
      sourceField: sex
      query: {from: value}

    diseases:
      rules:
        - sourceField: diagnosis
          when: {nonEmpty: true}
          diseaseCode:
            query:
              from: value
              aliases:
                ASTHMA_LOCAL: Asthma
```

Now convert the CSV and ask for a terminology audit in the same run:

```bash
mkdir -p output

convert-pheno \
  -icsv clinical.csv \
  --separator ';' \
  --mapping-file mapping.yaml \
  --search exact \
  --term-audit output/terminology.tsv \
  -obff output/individuals.json
```

`individuals.json` contains the converted records. Check `terminology.tsv`:
does `ASTHMA_LOCAL` mean **Asthma** (`NCIT:C28397`) in your project?
Correct the mapping and rerun the same command until the results match
what the source records mean.

::::

## From Search to a Reviewed Mapping

Start with a small sample. In Desktop, use **Mapping → Preview conversion**. On the
CLI, use `--term-audit terminology.tsv`. Review the distinct values, then
choose what you want to keep for future runs.

**Keep the ID and label you approved.** Replace the `diseaseCode` block in
the example above with:

```yaml
diseaseCode:
  terms:
    ASTHMA_LOCAL: {id: 'NCIT:C28397', label: Asthma}
  query: {from: value}
```

`terms` is a dictionary. Only `ASTHMA_LOCAL` gets this ID and label without
a search. The optional `query` searches by label for other diagnoses. For a
closed list, omit `query` and check the audit for new, unlisted values.

**Keep the ID but read the label from the database.** If the column already
contains codes, use `query: {from: value, column: id}`. If it contains local
codes, translate them first:

```yaml
diseaseCode:
  ontology: ncit
  query:
    from: value
    column: id
    aliases: {ASTHMA_LOCAL: 'NCIT:C28397'}
```

This looks up `C28397` in `ncit.db` and returns its label. **Every value in
this query is treated as an ID**, including those without an alias. An
unknown ID never triggers a label search.

**Use one term for every matching row.** Unlike `terms`, `term` is a single
assignment. Use it only when the rule itself identifies the concept, for
example a column that records whether asthma was diagnosed:

```yaml
diseases:
  rules:
    - sourceField: asthma_diagnosed
      when: {values: ['Yes']}
      diseaseCode:
        term: {id: 'NCIT:C28397', label: Asthma}
```

Don't use this last rule for a column that can contain different diagnoses.
Neither `term` nor `terms` checks the supplied ID and label against a database.
Run the full dataset with the audit enabled before reusing the mapping.

<details>
<summary>Advanced: tool-assisted terminology validation</summary>

An LLM can help draft a mapping if it can query the same source metadata,
terminology databases, audit report, and target validator used by the person
reviewing the result. A term proposed from model memory alone is not evidence.

For example, when the LLM proposes a direct NCIT term, it can verify the pair
against the database bundle selected by `share/db/manifest.json`:

```bash
sqlite3 share/db/v0/ncit.db \
  "SELECT 'NCIT:' || id, label FROM NCIT_table WHERE id = 'C28397' COLLATE NOCASE;"
```

Record which ontology release you checked. Its version and checksum are in
`share/db/manifest.json`.

Two checks remain separate:

- **Does the code exist, and does its label match?** Check the ontology database.
- **Does it mean the same thing as the source value?** Check the source
  documentation and ask a domain expert when the meaning is unclear.

If the audit says `configured` or `direct_mapping`, Convert-Pheno copied the
term from the mapping file. Verify that term separately against the selected
database and record the result.

For an optional [structural check during development](development-validation),
run `bff-tools validate` on the generated BFF:

```bash
bff-tools validate -i output/individuals.json -nc -ne --schema-version 2.3.0
```

Review every reported path. With some Beacon v2 schema releases, a disease may
produce an `ageOfOnset` `oneOf` message because the schema's object alternatives
overlap. That specific message is a known schema ambiguity, not evidence of an
incorrect ontology lookup. Retain it in the validation record, but do not use
it to dismiss any other validation issue.

Tooling can automate repeated conversion and validation runs. A person still
has to resolve ambiguous clinical meanings and approve the mapping. For
restricted data, use an approved environment and disclose only the source
information needed for the task.

</details>

## Mapping V2 At A Glance

The mapping language, output schema and project each have their own version:

| Key | Meaning |
| --- | --- |
| `mappingVersion: 2` | Version of the Convert-Pheno mapping language |
| `target.schemaVersion: '2.3.0'` | [Beacon output version](bff#bff-as-output). Use `'2.0.0'` for older consumers. |
| `project.version` | Version assigned by your project to this mapping |

:::warning[Breaking mapping format]
Mapping V2 is intentionally not compatible with the pre-V2 layout. Removed
constructs such as `fieldTermLabels`, `valueTermLabels`, `targetFields`, and
`baselineFieldsToPropagate` are not accepted. This prevents old configuration
from being interpreted with new semantics.
:::

<details>
<summary>Compact REDCap mapping</summary>

```yaml
mappingVersion: 2

source:
  profile: redcap

target:
  model: beacon
  schemaVersion: '2.3.0'

project:
  id: my_study
  version: '1.0'

defaults:
  ontology: ncit

records:
  visitId:
    sourceField: redcap_event_name
  baseline:
    strategy: firstNonNull
    sourceFields: [sex, diagnosis]

beacon:
  individuals:
    id:
      sourceFields: [record_id, redcap_event_name]
      primaryKey: record_id
      separator: ':'

    sex:
      sourceField: sex
      query: { from: value }

    diseases:
      rules:
        - sourceField: diagnosis
          when: { nonEmpty: true }
          diseaseCode:
            query:
              from: value
              aliases:
                UC: Ulcerative Colitis
                CD: Crohn Disease
          ageOfOnset: { sourceField: age_at_diagnosis }

    info:
      sourceFields: [record_id, redcap_event_name]
```

</details>

The top-level sections have distinct responsibilities:

| Section | Required for | Purpose |
| --- | --- | --- |
| `source` | All profiles | Declares the normalized source profile |
| `target` | All profiles | Declares the target model and schema version |
| `project` | All profiles | Identifies and versions the project mapping |
| `defaults` | Tabular and `sdtm` profiles | Sets the default ontology for term lookup |
| `records` | Tabular profiles | Defines visit and longitudinal baseline behavior |
| `beacon` | Tabular or metadata-only profiles | Contains entity rules or dataset/cohort defaults |
| `terminology` | `sdtm` | Contains `DOMAIN.FIELD` terminology rules |

Supported default ontologies are `ncit`, `icd10`, `ohdsi`, `cdisc`, `omim`,
and `hpo`. Individual term rules may select another supported ontology.

The route still determines how the input is parsed. `source.profile` describes
the record and metadata contract consumed by the mapping:

:::note[Why profile and model?]
`source.profile` tells Convert-Pheno what kind of source records the mapping was
written for. It does not choose the input parser; that comes from the conversion
selected in the CLI. This is why Dataset-JSON and Dataset-XML both use `sdtm`,
while REDCap-origin ODM uses `redcap`.

`target.model` identifies the model described by the mapping rules. It is usually
`beacon` because CSV, REDCap, and similar inputs share a BFF-derived target model.
For PXF or OMOP output, no intermediate Beacon file is written and the Beacon
version does not change the result. A BFF-to-OMOP terminology mapping uses
`target.model: omop`.
:::

| Profile | Use |
| --- | --- |
| `csv` | CSV input |
| `redcap` | REDCap CSV or a REDCap-origin ODM export with an external dictionary |
| `cdisc-odm` | Standard or vendor ODM with embedded `MetaDataVersion`, `ItemDef`, and `CodeList` metadata |
| `cbioportal` | cBioPortal patient and sample clinical tables discovered from a study package |
| `sdtm` | Dataset-JSON or Dataset-XML terminology enrichment; structural mapping remains built in |
| `omop`, `pxf`, `fhir`, `openehr`, `i2b2`, `pcornet`, `sentinel` | Optional dataset and cohort metadata for the matching built-in BFF route |

ODM mappings use stable `ItemOID` values as source fields. A REDCap ODM export
can reuse its corresponding REDCap mapping. Other ODM documents need rules
tailored to their own item identifiers, but do not need a fabricated REDCap
dictionary when the required metadata is embedded.

## Compact SDTM Terminology Mapping

For Dataset-JSON and Dataset-XML, omit `records` and `beacon`. Key each
terminology decision by the SDTM domain and variable:

```yaml
mappingVersion: 2
source: { profile: sdtm }
target: { model: beacon, schemaVersion: '2.3.0' }
project: { id: my_study, version: '1.0' }
defaults: { ontology: ncit }

terminology:
  AE.AESEV:
    query:
      from: value
      aliases:
        MILD_GRADE: Mild
  MH.MHDECOD:
    terms:
      Asthma: { id: 'NCIT:C28397', label: Asthma }
```

Here, `MILD_GRADE` becomes the label `Mild`; `SEVERE` is searched as written.
To use codes instead, set `column: id` and supply IDs such as `NCIT:C70666`.
Direct assignments come first. If Define-XML supplies a supported
`nci:ExtCodeID`, Convert-Pheno looks it up in NCIT before considering a
mapping-file query. See [Terminology Search](terminology-search).

## Compact Dataset And Cohort Metadata

Built-in routes do not need field-level mapping rules. To identify the BFF
dataset produced from an OMOP export, for example, provide only project and
entity metadata:

```yaml
mappingVersion: 2
source: { profile: omop }
target: { model: beacon, schemaVersion: '2.3.0' }

project:
  id: study-123
  version: '1.0'
  description: Example study

beacon:
  datasets:
    defaults:
      id: study-123
      name: Example dataset
      externalUrl: https://example.org/studies/study-123
  cohorts:
    defaults:
      name: Main cohort
      cohortType: study-defined
```

Use it with BFF output:

```bash
convert-pheno \
  -iomop omop-export/ \
  --mapping-file study-metadata.yaml \
  -obff --entities individuals datasets cohorts \
  --out-dir bff-out/
```

`project.id` becomes `datasets.id` and, unless explicitly overridden,
`datasets.name`; it also supplies the default cohort ID `<project.id>-cohort`.
`beacon.datasets.defaults` and `beacon.cohorts.defaults` can override those
values and add the other properties accepted by the Beacon v2 entities.

The mapping is optional. Without it, source-derived metadata is used where
available, followed by the existing generic `dataset-1` and `cohort-1`
defaults. Dataset IDs are not copied into individual or biosample records
unless explicitly requested.

:::warning[Optional backend compatibility]
Some Beacon backends expect a top-level `datasetId` on each individual and
biosample. Add **`--include-dataset-id`** to enable this extension, or select
**Include datasetId in records** in Desktop's advanced options.

The ID comes specifically from `beacon.datasets.defaults.id`; `project.id` is
not used for this extension. A mapping file with that explicit dataset ID is
required. This also works when you request only individuals or biosamples,
without `datasets.json`, and with streamed OMOP input. It does not change
`datasets.name`.

`datasetId` is a backend compatibility extension, not a standard Beacon v2
individuals or biosamples property. It deliberately has no underscore because
those backends require this exact name. Leave the option off for normal output.
:::

## Reading A Rule

:::note[Disease or phenotypic feature?]
Use `diseases` for diagnoses, including diagnosed comorbidities, and
`phenotypicFeatures` for findings such as seizures or hearing impairment.
Choose according to what the source field records, not just the term's name
or ontology prefix. A comorbidity is not necessarily an undiagnosed finding.
See the [Phenopackets distinction between disease and phenotype](https://phenopacket-schema.readthedocs.io/en/latest/disease.html).
:::

Each repeated section contains ordered rules. A rule keeps its source selector
and Beacon target properties together:

```yaml
diseases:
  rules:
    - sourceField: diagnosis
      when: { nonEmpty: true }
      diseaseCode:
        query:
          from: value
          aliases:
            UC: Ulcerative Colitis
```

Here, `diagnosis` is the source column. Empty cells are skipped. The recorded
value is used as the ontology query, after applying the optional alias.

Source selectors can make that behavior explicit:

| Key | Meaning |
| --- | --- |
| `sourceField` | Source column or ODM `ItemOID` evaluated by the rule |
| `optional` | Allows the field to be absent from compatible exports |
| `when.nonEmpty` | Requires a non-empty value |
| `when.values` | Accepts only the listed values |
| `when.notValues` | Rejects the listed values |

Repeated ODM item groups are evaluated occurrence by occurrence. Companion
`sourceField` values are taken from the same occurrence; ambiguous repeated
values in scalar sections are rejected rather than flattened.

Ontology queries can come from different places:

| Form | Use |
| --- | --- |
| `query: { from: value }` | Search by label (the default) |
| `query: { from: value, column: id }` | Look up the recorded code exactly and read its label |
| `query: { from: field }` | Search using the source column name |
| `query: { from: fieldNote }` | Search the REDCap field note, the Dataset-JSON column label or the Define-XML item description. For SDTM, a missing description falls back to the variable name. |
| `query: Hemoglobin Measurement` | Search a fixed label |
| `query: { literal: 'NCIT:C28397', column: id }` | Look up a fixed identifier |
| `term: { id: 'NCIT:C28397', label: Asthma }` | Assign the same term to all rows that satisfy the rule |
| `terms` | Select reviewed terms by source value without a database search |

`query.from` selects the input. `query.column` selects the database column
(`label` or `id`). Set `ontology` beside `query` to override `defaults.ontology`
for just that target. For example, a measurement can use NCIT for its assay
and a different database for its unit.

Scalar targets do not perform terminology lookup:

| Form | Result |
| --- | --- |
| `{ from: sourceValue }` | Uses the current rule value |
| `{ from: individualId }` | Uses the generated BFF individual ID |
| `{ sourceField: age }` | Uses another named source field |
| `{ literal: value }` | Uses a fixed string, number, or boolean |

## How Defaults Are Reused

`defaults` has a specific scope according to where it appears:

| Location | Applies to |
| --- | --- |
| Top-level `defaults.ontology` | Ontology queries that do not select another ontology |
| `beacon.individuals.<section>.defaults` | Every rule in that repeated individual section only |
| `beacon.biosamples.defaults` | Every rule under `beacon.biosamples.rules` |
| `beacon.datasets.defaults` and `beacon.cohorts.defaults` | Metadata for the synthesized entity, not rule inheritance |

A collection default is not an output record. Before conversion,
Convert-Pheno copies it into each sibling rule and then applies the values
written on that rule. This lets each rule declare only what differs:

```yaml
treatments:
  defaults:
    routeOfAdministration: { query: Oral Route of Administration }
    doseIntervals:
      quantity:
        unit: { query: Milligram }
  rules:
    - sourceField: aspirin_status
      treatmentCode: { query: aspirin }
      doseIntervals:
        quantity:
          value: { sourceField: aspirin_dose }
    - sourceField: infliximab_status
      treatmentCode: { query: infliximab }
      routeOfAdministration: { query: Intravenous Route of Administration }
      doseIntervals:
        quantity:
          value: { sourceField: infliximab_dose }
```

Both rules inherit `Milligram`. The aspirin rule also inherits the oral route;
the infliximab rule replaces only that route with the intravenous route.

If a rule reads a column instead of using a fixed value, the column wins.
Likewise, `terms` replaces a fixed `term`, but keeps an inherited `query`
for values not in the dictionary. Set an optional property to `null` to
remove it. Arrays are replaced rather than joined.
Defaults apply only to target properties and only within their section;
`sourceField`, `optional`, and `when` always remain visible on each rule.

## Longitudinal Values

`records.baseline` can make a value recorded only at baseline available to
later rows for the same `primaryKey`:

```yaml
records:
  baseline:
    strategy: firstNonNull
    sourceFields: [sex, diagnosis]
```

Rows must be ordered so the first non-empty value appears before rows that need
it. Propagation affects target mapping only. The raw row preserved under
`info.REDCap_columns` or `info.CSV_columns` remains unchanged, so provenance
continues to reflect the input file. Generic ODM uses the occurrence-aware
`info.CDISC_ODM` block instead.

## Other Beacon Entities

The individual mapping supports scalar demographic terms plus repeated
`diseases`, `exposures`, `interventionsOrProcedures`, `measurements`,
`phenotypicFeatures`, and `treatments` rules.

Use `measurements` in new mappings. Older mappings can still use `measures`,
but don't use both names together. Keep `measurementValue.quantity` in the
rule. Convert-Pheno writes the [fields for your Beacon version](bff#bff-as-output).

`beacon.biosamples` contains executable mapping rules, not just metadata. A
biosample is emitted when its source condition matches and an ID is available:

```yaml
beacon:
  biosamples:
    defaults:
      id: { from: sourceValue }
      individualId: { from: individualId }
      biosampleStatus:
        term: { id: 'NCIT:C126101', label: Not Available }
    rules:
      - sourceField: sample_id
        when: { nonEmpty: true }
        sampleOriginType: { query: Whole Blood }
        collectionDate: { sourceField: collection_date }
```

Rules can also populate `sampleOriginDetail`, `obtentionProcedure`, `notes`,
`measurements`, and selected `info` fields. Request `biosamples` explicitly in
entity-aware BFF output.

`beacon.datasets.defaults` and `beacon.cohorts.defaults` provide metadata for
entities synthesized from the converted individuals. Full authoring mappings
and compact metadata overlays use the same entity-default contract.

## Validation And Provenance

Before conversion, Convert-Pheno rejects duplicate keys, validates the mapping
against `share/schema/mapping-v2.json`, checks mapping and Beacon versions, and
verifies the selected source profile and referenced fields.

Generated BFF retains source content under its format-specific `info` block by
default. Use `--no-source-info` to omit that copy and `--term-audit FILE`
to record direct terms, identifier lookups, label searches, and fallbacks.

## Run And Review

Convert REDCap directly to Phenopackets:

```bash
convert-pheno -iredcap redcap.csv \
  --redcap-dictionary dictionary.csv \
  --mapping-file mapping.yaml \
  -opxf phenopackets.json
```

Write individuals and mapped biosamples as separate BFF files:

```bash
convert-pheno -iredcap redcap.csv \
  --redcap-dictionary dictionary.csv \
  --mapping-file mapping.yaml \
  -obff \
  --entities individuals biosamples \
  --out-dir bff-output/
```

For standard or OpenClinica ODM with embedded metadata, select the ODM profile
and omit the REDCap dictionary:

```bash
convert-pheno -icdisc-odm study.xml \
  --mapping-file odm-mapping.yaml \
  -obff individuals.json
```

For terminology review, add `--term-audit terminology.tsv`. Exact search
is the default; similarity modes and audit columns are documented under
[Terminology Search](terminology-search).

Continue with [REDCap](redcap), [CSV](csv), [Dataset-JSON](dataset-json), or
[Dataset-XML](dataset-xml).
