module vcsscli

import crypto.sha256
import os
import vcss

struct BuildEntry {
mut:
	input       string
	output      string
	output_tmpl string
	source_map  bool
}

struct BuildPlan {
mut:
	entries []BuildEntry
	stdout  bool
	cfg     vcss.ProjectConfig
	has_cfg bool
}

fn effective_project_config(opts &Options) vcss.ProjectConfig {
	mut cfg := vcss.ProjectConfig{}
	if opts.has_project_config {
		cfg = opts.project_config
	}
	if cfg.output.dir == '' {
		cfg.output.dir = 'dist'
	}
	if cfg.output.file_names == '' {
		cfg.output.file_names = '[name].css'
	}
	return cfg
}

fn resolve_inputs(opts &Options) !([]string, bool) {
	mut raw := []string{}
	mut from_config := false
	if opts.inputs.len > 0 {
		raw = opts.inputs.clone()
	} else if opts.has_project_config && opts.project_config.input.len > 0 {
		raw = opts.project_config.input.clone()
		from_config = true
	}
	if raw.len == 0 {
		fail_usage('missing <input>')!
	}
	mut out := []string{}
	mut seen := map[string]bool{}
	mut stdin_count := 0
	for input in raw {
		if input == '-' {
			stdin_count++
			out << input
			continue
		}
		resolved := if from_config {
			opts.project_config.resolve_project_path(input)
		} else {
			input
		}
		key := normalized(resolved)
		if key !in seen {
			seen[key] = true
			out << resolved
		}
	}
	if stdin_count > 0 && out.len > 1 {
		fail_usage('stdin (-) cannot be combined with other inputs')!
	}
	return out, from_config
}

fn make_build_plan(opts &Options, inputs []string, from_config bool) !BuildPlan {
	mut plan := BuildPlan{
		cfg:     effective_project_config(opts)
		has_cfg: opts.has_project_config
	}
	cfg := plan.cfg
	if opts.has_out {
		if opts.out == '' {
			fail_usage('option -o requires a non-empty path')!
		}
		if inputs.len != 1 {
			fail_usage('-o requires exactly one input')!
		}
		if inputs[0] == '-' {
			if opts.out != '-' {
				fail_usage('-o with stdin requires -o -')!
			}
		}
		if opts.out == '-' {
			plan.stdout = true
			plan.entries << BuildEntry{ input: inputs[0] }
			return plan
		}
		plan.entries << BuildEntry{
			input:      inputs[0]
			output:     opts.out
			source_map: opts.source_map || cfg.output.source_map
		}
		return plan
	}
	if inputs.len == 1 && !from_config {
		plan.stdout = true
		plan.entries << BuildEntry{ input: inputs[0] }
		return plan
	}
	for input in inputs {
		if input == '-' {
			fail_usage('stdin requires exactly one input and -o -')!
		}
		mut entry := BuildEntry{
			input:       input
			output_tmpl: cfg.output.file_names
			source_map:  opts.source_map || cfg.output.source_map
		}
		if !entry.output_tmpl.contains('[hash') {
			entry.output = output_path_for(cfg, input, entry.output_tmpl, '')!
		}
		plan.entries << entry
	}
	return plan
}

fn output_base_dir(cfg vcss.ProjectConfig) string {
	if cfg.path != '' {
		return cfg.config_dir()
	}
	return os.getwd()
}

