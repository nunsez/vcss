module vcsscli

import vcss

// JsonDiagnosticsReport is the machine-readable form of --diagnostics=json.
struct JsonDiagnosticsReport {
mut:
	version       int
	error_count   int @[json: 'error_count']
	warning_count int @[json: 'warning_count']
	diagnostics   []JsonDiagnostic
}

// JsonDiagnostic is one error or warning in the diagnostics report.
struct JsonDiagnostic {
	severity           string
	source             string
	category           string
	code               string
	path               string
	line               int
	column             int
	end_line           int @[json: 'end_line']
	end_column         int @[json: 'end_column']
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

fn json_diagnostic_from_model(d vcss.Diagnostic) JsonDiagnostic {
	mut includes := []JsonInclude{cap: d.related.len}
	for frame in d.related {
		includes << JsonInclude{
			path:   frame.path
			line:   frame.range.start.line
			column: frame.range.start.column
		}
	}
	return JsonDiagnostic{
		severity:           d.severity.str()
		source:             d.source
		category:           d.category
		code:               d.code
		path:               d.path
		line:               d.range.start.line
		column:             d.range.start.column
		end_line:           d.range.end.line
		end_column:         d.range.end.column
		message:            d.message
		snippet:            d.snippet
		includes:           includes
		includes_truncated: d.related_truncated
	}
}

// diagnostics_report converts a CheckResult into the stable JSON shape.
fn diagnostics_report(result vcss.CheckResult, warnings_as_errors bool) JsonDiagnosticsReport {
	model := vcss.diagnostics_from_check(result, warnings_as_errors)
	mut diagnostics := []JsonDiagnostic{cap: model.diagnostics.len}
	for d in model.diagnostics {
		diagnostics << json_diagnostic_from_model(d)
	}
	return JsonDiagnosticsReport{
		version:       model.version
		error_count:   model.error_count
		warning_count: model.warning_count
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
				severity:   'error'
				source:     'vcss'
				category:   'io'
				code:       'io'
				path:       path
				line:       1
				column:     1
				end_line:   1
				end_column: 1
				message:    message
			},
		]
	}
}
