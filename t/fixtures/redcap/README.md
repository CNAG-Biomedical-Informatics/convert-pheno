# Synthetic REDCap example

The [CSV](in/redcap_data.csv) and the [CDISC-ODM example](../cdisc-odm/1.3/in/cdisc_odm_data.xml)
describe the same eight fictional participants and 36 visits. The form design
and mapping come from the [3TR project](https://3tr-imi.eu/). The generator
uses the dictionary, not participant records. Fixed rules set the visit dates,
measurements and treatments. The records do not model a population or predict
how patients respond to treatment.

The examples include missing measurements, zero scores, surgery checkboxes,
oral and rectal treatments, and repeated visits. They test conversion rules,
not clinical recommendations.

From the repository root, regenerate both inputs in a new directory:

```bash
perl scripts/generate-redcap-examples.pl example-output
```

Run `prove -l xt/redcap-examples.t` to check the published inputs against
the generator. Do not replace them with study exports.
