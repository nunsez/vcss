import assert from 'node:assert/strict'
import { chmod, mkdtemp, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import vcss from '../index.js'

test('load compiles .vcss through the transform contract', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'vcss-vite-'))
  const file = path.join(dir, 'app.vcss')
  const command = path.join(dir, 'fake-vcss')
  await writeFile(file, '.a { color: red; }\n')
  await writeFile(
    command,
    `#!/bin/sh
cat >/dev/null
printf '%s' '{"version":1,"css":".a { color: red; }\\n","sourceMap":"{\\"version\\":3,\\"sources\\":[\\"app.vcss\\"]}","deps":[],"warnings":[],"errors":[]}'
`,
  )
  await chmod(command, 0o755)
  const plugin = vcss({ command })
  const watched = []
  const context = {
    addWatchFile(dep) {
      watched.push(dep)
    },
    error(error) {
      throw new Error(error.message)
    },
  }
  const result = await plugin.load.call(context, `\0vcss:${file}.css`)
  assert.equal(result.code, '.a { color: red; }\n')
  assert.equal(result.map.version, 3)
  assert.deepEqual(watched, [])
})

test('load reports transform warnings through Vite', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'vcss-vite-warn-'))
  const file = path.join(dir, 'warn.vcss')
  const command = path.join(dir, 'fake-vcss')
  await writeFile(file, '.a { color: red; }\n')
  await writeFile(
    command,
    `#!/bin/sh
cat >/dev/null
printf '%s' '{"version":1,"css":".a { color: red; }\\n","sourceMap":"","deps":[],"warnings":[{"severity":"warning","path":"warn.vcss","line":1,"column":1,"message":"unused mixin"}],"errors":[]}'
`,
  )
  await chmod(command, 0o755)
  const plugin = vcss({ command })
  const warnings = []
  const context = {
    addWatchFile() {},
    error(error) {
      throw new Error(error.message)
    },
    warn(warning) {
      warnings.push(warning)
    },
  }
  const result = await plugin.load.call(context, `\0vcss:${file}.css`)
  assert.equal(result.code, '.a { color: red; }\n')
  assert.equal(warnings.length, 1)
  assert.equal(warnings[0].id, file)
  assert.match(warnings[0].message, /unused mixin/)
})

test('load reports transform errors through Vite', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'vcss-vite-error-'))
  const file = path.join(dir, 'bad.vcss')
  const command = path.join(dir, 'fake-vcss')
  await writeFile(file, '.a { color: ; }\n')
  await writeFile(
    command,
    `#!/bin/sh
cat >/dev/null
printf '%s' '{"version":1,"css":"","sourceMap":"","deps":[],"warnings":[],"errors":[{"severity":"error","path":"bad.vcss","line":1,"column":6,"message":"declaration value is empty"}]}'
`,
  )
  await chmod(command, 0o755)
  const plugin = vcss({ command })
  const context = {
    addWatchFile() {},
    error(error) {
      throw new Error(error.message)
    },
  }
  await assert.rejects(
    () => plugin.load.call(context, `\0vcss:${file}.css`),
    /declaration value is empty/,
  )
})
