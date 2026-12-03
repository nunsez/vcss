module vcss

import os
import x.jsonc

// ProjectConfig is the small tooling config read from `vcss.jsonc`. It is not
// a build system: it only carries paths, warning policy and lint defaults that
// the CLI and LSP must agree on.
pub struct ProjectConfig {
pub mut:
	path            string
	root            string
	aliases         map[string]string
	target_browsers []string @[json: 'targetBrowsers']
	output          ProjectOutput
	lint            ProjectLint
	warnings        ProjectWarnings
}

pub struct ProjectOutput {
pub mut:
	dir        string @[json: 'dir']
	source_map bool   @[json: 'sourceMap']
}

pub struct ProjectLint {
pub mut:
	rules        []string
	ignore       []string
	max_warnings int = -1 @[json: 'maxWarnings']
}

pub struct ProjectWarnings {
pub mut:
	as_errors bool @[json: 'asErrors']
}

// config_dir returns the directory that owns the config file. Relative paths in
// the config are resolved against it.
pub fn (c &ProjectConfig) config_dir() string {
	if c.path == '' {
		return ''
	}
	return os.dir(c.path)
}

// parse_project_config decodes JSONC into the project config and validates the
// explicit alias table. Comments and trailing commas are accepted by x.jsonc.
pub fn parse_project_config(text string) !ProjectConfig {
	value := jsonc.parse_opts(text, allow_trailing_comma: true) or {
		return error('invalid vcss.jsonc: ${err.msg()}')
	}
	mut cfg := jsonc.decode_any[ProjectConfig](value) or {
		return error('invalid vcss.jsonc: ${err.msg()}')
	}
	for key, target in cfg.aliases {
		if key == '' || key.contains('*') || key.contains('?') {
			return error('invalid vcss.jsonc alias "${key}": aliases are explicit, not globs')
		}
		if target == '' {
			return error('invalid vcss.jsonc alias "${key}": target is empty')
		}
	}
	return cfg
}

// load_project_config reads one explicit config file.
pub fn load_project_config(path string) !ProjectConfig {
	text := os.read_file(path) or { return error('cannot read config "${path}": ${err.msg()}') }
	mut cfg := parse_project_config(text)!
	cfg.path = path
	return cfg
}

// find_project_config walks from start_dir to the filesystem root and returns
// the first `vcss.jsonc`.
pub fn find_project_config(start_dir string) ?string {
	mut dir := if start_dir == '' { os.getwd() } else { os.abs_path(start_dir) }
	for {
		candidate := os.join_path(dir, 'vcss.jsonc')
		if os.is_file(candidate) {
			return candidate
		}
		parent := os.dir(dir)
		if parent == dir || parent == '' {
			return none
		}
		dir = parent
	}
}

// project_config_for discovers and loads the config for a file or directory.
pub fn project_config_for(start string) ?ProjectConfig {
	dir := if start == '' || start == '-' {
		os.getwd()
	} else if os.is_dir(start) {
		start
	} else {
		os.dir(os.abs_path(start))
	}
	path := find_project_config(dir) or { return none }
	return load_project_config(path) or { return none }
}

// resolve_project_path resolves a config-relative path against the config
// directory. Absolute paths are returned unchanged.
pub fn (c &ProjectConfig) resolve_project_path(path string) string {
	if path == '' || os.is_abs_path(path) {
		return path
	}
	base := c.config_dir()
	if base == '' {
		return path
	}
	return os.norm_path(os.join_path(base, path))
}