fn output_path_for(cfg vcss.ProjectConfig, input string, template string, hash string) !string {
	abs_input := os.abs_path(input)
	mut name := os.file_name(abs_input)
	ext := os.file_ext(name)
	if ext != '' {
		name = name[..name.len - ext.len]
	}
	mut dir := ''
	if template.contains('[dir]') {
		rel := os.path_rel(output_base_dir(cfg), os.dir(abs_input)) or { '.' }
		if rel == '.' {
			dir = ''
		} else if rel == '..' || rel.starts_with('../') || rel.starts_with('..\\') {
			return error('input "${input}" is outside the config directory; [dir] cannot be used')
		} else {
			dir = rel
		}
	}
	rendered := render_output_template(template, name, dir, 'css', hash)!
	if rendered == '' {
		return error('output.fileNames produced an empty path for "${input}"')
	}
	mut out_dir := cfg.resolve_project_path(cfg.output.dir)
	if out_dir == '' {
		out_dir = cfg.output.dir
	}
	out := os.norm_path(os.join_path(out_dir, rendered))
	rel := os.path_rel(out_dir, out) or { rendered }
	if rel == '..' || rel.starts_with('../') || rel.starts_with('..\\') {
		return error('output.fileNames escapes output.dir for "${input}"')
	}
	return out
}

fn render_output_template(template string, name string, dir string, ext string, hash string) !string {
	mut out := ''
	mut i := 0
	for i < template.len {
		if template[i] != `[` {
			out += template[i..i + 1]
			i++
			continue
		}
		end := template[i..].index_u8(`]`) + i
		if end < i {
			return error('unclosed output placeholder')
		}
		token := template[i + 1..end]
		match token {
			'name' { out += name }
			'dir' { out += dir }
			'ext' { out += ext }
			'hash' { out += hash_prefix(hash, 8) }
			else {
				if token.starts_with('hash:') {
					length := token['hash:'.len..].int()
					out += hash_prefix(hash, length)
				} else {
					return error('unknown output placeholder [${token}]')
				}
			}
		}
		i = end + 1
	}
	return out
}

fn hash_prefix(hash string, length int) string {
	if hash == '' {
		return ''
	}
	n := if length > hash.len { hash.len } else { length }
	return hash[..n]
}

fn finalize_build_entry(mut entry BuildEntry, cfg vcss.ProjectConfig, css string) ! {
	if entry.output != '' {
		return
	}
	hash := sha256.hexhash(css)
	entry.output = output_path_for(cfg, entry.input, entry.output_tmpl, hash)!
}

fn check_build_collisions(plan &BuildPlan) ! {
	mut seen := map[string]string{}
	for entry in plan.entries {
		if entry.output == '' {
			continue
		}
		key := normalized(entry.output)
		if previous := seen[key] {
			return error('output collision: "${previous}" and "${entry.input}" both map to "${entry.output}"')
		}
		seen[key] = entry.input
	}
}

fn clean_output_dir(plan &BuildPlan, inputs []string) ! {
	if !plan.cfg.output.clean || plan.stdout {
		return
	}
	out_dir := plan.cfg.resolve_project_path(plan.cfg.output.dir)
	if out_dir == '' {
		return
	}
	out_abs := os.norm_path(os.abs_path(out_dir))
	if out_abs == '/' || out_abs == '' {
		return error('refusing to clean the filesystem root')
	}
	mut protected := [
		os.norm_path(os.abs_path(os.getwd())),
		os.norm_path(os.abs_path(output_base_dir(plan.cfg))),
	]
	if plan.cfg.root != '' {
		protected << os.norm_path(os.abs_path(plan.cfg.resolve_project_path(plan.cfg.root)))
	}
	for input in inputs {
		if input == '-' {
			continue
		}
		protected << os.norm_path(os.abs_path(os.dir(input)))
	}
	for path in protected {
		if out_abs == path {
			return error('refusing to clean protected directory "${out_abs}"')
		}
	}
	if os.exists(out_abs) {
		os.rmdir_all(out_abs) or {
			return error('cannot clean output directory "${out_abs}": ${err.msg()}')
		}
	}
	os.mkdir_all(out_abs, os.MkdirParams{}) or {
		return error('cannot create output directory "${out_abs}": ${err.msg()}')
	}
}

fn planned_output(entry BuildEntry) !string {
	if entry.output == '' {
		return error('output name uses [hash] and is unavailable before compilation')
	}
	return entry.output
}
