---
title: JSON-LD
sidebar_label: JSON-LD
---

[JSON-LD](https://www.w3.org/TR/json-ld11/) adds links to ontology terms
in a JSON document. Convert-Pheno exports [Beacon individuals](bff) and
[Phenopackets](pxf) as JSON-LD. This **experimental format is output only**.

In Desktop, select **JSON-LD** as the output. From the CLI:

```bash
convert-pheno -ibff individuals.json -ojsonld individuals.jsonld
convert-pheno -ipxf phenopackets.json -ojsonld phenopackets.jsonld
```

Use the extension `.yamlld` for the same data in YAML.

## What changes?

Each record includes an `@context` that defines its field names. In this
excerpt, a Beacon finding keeps its code and label. The new
`dcterms:references` field links it to the Human Phenotype Ontology (HPO):

```json
{
  "featureType": {
    "id": "HP:0001250",
    "label": "Seizure",
    "dcterms:references": {
      "@id": "http://purl.obolibrary.org/obo/HP_0001250"
    }
  }
}
```

Two records can refer to the same term and still use different labels.
The label stays with the finding. A patient's `id` stays a local identifier,
even if it looks like an ontology code.

## How links are chosen

For Phenopackets, Convert-Pheno first checks the
[resources](https://phenopacket-schema.readthedocs.io/en/latest/resource.html)
in that packet's `metaData`. If a prefix isn't declared, it uses the same
rules as for Beacon, including HPO, NCIT, MONDO, LOINC, SNOMED CT and OMIM.
Unknown codes, conflicting declarations and placeholders such as
`OHDSI:NA0000` keep their source values without a link.

The export works **offline**. It builds links from IDs, not labels, and
doesn't check whether an ontology has changed or a term is still active.

Private fields such as `_visit` and source data under `info` remain in the
file. **Review them before sharing the export.**

<details>
<summary>Reading the RDF graph</summary>

Each record has its own `@context`. The two vocabularies below describe
fields in Convert-Pheno exports, not official GA4GH RDF vocabularies.

| Input | Record type | Example predicate |
| --- | --- | --- |
| Beacon | `Individual` | `https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld#bff-featureType` |
| Phenopackets | `Phenopacket` | `https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld#pxf-type` |

Records are blank nodes. The source `id` is a Dublin Core identifier and
`dcterms:references` points to the concept. Private fields are JSON literals.
The exported JSON keeps array order. The RDF graph does not express that
order, so use dates rather than positions to establish a timeline.

See [Development Validation](development-validation#validation-methods) for
the syntax and graph checks we run with jsonld.js.

</details>
