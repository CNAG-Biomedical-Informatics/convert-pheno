import { execFileSync } from 'node:child_process'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import targets from '../src-tauri/update-targets.json' with { type: 'json' }
import app from '../package.json' with { type: 'json' }

const cli = fileURLToPath(new URL('../node_modules/@tauri-apps/cli/tauri.js', import.meta.url))
const signer = fileURLToPath(new URL('./sign-updates.mjs', import.meta.url))
const tag = readFileSync(new URL('../../VERSION', import.meta.url), 'utf8').trim()

test('only complete, correctly signed updates get a release manifest', t => {
  const dir = mkdtempSync(join(tmpdir(), 'desktop-signing-'))
  t.after(() => rmSync(dir, { recursive: true }))
  const publish = join(dir, 'publish')
  mkdirSync(publish)
  const password = 'disposable-test-only'
  function keypair(name) {
    const key = join(dir, name)
    execFileSync(process.execPath, [cli, 'signer', 'generate', '--ci', '-p', password, '-w', key], { stdio: 'ignore' })
    return { private: readFileSync(key, 'utf8').trim(), public: readFileSync(key + '.pub', 'utf8').trim() }
  }
  const pair = keypair('test.key')
  const run = (version, publicKey) => execFileSync(process.execPath, [signer, publish, version], {
    env: { PATH: process.env.PATH, TAURI_SIGNING_PRIVATE_KEY: pair.private,
      TAURI_SIGNING_PRIVATE_KEY_PASSWORD: password, CONVERT_PHENO_UPDATER_PUBLIC_KEY: publicKey },
    stdio: 'pipe',
  })
  const packages = [...Object.values(targets), 'convert-pheno-macos-intel.dmg', 'convert-pheno-macos-apple-silicon.dmg']
  for (const name of packages.slice(1)) writeFileSync(join(publish, name), name)
  assert.throws(() => run(tag, pair.public), /Expected five inspected/)
  writeFileSync(join(publish, packages[0]), packages[0])
  assert.throws(() => run('0.00', pair.public), /Release tag does not match/)
  assert.throws(() => run(tag, keypair('wrong.key').public))
  assert.deepEqual(readdirSync(publish).sort(), packages.slice().sort())

  run(tag, pair.public)
  assert.deepEqual(readdirSync(publish).sort(), [...packages, 'latest.json'].sort())
  const manifest = JSON.parse(readFileSync(join(publish, 'latest.json'), 'utf8'))
  assert.equal(manifest.version, app.version)
  assert.deepEqual(Object.keys(manifest.platforms).sort(),
    ['darwin-aarch64', 'darwin-x86_64', 'linux-aarch64', 'linux-x86_64', 'windows-x86_64'])
  const sigFile = join(dir, 'check.minisig')
  const publicKey = Buffer.from(pair.public, 'base64').toString().trim().split(/\r?\n/)[1]
  for (const [platform, pkg] of Object.entries(manifest.platforms)) {
    const name = targets[platform]
    assert.equal(pkg.url, 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/download/' + tag + '/' + name)
    const file = join(publish, name)
    writeFileSync(sigFile, Buffer.from(pkg.signature, 'base64'))
    const verify = () => execFileSync('minisign', ['-VQ', '-m', file, '-P', publicKey, '-x', sigFile], { stdio: 'pipe' })
    assert.ok(verify().toString().trim().endsWith('version:' + app.version))
    writeFileSync(file, 'changed download')
    assert.throws(verify)
  }
})
