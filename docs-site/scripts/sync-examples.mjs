import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {zipSync} from 'fflate';

const __filename = fileURLToPath(import.meta.url);
const docsSiteDir = path.resolve(path.dirname(__filename), '..');
const repoRoot = path.resolve(docsSiteDir, '..');
const examplesDir = path.join(docsSiteDir, 'static', 'examples');
const omopTables = ['PERSON.csv', 'CONCEPT.csv', 'DRUG_EXPOSURE.csv', 'VISIT_OCCURRENCE.csv', 'SPECIMEN.csv'];

const examples = [
  {
    source: path.join(repoRoot, 't', 'fixtures', 'bff', '2.3.0', 'in', 'individuals.json'),
    target: path.join(examplesDir, 'bff-individuals.json'),
  },
  {
    source: path.join(repoRoot, 't', 'fixtures', 'pxf', '2.0.0', 'in', 'pxf_biosamples.json'),
    target: path.join(examplesDir, 'pxf-biosamples.json'),
  },
  ...omopTables.map((filename) => ({
    source: path.join(repoRoot, 't', 'fixtures', 'omop', '5.4', 'in', 'linked_visits', filename),
    target: path.join(examplesDir, 'omop', filename),
  })),
];

for (const example of examples) {
  if (!fs.existsSync(example.source)) {
    throw new Error(`Canonical example is missing: ${example.source}`);
  }

  fs.mkdirSync(path.dirname(example.target), {recursive: true});
  fs.copyFileSync(example.source, example.target);
}

function zipExample(folder, files, archive) {
  const contents = Object.fromEntries(files.map(name => [
    name, fs.readFileSync(path.join(examplesDir, folder, name)),
  ]));
  fs.writeFileSync(path.join(examplesDir, archive),
    zipSync(contents, {mtime: new Date(1980, 0, 1)}));
}

zipExample('omop', omopTables, 'omop/omop-export.zip');
zipExample('csv-to-omop', ['patients.csv', 'mapping-before.yaml', 'mapping-after.yaml'], 'csv-to-omop.zip');
