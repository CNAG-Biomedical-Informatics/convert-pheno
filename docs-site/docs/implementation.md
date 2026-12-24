---
title: Implementation
sidebar_label: Implementation
slug: /implementation
---

## Components

[Desktop](graphical-interface), the [CLI](use-as-a-command-line-interface)
and the [HTTP API](use-as-an-api) use the same conversion engine.
Desktop starts the API on your computer and queues conversions in the background.
The CLI calls the engine directly.

The engine is a [Perl module](use-as-a-module). The Python binding starts
a local process and exchanges data with the module as JSON.

```mermaid
%%{init: {'theme':'neutral'}}%%
graph TB
  subgraph "Perl"
  A[Module]--> B[CLI]
  A[Module]--> C[API]
  end

  subgraph "Python"
  A --> |Python Binding| E[Module]
  E --> F[API]
  end

  style A fill: #6495ED, stroke: #6495ED
  style B fill: #6495ED, stroke: #6495ED
  style C fill: #6495ED, stroke: #6495ED
  style E fill: #FFFF33, stroke: #FFFF33
  style F fill: #FFFF33, stroke: #FFFF33
```
<figcaption>The CLI, modules and API implementations share the same conversion code.</figcaption>

For new HTTP clients, use the **Mojolicious API**. It accepts JSON and
file uploads. The FastAPI example supports only JSON and is planned for
deprecation. This does not affect the Python binding.

## Software architecture

The [conversion registry](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/blob/main/share/schema/public-conversions.json)
lists the inputs, outputs and options for each conversion. Desktop uses this
list to show the options that apply to the selected files.

1. **Select the route.** The requested input and output determine which
   conversion steps are needed.
2. **Read the source.** Format-specific readers handle files, tables,
   references, and participant grouping.
3. **Transform the records.** Most routes share a [BFF-derived target model](mapping-steps).
   It uses `measurements` internally. Only the Beacon 2.0.0 writer renames
   this field to `measures` in individuals.
4. **Return or write the result.** The CLI writes the selected files. Module
   calls return data in memory, while the API and desktop application package generated
   files for preview or download.

For BFF output, `-obff FILE` writes one `individuals` collection. Use
`-obff --entities ... --out-dir ...` when separate `individuals`, `biosamples`,
`datasets`, or `cohorts` files are needed.

Convert-Pheno writes files to temporary locations before replacing existing
files. For large OMOP exports, [streaming](omop-cdm#memory-and-streaming)
can reduce memory use.
