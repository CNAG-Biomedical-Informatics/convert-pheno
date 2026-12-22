import {access, readFile} from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

// The Convert-Pheno paper and the OMOP-to-Beacon supplement link here.
const publishedRoutes = [
  '/',
  '/download-and-installation',
  '/implementation',
  '/mapping-steps',
  '/use-as-an-api',
  '/future-plans',
  '/omop2bff/',
  '/omop-cdm/#omop-as-input',
];

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const buildDir = path.resolve(scriptDir, '..', 'build');
const missingRoutes = [];

for (const route of publishedRoutes) {
  const [pathname, anchor] = route.split('#');
  const file = path.join(buildDir, pathname.slice(1), 'index.html');

  try {
    const html = await readFile(file, 'utf8');
    if (anchor && !html.includes(`id="${anchor}"`)) missingRoutes.push(route);
  } catch {
    missingRoutes.push(route);
  }
}

if (missingRoutes.length > 0) {
  throw new Error(
    `Published documentation routes are missing from the build: ${missingRoutes.join(', ')}`,
  );
}

// The supplement links directly to the file on GitHub, not the docs site.
await access(path.resolve(scriptDir, '../../share/db/concepts_candidates_2_exposure.csv'));

console.log(`Verified ${publishedRoutes.length} publication-linked documentation routes and the exposure CSV.`);
