module langserver

import os
import vcss

// LspConfigState is the resolved lint configuration for one document. `path`
// is empty when no vcss.config was found; `error_message` carries a malformed
// config so the editor can show it instead of silently falling back.
struct LspConfigState {
	path          string
	sig           vcss.SourceSig
	passes        []string
	enabled       bool
	error_message string
}

// LspConfigCache caches config discovery per config path. The signature is the
// same content-hash used by the module cache, so touch/copy/checkout without an
// edit does not reload the file.
struct LspConfigCache {
mut:
	entries map[string]LspConfigState
}

fn new_lsp_config_cache() LspConfigCache {
	return LspConfigCache{
		entries: map[string]LspConfigState{}
	}
}

fn config_stop_root(path string, roots []string) string {
	abs := os.abs_path(path)
	for root in roots {
		r := os.abs_path(root)
		if abs == r || abs.starts_with(r + os.path_separator) {
			return r
		}
	}
	return ''
}

fn (mut c LspConfigCache) resolve(path string, roots []string) LspConfigState {
	start := if path == '' { os.getwd() } else { os.dir(os.abs_path(path)) }
	found := vcss.find_config(start, config_stop_root(path, roots)) or {
		return LspConfigState{
			passes:  vcss.default_lint_pass_names()
			enabled: true
		}
	}
	sig := vcss.file_signature(found)
	if cached := c.entries[found] {
		if cached.sig.same_content(sig) {
			return cached
		}
	}
	cfg := vcss.load_config(found) or {
		state := LspConfigState{
			path:          found
			sig:           sig
			passes:        vcss.default_lint_pass_names()
			enabled:       true
			error_message: err.msg()
		}
		c.entries[found] = state
		return state
	}
	passes := cfg.lint.resolve(vcss.default_lint_pass_names())
	state := LspConfigState{
		path:    found
		sig:     sig
		passes:  passes
		enabled: passes.len > 0
	}
	c.entries[found] = state
	return state
}
