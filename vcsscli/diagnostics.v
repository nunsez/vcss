module vcsscli

import vcss

// JsonDiagnosticsReport is the machine-readable form of --diagnostics=json.
struct JsonDiagnosticsReport {
	version       int
	error_count   int @[json: 'error_count']
	warning_count int @[json: 'warning_count']
	diagnostics   []JsonDiagnostic
}

// JsonDiagnostic is one error or warning in the diagnostics report.
struct JsonDiagnostic {
	severity           string
	category           string
	code               string
	layer              string
	pass               string
	path               string
	line               int
	column             int
	message            string
	snippet            string
	includes           []JsonInclude
	includes_truncated bool @[json: 'includes_truncated']
}

// JsonInclude is one `included from` frame attached to an error.
struct JsonInclude {
	path   string
	line   int
	column int
}

fn json_diagnostic_from_error(e vcss.CompileError) JsonDiagnostic {
	mut includes := []JsonInclude{cap: e.includes.len}
	for frame in e.includes {
		includes << JsonInclude{
			path:   frame.path
			line:   frame.line
			column: frame.col
		}
	}
	return JsonDiagnostic{
		severity:           'error'
		category:           e.category.str()
		code:               e.category.diagnostic_code()
		layer:              'core'
		pass:               ''
		path:               e.path
		line:               e.span.line
		column:             e.span.col
		message:            e.message
		snippet:            e.snippet
		includes:           includes
		includes_truncated: e.includes_truncated
	}
}

fn json_diagnostic_from_warning(w vcss.CompileWarning, as_error bool) JsonDiagnostic {
	mut includes := []JsonInclude{cap: w.includes.len}
	for frame in w.includes {
		includes << JsonInclude{
			path:   frame.path
			line:   frame.line
			column: frame.col
		}
	}
	return JsonDiagnostic{
		severity:           if as_error { 'error' } else { 'warning' }
		category:           w.category.str()
		code:               w.category.diagnostic_code()
		layer:              w.layer.str()
		pass:               w.pass
		path:               w.path
		line:               w.span.line
		column:             w.span.col
		message:            w.message
		includes:           includes
		includes_truncated: w.includes_truncated
	}
}

// diagnostics_report converts a CheckResult into the stable JSON shape.
fn diagnostics_report(result vcss.CheckResult, warnings_as_errors bool) JsonDiagnosticsReport {
	mut diagnostics := []JsonDiagnostic{cap: result.errors.len + result.warnings.len}
	for e in result.errors {
		diagnostics << json_diagnostic_from_error(e)
	}
	for w in result.warnings {
		diagnostics << json_diagnostic_from_warning(w, warnings_as_errors)
	}
	return JsonDiagnosticsReport{
		version:       1
		error_count:   result.errors.len
		warning_count: result.warnings.len
		diagnostics:   diagnostics
	}
}

fn diagnostics_report_io(path string, message string) JsonDiagnosticsReport {
	return JsonDiagnosticsReport{
		version:       1
		error_count:   1
		warning_count: 0
		diagnostics:   [
			JsonDiagnostic{
				severity: 'error'
				category: 'io'
				code:     'io'
				layer:    'core'
				pass:     ''
				path:     path
				line:     1
				column:   1
				message:  message
			},
		]
	}
}
