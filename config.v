module vcss

import os

// ProjectConfig is the parsed `vcss.config` file. The format is deliberately
// small: an INI-style `[lint]` section with comma-separated pass names. Unknown
// sections, keys and passes are errors, so a typo never silently disables a
// check.
pub struct ProjectConfig {
pub mut:
	lint LintConfig
}

// LintConfig is the `[lint]` section.
pub struct LintConfig {
pub:
	passes  []string
	disable []string
}

// resolve merges the configured passes with the default set. `disable` removes
// passes from either source.
pub fn (c LintConfig) resolve(defaults []string) []string {
	base := if c.passes.len > 0 { c.passes } else { defaults }
	mut out := []string{}
	for name in base {
		if name !in c.disable && name !in out {
			out << name
		}
	}
	return out
}

fn config_error(path string, line int, message string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     path
			span:     Span{
				line: line
				col:  1
			}
			category: .user
			message:  message
		}]
	})
}

// find_config walks from start_dir up to stop_dir (inclusive) or the
// filesystem root and returns the first `vcss.config` file.
pub fn find_config(start_dir string, stop_dir string) ?string {
	mut dir := os.abs_path(start_dir)
	stop := if stop_dir != '' { os.abs_path(stop_dir) } else { '' }
	for {
		path := os.join_path(dir, 'vcss.config')
		if os.exists(path) {
			return path
		}
		if stop != '' && dir == stop {
			return none
		}
		parent := os.dir(dir)
		if parent == dir {
			return none
		}
		dir = parent
	}
}

// load_config parses a `vcss.config` file.
pub fn load_config(path string) !ProjectConfig {
	text := os.read_file(path) or {
		return config_error(path, 1, 'cannot read config: ${err.msg()}')
	}
	mut cfg := ProjectConfig{}
	mut section := ''
	mut seen := map[string]bool{}
	for idx, raw in text.split_into_lines() {
		line_no := idx + 1
		line := raw.trim_space()
		if line == '' || line.starts_with('#') || line.starts_with(';') {
			continue
		}
		if line.starts_with('[') {
			if !line.ends_with(']') {
				return config_error(path, line_no, 'malformed section header')
			}
			section = line[1..line.len - 1].trim_space()
			if section != 'lint' {
				return config_error(path, line_no, 'unknown section "[${section}]"')
			}
			continue
		}
		eq := line.index('=') or {
			return config_error(path, line_no, 'expected "key = value"')
		}
		key := line[..eq].trim_space()
		value := line[eq + 1..].trim_space()
		if section == '' {
			return config_error(path, line_no, 'key "${key}" is outside a section')
		}
		full := '${section}.${key}'
		if seen[full] {
			return config_error(path, line_no, 'duplicate key "${key}"')
		}
		seen[full] = true
		names := split_config_list(value)
		match key {
			'passes' {
				cfg.lint = LintConfig{
					passes:  names
					disable: cfg.lint.disable
				}
			}
			'disable' {
				cfg.lint = LintConfig{
					passes:  cfg.lint.passes
					disable: names
				}
			}
			else { return config_error(path, line_no, 'unknown key "${key}" in [lint]') }
		}
	}
	for name in cfg.lint.passes {
		parse_lint_pass(name) or {
			return config_error(path, 1, 'unknown lint pass "${name}"')
		}
	}
	for name in cfg.lint.disable {
		parse_lint_pass(name) or {
			return config_error(path, 1, 'unknown lint pass "${name}"')
		}
	}
	return cfg
}

fn split_config_list(value string) []string {
	mut out := []string{}
	for part in value.split(',') {
		name := part.trim_space()
		if name != '' {
			out << name
		}
	}
	return out
}
