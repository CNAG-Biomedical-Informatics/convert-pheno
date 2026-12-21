import { expect, it } from 'vitest'
import { readFileSync } from 'node:fs'
import { parse } from 'yaml'
import { mappingFields, replaceMappingField } from './MappingFields'

const text = `mappingVersion: 2
# preserve this comment
beacon:
  individuals:
    sex:
      sourceField: sex # source comment
      when: { nonEmpty: true }
      query: { from: value, aliases: { F: Female } }
`

it('patches only the selected scalar, preserving all other bytes and rules', () => {
  const field = mappingFields(text).fields.find(item => item.label === 'Source field')!
  const updated = replaceMappingField(text, field, 'sex: reported')
  expect(updated).toBe(text.replace('sourceField: sex', 'sourceField: "sex: reported"'))
  expect(parse(updated).beacon.individuals.sex.when).toEqual({ nonEmpty: true })
})

it('does not edit anchors, aliases, tagged values or invalid YAML', () => {
  expect(mappingFields('mappingVersion: 2\nbeacon: [').fields).toEqual([])
  expect(mappingFields('mappingVersion: 1').problem).toBeTruthy()
  const anchored = 'mappingVersion: 2\nbeacon:\n  individuals:\n    sex: &shared {sourceField: sex}\n    ethnicity: *shared\n'
  expect(mappingFields(anchored).fields).toEqual([])
})

it('preserves a real REDCap mapping except for the edited field', () => {
  const original = readFileSync('../t/fixtures/redcap/in/redcap_mapping.yaml', 'utf8')
  const field = mappingFields(original).fields.find(item => item.path === 'beacon.individuals.sex.sourceField')!
  const expected = parse(original)
  expected.beacon.individuals.sex.sourceField = 'reported_sex'
  expect(parse(replaceMappingField(original, field, 'reported_sex'))).toEqual(expected)
})

it('edits aliases without changing the source value', () => {
  const field = mappingFields(text).fields.find(item => item.path.endsWith('aliases.F'))!
  expect(parse(replaceMappingField(text, field, 'Female sex')).beacon.individuals.sex.query.aliases).toEqual({ F: 'Female sex' })
})
