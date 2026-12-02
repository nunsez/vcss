module langserver

import json2

// UnknownPropertySeverity controls the LSP-only unknown-property diagnostic.
// The compiler never reports CSS property errors; this setting only changes
// what the language server publishes.
enum UnknownPropertySeverity {
	off
	hint
	warning
}

fn parse_unknown_property_severity(v json2.Any) ?UnknownPropertySeverity {
	match any_str(v) {
		'off' { return .off }
		'hint' { return .hint }
		'warning' { return .warning }
		else { return none }
	}
}

// apply_lsp_settings reads `vcss.css.unknownProperties` from an LSP settings
// object. Unknown or malformed values leave the current setting unchanged.
fn apply_lsp_settings(mut config ServerConfig, settings json2.Any) {
	css := any_get(any_get(settings, 'vcss'), 'css')
	if severity := parse_unknown_property_severity(any_get(css, 'unknownProperties')) {
		config.unknown_properties = severity
	}
}
