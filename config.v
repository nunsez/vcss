module vcss

import os
import json2

// ProjectConfig is the small tooling config read from `.vcss.json5`. It is not
// a build system: it carries module paths, warning policy and lint defaults
// that the CLI and LSP must agree on.
pub struct ProjectConfig {
pub mut:
	path     string
	root     string
	aliases  map[string]string
	lint     ProjectLint
	warnings ProjectWarnings
}

// ProjectLintOverride applies lint settings to matching files.
pub struct ProjectLintOverride {
pub mut:
	files    []string
	rules    []string
	ignore   []string
	severity map[string]string
}

pub struct ProjectLint {
pub mut:
	enabled      bool = true
	rules        []string
	ignore       []string
	max_warnings int = -1 @[json: 'maxWarnings']
	severity     map[string]string
	overrides    []ProjectLintOverride
	baseline     string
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

// parse_project_config decodes JSON5 into the project config and validates the
// explicit alias table and lint overrides. json2 is the original JSON5
// implementation: comments, unquoted keys, single quotes, trailing commas and
// hex numbers are accepted.
pub fn parse_project_config(text string) !ProjectConfig {
	cfg := json2.decode[ProjectConfig](text, json5: true, strict: true) or {
		return error('invalid .vcss.json5: ${err.msg()}')
	}
	for key, target in cfg.aliases {
		if key == '' || key.contains('*') || key.contains('?') {
			return error('invalid .vcss.json5 alias "${key}": aliases are explicit, not globs')
		}
		if target == '' {
			return error('invalid .vcss.json5 alias "${key}": target is empty')
		}
	}
	for override in cfg.lint.overrides {
		if override.files.len == 0 {
			return error('invalid .vcss.json5 lint override: "files" must not be empty')
		}
	}
	for rule in cfg.lint.ignore {
		if rule == 'all' {
			return error('invalid .vcss.json5 lint ignore: "all" is only valid in "rules"')
		}
	}
	for rule, value in cfg.lint.severity {
		if rule == '' {
			return error('invalid .vcss.json5 lint severity: rule name is empty')
		}
		if rule == 'all' {
			return error('invalid .vcss.json5 lint severity: "all" is not supported')
		}
		if value !in ['off', 'hint', 'warning', 'error'] {
			return error('invalid .vcss.json5 lint severity "${value}" for "${rule}"')
		}
	}
	for override in cfg.lint.overrides {
		for rule in override.ignore {
			if rule == 'all' {
				return error('invalid .vcss.json5 lint override ignore: "all" is only valid in "rules"')
			}
		}
		for rule, value in override.severity {
			if rule == '' {
				return error('invalid .vcss.json5 lint override: rule name is empty')
			}
			if rule == 'all' {
				return error('invalid .vcss.json5 lint override severity: "all" is not supported')
			}
			if value !in ['off', 'hint', 'warning', 'error'] {
				return error('invalid .vcss.json5 lint override severity "${value}" for "${rule}"')
			}
		}
	}
	return cfg
}

// load_project_config reads one explicit config file.
pub fn load_project_config(path string) !ProjectConfig {
	text := os.read_file(path) or { return error('cannot read config "${path}": ${err.msg()}') }
	mut cfg := parse_project_config(text)!
	// Keep config_dir() absolute even when the caller passed a relative
	// --config path; lint override globs are matched against it.
	cfg.path = os.abs_path(path)
	return cfg
}

// find_project_config walks from start_dir to the filesystem root and returns
// the first `.vcss.json5`.
pub fn find_project_config(start_dir string) ?string {
	mut dir := if start_dir == '' { os.getwd() } else { os.abs_path(start_dir) }
	for {
		candidate := os.join_path(dir, '.vcss.json5')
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
