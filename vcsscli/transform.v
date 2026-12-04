module vcsscli

import json2
import vcss

const transform_help_text = 'usage: vcss transform [options] < request.json\n\nReads one JSON request from stdin and writes one JSON response to stdout.\n\noptions:\n  --config <path>      explicit .vcss.json5; otherwise discovered from filename\n  --json               accepted for symmetry; output is always JSON\n  -h, --help           show this help\n\nrequest:\n  { version?, filename, source, root?, aliases?, sourceMap?, config? }\n\nresponse:\n  { version, css, sourceMap, deps, warnings, errors }\n\nNo files are written. This is the embedding contract for Vite/Rollup and\nother tools.\n'

const transform_request_fields = ['version', 'filename', 'source', 'root', 'aliases', 'sourceMap',
	'config']

struct TransformRequest {
mut:
	version    int = 1
	filename   string
	source     ?string
	root       string
	aliases    map[string]string
	source_map bool @[json: 'sourceMap']
	config     string
}

struct TransformResponse {
mut:
	version        int = 1
	css            string
	source_map     string @[json: 'sourceMap']
	deps           []string
	deps_truncated bool @[json: 'depsTruncated']
	warnings       []JsonDiagnostic
	errors         []JsonDiagnostic
}

fn transform_error(message string) TransformResponse {
	return TransformResponse{
		version: 1
		errors:  [
			JsonDiagnostic{
				severity:   'error'
				source:     'vcss'
				category:   'usage'
				code:       'usage'
				path:       '<request>'
				line:       1
				column:     1
				end_line:   1
				end_column: 1
				message:    message
			},
		]
	}
}

fn transform_print(response TransformResponse) {
	println(json2.encode(response, escape_unicode: true, time_as_unix: true))
}

fn transform_error_diagnostics(err IError, filename string) ([]JsonDiagnostic, []JsonDiagnostic) {
	mut errors := []JsonDiagnostic{}
	mut warnings := []JsonDiagnostic{}
	if err is vcss.CompileErrors {
		for e in err.errors {
			errors << json_diagnostic_from_model(vcss.diagnostic_from_compile_error(e))
		}
		for w in err.warnings {
			warnings << json_diagnostic_from_model(vcss.diagnostic_from_compile_warning(w, false))
		}
		return errors, warnings
	}
	if err is vcss.CompileError {
		errors << json_diagnostic_from_model(vcss.diagnostic_from_compile_error(err))
		return errors, warnings
	}
	errors << diagnostics_report_io(filename, err.msg()).diagnostics[0]
	return errors, warnings
}

fn run_transform(args []string) !int {
	mut config_path := ''
	mut i := 0
	for i < args.len {
		a := args[i]
		if a == '-h' || a == '--help' {
			print(transform_help_text)
			return 0
		}
		if a == '--json' {
			i++
			continue
		}
		if a == '--config' {
			if i + 1 >= args.len {
				transform_print(transform_error('option --config requires a value'))
				return 2
			}
			config_path = args[i + 1]
			i += 2
			continue
		}
		if a.starts_with('--config=') {
			config_path = a['--config='.len..]
			i++
			continue
		}
		transform_print(transform_error('unknown transform option "${a}"'))
		return 2
	}
	raw := read_stdin() or {
		transform_print(transform_error(err.msg()))
		return 2
	}
	object := json2.decode[map[string]json2.Any](raw) or {
		transform_print(transform_error('invalid transform request: ${err.msg()}'))
		return 2
	}
	for field, _ in object {
		if field !in transform_request_fields {
			transform_print(transform_error('unknown transform request field "${field}"'))
			return 2
		}
	}
	request := json2.decode[TransformRequest](raw) or {
		transform_print(transform_error('invalid transform request: ${err.msg()}'))
		return 2
	}
	if request.version != 1 {
		transform_print(transform_error('unsupported transform request version ${request.version}; expected 1'))
		return 2
	}
	if request.filename == '' {
		transform_print(transform_error('transform request requires "filename"'))
		return 2
	}
	source := request.source or {
		transform_print(transform_error('transform request requires "source"'))
		return 2
	}
	mut project := vcss.ProjectConfig{}
	if config_path != '' {
		project = vcss.load_project_config(config_path) or {
			transform_print(transform_error(err.msg()))
			return 2
		}
	} else if request.config != '' {
		project = vcss.load_project_config(request.config) or {
			transform_print(transform_error(err.msg()))
			return 2
		}
	} else {
		project = vcss.project_config_for(request.filename) or { vcss.ProjectConfig{} }
	}
	mut root := request.root
	if root == '' && project.root != '' {
		root = project.resolve_project_path(project.root)
	}
	mut aliases := map[string]string{}
	for key, target in project.aliases {
		aliases[key] = project.resolve_project_path(target)
	}
	for key, target in request.aliases {
		aliases[key] = target
	}
	result := vcss.compile_result(source, request.filename,
		root:       root
		aliases:    aliases
		source_map: request.source_map
	) or {
		graph := vcss.collect_dependency_graph(source, request.filename,
			root:    root
			aliases: aliases
		)
		errors, warnings := transform_error_diagnostics(err, request.filename)
		transform_print(TransformResponse{
			version:        1
			deps:           graph.paths
			deps_truncated: graph.truncated
			warnings:       warnings
			errors:         errors
		})
		return 1
	}
	mut warnings := []JsonDiagnostic{cap: result.warnings.len}
	for warning in result.warnings {
		warnings << json_diagnostic_from_model(vcss.diagnostic_from_compile_warning(warning,
			false))
	}
	transform_print(TransformResponse{
		version:    1
		css:        result.css
		source_map: result.source_map
		deps:       result.deps
		warnings:   warnings
	})
	return 0
}
