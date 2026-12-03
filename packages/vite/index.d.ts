import type { Plugin } from 'vite'

export interface VcssOptions {
  /** vcss executable. Defaults to VCSS_BIN or "vcss". */
  command?: string
  /** Explicit .vcss.json5 path. Defaults to discovery from the input file. */
  config?: string
  /** Override root from .vcss.json5. */
  root?: string
  /** Override aliases from .vcss.json5. */
  aliases?: Record<string, string>
}

export default function vcss(options?: VcssOptions): Plugin
