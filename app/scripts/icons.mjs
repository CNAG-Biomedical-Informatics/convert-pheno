import { copyFileSync, mkdtempSync, readdirSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { run } from '@tauri-apps/cli'

// Tauri also generates mobile resources. Only publish the desktop icons.
const output = mkdtempSync(join(tmpdir(), 'convert-pheno-icons-'))
try {
  await run(['icon', 'public/convert-pheno-mark.svg', '--output', output])
  for (const file of readdirSync(output, { withFileTypes: true })) {
    if (file.isFile()) copyFileSync(join(output, file.name), join('src-tauri/icons', file.name))
  }
  copyFileSync(join(output, 'icon.png'), '../docs-site/static/img/convert-pheno-mark.png')
} finally {
  rmSync(output, { recursive: true, force: true })
}
