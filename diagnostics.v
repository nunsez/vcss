module vcss

// DiagnosticSeverity is the stable severity vocabulary shared by the compiler,
// lint and tooling adapters.
pub enum DiagnosticSeverity {
	error
	warning
	info
	hint
}

// str returns the wire spelling of the severity.
pub fn (s DiagnosticSeverity) str() string {
	return match s {
		.error { 'error' }
		.warning { 'warning' }
		.info { 'info' }
		.hint { 'hint' }
	}
}

// DiagnosticPosition is one 1-based position. LSP adapters subtract one when
// they translate to UTF-16 protocol positions.
pub struct DiagnosticPosition {
pub:
	line   int
	column int
}

pub struct DiagnosticRange {
pub:
	start DiagnosticPosition
	end   DiagnosticPosition
}

pub struct DiagnosticRelated {
pub:
	path    string
	range   DiagnosticRange
	message string
}

pub struct DiagnosticEdit {
pub:
	path     string
	range    DiagnosticRange
	new_text string
}

pub struct DiagnosticFix {
pub:
	title string
	edits []DiagnosticEdit
}

// Diagnostic is the versioned envelope. Compile, lint and LSP adapters keep
// their own wire shapes, but build them from this model.
pub struct Diagnostic {
pub:
	severity          DiagnosticSeverity
	code              string
	source            string
	category          string
	path              string
	range             DiagnosticRange
	message           string
	snippet           string
	related           []DiagnosticRelated
	related_truncated bool
	fix               ?DiagnosticFix
}

pub struct DiagnosticReport {
pub:
	version       int = 1
	error_count   int
	warning_count int
	diagnostics   []Diagnostic
}

fn diagnostic_range(span Span) DiagnosticRange {
	pos := DiagnosticPosition{
		line:   span.line
		column: span.col
	}
	return DiagnosticRange{
		start: pos
		end:   pos
	}
}

fn related_from_includes(includes []IncludeFrame) []DiagnosticRelated {
	mut out := []DiagnosticRelated{cap: includes.len}
	for frame in includes {
		pos := DiagnosticPosition{
			line:   frame.line
			column: frame.col
		}
		out << DiagnosticRelated{
			path:    frame.path
			range:   DiagnosticRange{
				start: pos
				end:   pos
			}
			message: 'included from'
		}
	}
	return out
}

// diagnostic_from_compile_error converts one compiler error.
pub fn diagnostic_from_compile_error(e CompileError) Diagnostic {
	return Diagnostic{
		severity:          .error
		code:              e.category.diagnostic_code()
		source:            'vcss'
		category:          e.category.str()
		path:              e.path
		range:             diagnostic_range(e.span)
		message:           e.message
		snippet:           e.snippet
		related:           related_from_includes(e.includes)
		related_truncated: e.includes_truncated
	}
}

// diagnostic_from_compile_warning converts one @warn result. `as_error` mirrors
// --warnings-as-errors without changing the underlying category.
pub fn diagnostic_from_compile_warning(w CompileWarning, as_error bool) Diagnostic {
	return Diagnostic{
		severity:          if as_error { .error } else { .warning }
		code:              w.category.diagnostic_code()
		source:            'vcss'
		category:          w.category.str()
		path:              w.path
		range:             diagnostic_range(w.span)
		message:           w.message
		related:           related_from_includes(w.includes)
		related_truncated: w.includes_truncated
	}
}

// diagnostics_from_check builds one report from a check result.
pub fn diagnostics_from_check(result CheckResult, warnings_as_errors bool) DiagnosticReport {
	mut diagnostics := []Diagnostic{cap: result.errors.len + result.warnings.len}
	for e in result.errors {
		diagnostics << diagnostic_from_compile_error(e)
	}
	for w in result.warnings {
		diagnostics << diagnostic_from_compile_warning(w, warnings_as_errors)
	}
	return DiagnosticReport{
		error_count:   result.errors.len
		warning_count: result.warnings.len
		diagnostics:   diagnostics
	}
}
