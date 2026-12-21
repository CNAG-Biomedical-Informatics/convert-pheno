import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {zipSync} from 'fflate';

const __filename = fileURLToPath(import.meta.url);
const docsSiteDir = path.resolve(path.dirname(__filename), '..');
const repoRoot = path.resolve(docsSiteDir, '..');
const examplesDir = path.join(docsSiteDir, 'static', 'examples');

const examples = [
  {
    source: path.join(repoRoot, 't', 'fixtures', 'bff', '2.3.0', 'in', 'individuals.json'),
    target: path.join(examplesDir, 'bff-individuals.json'),
  },
  {
    source: path.join(repoRoot, 't', 'fixtures', 'pxf', '2.0.0', 'in', 'pxf_biosamples.json'),
    target: path.join(examplesDir, 'pxf-biosamples.json'),
  },
  ...['PERSON.csv', 'CONCEPT.csv', 'DRUG_EXPOSURE.csv'].map((filename) => ({
    source: path.join(repoRoot, 't', 'fixtures', 'omop', '5.4', 'in', filename),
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

// Video 03 uses a deliberate spelling mistake, not Desktop's built-in CSV.
const tutorialFiles = ['patients.csv', 'mapping-before.yaml', 'mapping-after.yaml'];
const tutorial = Object.fromEntries(tutorialFiles.map(name => [
  name, fs.readFileSync(path.join(examplesDir, 'csv-to-omop', name)),
]));
fs.writeFileSync(path.join(examplesDir, 'csv-to-omop.zip'),
  zipSync(tutorial, {mtime: new Date(1980, 0, 1)}));
