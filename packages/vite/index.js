import { spawn } from 'node:child_process'
import { readFile } from 'node:fs/promises'
import path from 'node:path'

const VIRTUAL_PREFIX = '\0vcss:'
const VIRTUAL_SUFFIX = '.css'

function stripQuery(id) {
  const query = id.indexOf('?')
  return query === -1 ? id : id.slice(0, query)
}

function isVcssRequest(source) {
  return stripQuery(source).endsWith('.vcss')
}

function virtualId(file) {
  return `${VIRTUAL_PREFIX}${file}${VIRTUAL_SUFFIX}`
}

function originalFile(id) {
  const clean = stripQuery(id)
  if (!clean.startsWith(VIRTUAL_PREFIX) || !clean.endsWith(VIRTUAL_SUFFIX)) {
    return null
  }
  return clean.slice(VIRTUAL_PREFIX.length, -VIRTUAL_SUFFIX.length)
}

function normalizeFile(file) {
  return path.resolve(file)
}

function formatDiagnostic(diagnostic) {
  const location = diagnostic.path
    ? `${diagnostic.path}:${diagnostic.line}:${diagnostic.column}`
    : `${diagnostic.line}:${diagnostic.column}`
  return `${location}: ${diagnostic.severity}: ${diagnostic.message}`
}

function formatErrors(errors) {
  return errors.map(formatDiagnostic).join('\n')
}

function parseSourceMap(sourceMap) {
  if (!sourceMap) {
    return null
  }
  try {
    return JSON.parse(sourceMap)
  } catch {
    return null
  }
}

// One transform process per module keeps the protocol stateless. Vite load
// hooks can run in parallel, so a long-lived server would need request
// multiplexing and cancellation. Measure before changing this.
function runVcss(options, request) {
  const command = options.command || process.env.VCSS_BIN || 'vcss'
  const args = ['transform', '--json']
  if (options.config) {
    args.push('--config', options.config)
  }
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      stdio: ['pipe', 'pipe', 'pipe'],
    })
    let stdout = ''
    let stderr = ''
    let settled = false
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true
        child.kill('SIGKILL')
        reject(new Error(`vcss transform timed out after 30s: ${request.filename}`))
      }
    }, 30_000)

    child.stdout.setEncoding('utf8')
    child.stderr.setEncoding('utf8')
    child.stdout.on('data', (chunk) => {
      stdout += chunk
    })
    child.stderr.on('data', (chunk) => {
      stderr += chunk
    })
    child.on('error', (error) => {
      if (!settled) {
        settled = true
        clearTimeout(timer)
        reject(error)
      }
    })
    child.stdin.on('error', (error) => {
      if (!settled) {
        settled = true
        clearTimeout(timer)
        reject(error)
      }
    })
    child.on('close', (code) => {
      if (settled) {
        return
      }
      settled = true
      clearTimeout(timer)
      let response
      try {
        response = JSON.parse(stdout)
      } catch {
        const detail = stderr.trim() || stdout.trim() || `exit code ${code}`
        reject(new Error(`vcss transform returned invalid JSON for ${request.filename}: ${detail}`))
        return
      }
      resolve(response)
    })

    try {
      child.stdin.end(JSON.stringify(request))
    } catch (error) {
      if (!settled) {
        settled = true
        clearTimeout(timer)
        reject(error)
      }
    }
  })
}

export default function vcss(options = {}) {
  /** @type {Map<string, string>} */
  const virtualByFile = new Map()
  /** @type {Map<string, Set<string>>} */
  const importersByDep = new Map()
  /** @type {Map<string, Set<string>>} */
  const depsByModule = new Map()

  function recordDependencies(id, file, deps) {
    virtualByFile.set(normalizeFile(file), id)
    const previous = depsByModule.get(id)
    if (previous) {
      for (const dep of previous) {
        const importers = importersByDep.get(dep)
        importers?.delete(id)
      }
    }
    const normalized = new Set()
    for (const dep of deps) {
      const resolved = path.isAbsolute(dep) ? dep : path.resolve(path.dirname(file), dep)
      normalized.add(resolved)
      let importers = importersByDep.get(resolved)
      if (!importers) {
        importers = new Set()
        importersByDep.set(resolved, importers)
      }
      importers.add(id)
    }
    depsByModule.set(id, normalized)
  }

  function affectedModules(file) {
    const normalized = normalizeFile(file)
    const affected = new Set()
    const direct = virtualByFile.get(normalized)
    if (direct) {
      affected.add(direct)
    }
    for (const id of importersByDep.get(normalized) || []) {
      affected.add(id)
    }
    return affected
  }

  return {
    name: 'vcss',
    enforce: 'pre',

    async resolveId(source, importer, resolveOptions) {
      if (!isVcssRequest(source)) {
        return null
      }
      const resolved = await this.resolve(source, importer, {
        ...resolveOptions,
        skipSelf: true,
      })
      const file = resolved?.id
      if (!file || file.startsWith('\0')) {
        return null
      }
      const clean = stripQuery(file)
      return virtualId(clean)
    },

    async load(id) {
      const file = originalFile(id)
      if (!file) {
        return null
      }
      const source = await readFile(file, 'utf8')
      const response = await runVcss(options, {
        filename: file,
        source,
        root: options.root,
        aliases: options.aliases,
        sourceMap: true,
        config: options.config,
      })
      if (response.errors?.length) {
        this.error({
          message: formatErrors(response.errors),
          id: file,
        })
      }
      for (const warning of response.warnings || []) {
        this.warn({
          message: formatDiagnostic(warning),
          id: file,
        })
      }
      for (const dep of response.deps || []) {
        const resolved = path.isAbsolute(dep) ? dep : path.resolve(path.dirname(file), dep)
        this.addWatchFile(resolved)
      }
      recordDependencies(stripQuery(id), file, response.deps || [])
      return {
        code: response.css,
        map: parseSourceMap(response.sourceMap),
      }
    },

    handleHotUpdate(ctx) {
      const affected = affectedModules(ctx.file)
      if (affected.size === 0) {
        return
      }
      const modules = []
      for (const id of affected) {
        const module = ctx.server.moduleGraph.getModuleById(id)
        if (module) {
          modules.push(module)
        }
      }
      if (modules.length === 0) {
        return
      }
      return modules
    },
  }
}
