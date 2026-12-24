// Only the release collector needs the private key. Sign the inspected bytes,
// never a second build or the macOS disk image.
import { execFileSync } from 'node:child_process'
import { linkSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import targets from '../src-tauri/update-targets.json' with { type: 'json' }
import app from '../package.json' with { type: 'json' }

const cli = fileURLToPath(new URL('../node_modules/@tauri-apps/cli/tauri.js', import.meta.url))
const repo = 'CNAG-Biomedical-Informatics/convert-pheno'
const [folder, tag] = process.argv.slice(2)
const match = /^(\d+)\.(\d+)$/.exec(tag)
if (!match || app.version !== [Number(match[1]), Number(match[2]), 0].join('.')) {
  throw new Error('Release tag does not match the Desktop version')
}

const files = resolve(folder)
const packages = Object.values(targets)
const expected = [...new Set([...packages, ...packages.map(name => name.replace(/\.app\.tar\.gz$/, '.dmg'))])]
if (readdirSync(files).sort().join('\n') !== expected.sort().join('\n')) {
  throw new Error('Expected five inspected installers and two macOS update archives')
}
const publicKey = Buffer.from(process.env.CONVERT_PHENO_UPDATER_PUBLIC_KEY || '', 'base64')
  .toString().trim().split(/\r?\n/)[1]
if (!publicKey || !process.env.TAURI_SIGNING_PRIVATE_KEY || !process.env.TAURI_SIGNING_PRIVATE_KEY_PASSWORD) {
  throw new Error('Missing updater signing credentials')
}

const platforms = {}
const scratch = mkdtempSync(join(files, '.sign-'))
try {
  for (const [platform, name] of Object.entries(targets)) {
    const file = join(scratch, name)
    linkSync(join(files, name), file)
    execFileSync(process.execPath, [cli, 'signer', 'sign', '--app-version', app.version, file],
      { stdio: 'ignore' })
    const signature = readFileSync(file + '.sig', 'utf8').trim()
    writeFileSync(file + '.minisig', Buffer.from(signature, 'base64'))
    const comment = execFileSync('minisign', ['-VQ', '-m', file, '-P', publicKey],
      { encoding: 'utf8', env: { PATH: process.env.PATH } }).trim().split('\t')
    if (!comment.includes('version:' + app.version) || !comment.includes('file:' + name)) {
      throw new Error('The signed version or filename does not match ' + name)
    }
    platforms[platform] = { url: 'https://github.com/' + repo + '/releases/download/' + tag + '/' + name, signature }
    console.log('Verified ' + platform + ' for Desktop ' + app.version)
  }
} finally {
  rmSync(scratch, { recursive: true })
}
writeFileSync(join(files, 'latest.json'), JSON.stringify({ version: app.version, platforms }, null, 2) + '\n',
  { flag: 'wx' })
