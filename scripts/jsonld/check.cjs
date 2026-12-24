// An independent JSON-LD 1.1 reader, never loaded by the application.
const assert = require('node:assert/strict')
const {execFileSync} = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const jsonld = require('jsonld')

const root = path.resolve(__dirname, '../..')
const vocab = 'https://cnag-biomedical-informatics.github.io/convert-pheno/json-ld#'
const terms = 'http://purl.org/dc/terms/'
const rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#'
const options = {
  safe: true,
  documentLoader() { throw new Error('The export must not load a remote context') },
}

function convert(dir, format, input) {
  const output = path.join(dir, 'result.jsonld')
  execFileSync(process.env.PERL || 'perl',
    ['-Ilib', 'bin/convert-pheno', '-i' + format, input, '-ojsonld', output],
    {cwd: root, stdio: ['ignore', 'ignore', 'inherit']})
  const result = JSON.parse(fs.readFileSync(output))
  fs.unlinkSync(output)
  return result
}

async function checkGraph(dir, format) {
  const key = format === 'bff' ? 'featureType' : 'type'
  const code = 'HP:0001250'
  const iri = 'http://purl.obolibrary.org/obo/HP_0001250'
  const records = ['Seizure', 'Crisis'].map((label, index) => ({
    id: index ? '001' : code,
    phenotypicFeatures: [{[key]: {id: code, label}, excluded: !!index}],
    ...(format === 'bff' ? {info: {
      '@context': 'https://example.org/ignore', '@type': 'metadata',
      'dcterms:references': {'@id': 'https://example.org/private'}, code: '001',
    }} : {subject: {id: code}}),
  }))
  const file = path.join(dir, 'records.json')
  fs.writeFileSync(file, JSON.stringify(records))
  const graph = await jsonld.toRDF(convert(dir, format, file), options)
  const field = vocab + format + '-'
  const edges = (p) => graph.filter(({predicate}) => predicate.value === p)
  const value = (s, p) => {
    const matches = edges(p).filter(({subject}) => subject.value === s)
    assert.equal(matches.length, 1, 'Expected one ' + p + ' per occurrence')
    return matches[0].object
  }
  const features = edges(field + 'phenotypicFeatures')
  assert.equal(features.length, 2)
  assert.equal(edges(terms + 'references').length, 2)
  assert(!graph.some(({subject}) => subject.value === iri), 'Source labels must not redefine the concept')
  for (const {subject, object} of features) {
    assert.equal(subject.termType, 'BlankNode')
    const id = value(subject.value, terms + 'identifier')
    assert.equal(id.termType, 'Literal')
    const record = records.find(r => r.id === id.value)
    if (format === 'bff') {
      const info = value(subject.value, field + 'info')
      assert.equal(info.datatype.value, rdf + 'JSON')
      assert.deepEqual(JSON.parse(info.value), record.info)
    } else {
      const patient = value(subject.value, field + 'subject')
      const patientId = value(patient.value, terms + 'identifier')
      assert.equal(patientId.termType, 'Literal')
      assert.equal(patientId.value, record.subject.id)
    }
    const source = record.phenotypicFeatures[0]
    const finding = value(object.value, field + key)
    const link = value(finding.value, terms + 'references')
    assert.equal(link.termType, 'NamedNode')
    assert.equal(link.value, iri)
    assert.equal(value(finding.value, 'http://www.w3.org/2000/01/rdf-schema#label').value, source[key].label)
    const excluded = value(object.value, field + 'excluded')
    assert.equal(excluded.datatype.value, 'http://www.w3.org/2001/XMLSchema#boolean')
    assert.equal(excluded.value, String(source.excluded))
  }
}

async function checkFixtures(dir) {
  const fixtures = path.join(root, 't/fixtures')
  const files = fs.readdirSync(fixtures, {recursive: true}).map(name => name.split(path.sep).join('/'))
  let records = 0, links = 0, filesChecked = 0
  const tested = new Set()
  for (const name of files.sort()) {
    const match = name.match(/(?:^|\/out\/)(bff|pxf)\/([0-9.]+)\/(?:in\/(?:roundtrip\/)?|terminology\/)?(?:individuals(?:_csv)?|pxf|ohdsi)\.json$/)
    if (!match) continue
    const input = path.join(fixtures, name)
    const source = JSON.parse(fs.readFileSync(input))
    const count = Array.isArray(source) ? source.length : 1
    const result = convert(dir, match[1], input)
    const graph = await jsonld.toRDF(result, options)
    // All supported fixture records have a type even if no codes can be linked.
    const type = vocab + (match[1] === 'bff' ? 'bff-Individual' : 'pxf-Phenopacket')
    assert.equal(graph.filter(q => q.predicate.value === rdf + 'type'
      && q.object.value === type).length, count, name)
    const iris = []
    for (const {predicate, object} of graph) {
      if (predicate.value !== terms + 'references') continue
      assert.equal(object.termType, 'NamedNode', name)
      assert.match(object.value, /^https?:\/\//, name)
      iris.push(object.value)
    }
    // Remove only generated annotations. Private JSON can contain the same keys.
    const expected = []
    function stripLinks(node, original) {
      if (!node || typeof node !== 'object') return
      for (const key of Object.keys(node)) {
        if (key === 'dcterms:references' && !Object.hasOwn(original, key)) {
          expected.push(node[key]['@id'])
          delete node[key]
        } else {
          stripLinks(node[key], original[key])
        }
      }
    }
    for (const record of Array.isArray(result) ? result : [result]) {
      delete record['@context']
      delete record['@type']
    }
    stripLinks(result, source)
    assert.deepEqual(result, source, name)
    assert.deepEqual(iris.sort(), expected.sort(), name + ': concept links in RDF')
    links += iris.length
    records += count
    filesChecked++
    tested.add(match[1] + '/' + match[2])
  }
  for (const input of ['bff/2.0.0', 'bff/2.3.0', 'pxf/2.0.0']) {
    assert(tested.has(input), 'No JSON-LD checks ran for ' + input)
  }
  assert(links > 0)
  console.log('Verified', filesChecked, 'files,', records, 'fixture records and', links, 'concept links')
}

async function run() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'convert-pheno-jsonld-'))
  try {
    await checkGraph(dir, 'bff')
    await checkGraph(dir, 'pxf')
    await checkFixtures(dir)
  } finally {
    fs.rmSync(dir, {recursive: true, force: true})
  }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
