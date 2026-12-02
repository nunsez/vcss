module langserver

import cssdata
import json2
import vcss

// css_humanize turns the token-like values used by mdn-data into readable
// text. Unknown tokens are kept verbatim so new data never disappears.
fn css_humanize(value string) string {
	if value == '' {
		return ''
	}
	mut parts := []string{}
	for part in value.split(', ') {
		parts << css_humanize_token(part)
	}
	return parts.join(', ')
}

fn css_humanize_token(token string) string {
	return match token {
		'allElements' { 'all elements' }
		'allElementsAndText' { 'all elements and text' }
		'allElementsAndPseudos' { 'all elements and pseudo-elements' }
		'allElementsSVGContainerElements' { 'all elements, SVG container elements' }
		'allElementsExceptTableElementsWhenCollapse' {
			'all elements except table elements when border-collapse is collapse'
		}
		'nonReplacedBlockAndInlineBlockElements' { 'non-replaced block and inline-block elements' }
		'seeProse' { 'see prose' }
		'dependsOnUserAgent' { 'depends on user agent' }
		'noneButOverriddenInUserAgentCSS' { 'none, but overridden in user-agent CSS' }
		'asSpecified' { 'as specified' }
		'asSpecifiedWithVarsSubstituted' { 'as specified, with var() substituted' }
		'asSpecifiedRelativeToAbsoluteLengths' { 'as specified, with lengths made absolute' }
		'computedColor' { 'computed color' }
		'percentageAsSpecifiedOrAbsoluteLength' { 'percentage as specified or absolute length' }
		'lengthAbsolutePercentageAsSpecifiedOtherwiseAuto' {
			'absolute length; percentage as specified; otherwise auto'
		}
		'absoluteLength' { 'absolute length' }
		'absoluteLengthOrPercentage' { 'absolute length or percentage' }
		'perGrammar' { 'per grammar' }
		'uniqueOrder' { 'unique order' }
		'orderOfAppearance' { 'order of appearance' }
		'byComputedValueType' { 'by computed value type' }
		'byComputedValue' { 'by computed value' }
		'notAnimatable' { 'not animatable' }
		'discrete' { 'discrete' }
		'lpc' { 'length, percentage or calc()' }
		'no' { 'no' }
		'standard' { 'standard' }
		'nonstandard' { 'nonstandard' }
		'experimental' { 'experimental' }
		'obsolete' { 'obsolete' }
		else { token }
	}
}

fn css_status_line(status string) string {
	return match status {
		'nonstandard' { '⚠️ Nonstandard.' }
		'experimental' { '⚠️ Experimental.' }
		'obsolete' { '⚠️ Obsolete.' }
		else { '' }
	}
}

fn css_syntax_block(syntax string) string {
	if syntax == '' {
		return ''
	}
	return '```css\n${syntax}\n```'
}

// css_property_markdown renders the structured MDN data for a property. It
// deliberately avoids prose: the hover is a reference card plus the MDN link.
fn css_property_markdown(p cssdata.CssProperty) string {
	mut lines := []string{}
	lines << 'CSS property `${p.name}`'
	status := css_status_line(p.status)
	if status != '' {
		lines << ''
		lines << status
	}
	if p.syntax != '' {
		lines << ''
		lines << css_syntax_block('${p.name}: ${p.syntax};')
	}
	lines << ''
	lines << 'Initial value: ${css_humanize(p.initial)}'
	lines << 'Inherited: ${if p.inherited { 'yes' } else { 'no' }}'
	if p.appliesto != '' {
		lines << 'Applies to: ${css_humanize(p.appliesto)}'
	}
	if p.computed != '' {
		lines << 'Computed value: ${css_humanize(p.computed)}'
	}
	if p.animation_type != '' {
		lines << 'Animation type: ${css_humanize(p.animation_type)}'
	}
	if p.percentages != '' {
		lines << 'Percentages: ${css_humanize(p.percentages)}'
	}
	if p.groups.len > 0 {
		lines << 'Groups: ${p.groups.join(', ')}'
	}
	if p.mdn_url != '' {
		lines << ''
		lines << '[MDN](${p.mdn_url})'
	}
	return lines.join('\n')
}

fn css_function_markdown(f cssdata.CssFunction) string {
	mut lines := []string{}
	lines << 'CSS function `${f.name}()`'
	status := css_status_line(f.status)
	if status != '' {
		lines << ''
		lines << status
	}
	if f.syntax != '' {
		lines << ''
		lines << css_syntax_block(f.syntax)
	}
	if f.groups.len > 0 {
		lines << ''
		lines << 'Groups: ${f.groups.join(', ')}'
	}
	if f.mdn_url != '' {
		lines << ''
		lines << '[MDN](${f.mdn_url})'
	}
	return lines.join('\n')
}

fn css_at_rule_markdown(r cssdata.CssAtRule) string {
	mut lines := []string{}
	lines << 'CSS at-rule `@${r.name}`'
	status := css_status_line(r.status)
	if status != '' {
		lines << ''
		lines << status
	}
	if r.syntax != '' {
		lines << ''
		lines << css_syntax_block(r.syntax)
	}
	if r.groups.len > 0 {
		lines << ''
		lines << 'Groups: ${r.groups.join(', ')}'
	}
	if r.mdn_url != '' {
		lines << ''
		lines << '[MDN](${r.mdn_url})'
	}
	return lines.join('\n')
}

fn completion_css_data(key string, value string) map[string]json2.Any {
	mut out := map[string]json2.Any{}
	out[key] = value
	return out
}

fn css_property_markdown_by_name(name string) ?string {
	p := cssdata.property(name.to_lower()) or { return none }
	return css_property_markdown(p)
}

fn css_function_markdown_by_name(name string) ?string {
	f := cssdata.css_function(name) or { return none }
	return css_function_markdown(f)
}

fn css_at_rule_markdown_by_name(name string) ?string {
	r := cssdata.at_rule(name) or { return none }
	return css_at_rule_markdown(r)
}

// completion_css_property_items offers static CSS properties. Custom
// properties and the `--*` wildcard are omitted: custom names are user-defined
// and the wildcard is not a property.
fn completion_css_property_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{cap: cssdata.properties().len}
	for p in cssdata.properties() {
		if p.name == '--*' {
			continue
		}
		mut item := map[string]json2.Any{}
		item['label'] = p.name
		item['kind'] = 10
		item['detail'] = 'CSS property'
		item['sortText'] = completion_sort_text(.property, p.name)
		item['data'] = completion_css_data('cssProperty', p.name)
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

// completion_css_function_items offers bare CSS functions in value position.
fn completion_css_function_items(doc Document, line int, character int, token_start int, prefix string, snippets bool) []json2.Any {
	typed := prefix[token_start..]
	if typed.starts_with('$') || typed.starts_with('@') {
		return []
	}
	mut items := []json2.Any{cap: cssdata.functions().len}
	for f in cssdata.functions() {
		label := '${f.name}('
		mut item := map[string]json2.Any{}
		item['label'] = label
		item['kind'] = 3
		item['detail'] = 'CSS function'
		item['sortText'] = completion_sort_text(.css_function, label)
		item['data'] = completion_css_data('cssFunction', f.name)
		if snippets {
			item['insertText'] = label + '\${1})'
			item['insertTextFormat'] = 2
		}
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

fn completion_css_at_rule_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{cap: cssdata.at_rules().len}
	for r in cssdata.at_rules() {
		label := '@${r.name}'
		mut item := map[string]json2.Any{}
		item['label'] = label
		item['kind'] = 14
		item['detail'] = 'CSS at-rule'
		item['sortText'] = completion_sort_text(.at_rule, label)
		item['data'] = completion_css_data('cssAtRule', r.name)
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

fn is_vendor_prefixed_property(name string) bool {
	return name.starts_with('-webkit-') || name.starts_with('-moz-') || name.starts_with('-ms-')
		|| name.starts_with('-o-')
}

fn css_property_is_static(name string) bool {
	if name == '' || name.starts_with('--') || is_vendor_prefixed_property(name) {
		return false
	}
	if name.contains('$') || name.contains('#') || name.contains('{') || name.contains('}') {
		return false
	}
	for r in name.runes() {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			return false
		}
	}
	return true
}

// unknown_property_diagnostics reports static property names that are absent
// from the MDN data. It is LSP-only and never runs in the compiler.
fn unknown_property_diagnostics(doc Document, severity UnknownPropertySeverity) []json2.Any {
	if severity == .off {
		return []
	}
	level := if severity == .hint { 4 } else { 2 }
	mut out := []json2.Any{}
	for decl in doc.parsed.index.css_decls {
		property := decl.property.trim_space().to_lower()
		if !css_property_is_static(property) {
			continue
		}
		if cssdata.property(property) != none {
			continue
		}
		out << json2.Any(map[string]json2.Any{
			'range':    diagnostic_range(doc.runes, decl.span)
			'severity': level
			'source':   'vcss'
			'code':     'css-unknown-property'
			'message':  "Unknown CSS property '${property}'"
		})
	}
	return out
}

// css_property_at returns the declaration property under the cursor. The
// cursor must be inside the property token, not just on the same line, so a
// value that happens to use the same word is not mistaken for the property.
fn css_property_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
	for decl in doc.parsed.index.css_decls {
		if decl.span.line != line + 1 {
			continue
		}
		property := decl.property.trim_space()
		if property == '' {
			continue
		}
		start := decl.span.col - 1
		length := property.runes().len
		if start < 0 || start + length > runes.len {
			continue
		}
		if character < start || character > start + length {
			continue
		}
		if runes[start..start + length].string().to_lower() == property.to_lower() {
			return property
		}
	}
	return none
}

// at_rule_at returns the CSS at-rule name under the cursor, with or without
// the `@` sigil.
fn at_rule_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
	bounds := word_bounds_at(doc, line, character)
	mut name := bounds.word
	mut sigil := -1
	if bounds.start > 0 && runes[bounds.start - 1] == `@` {
		sigil = bounds.start - 1
	} else if character < runes.len && runes[character] == `@` {
		sigil = character
		mut end := character + 1
		for end < runes.len && vcss.is_css_ident_char(runes[end]) {
			end++
		}
		name = runes[character + 1..end].string()
	}
	if sigil < 0 || name == '' {
		return none
	}
	if cssdata.at_rule(name) != none {
		return name
	}
	return none
}

// css_function_at returns a known CSS function when the cursor is on its name
// and the next non-space character is `(`.
fn css_function_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' {
		return none
	}
	mut i := bounds.end
	for i < runes.len && (runes[i] == ` ` || runes[i] == `\t`) {
		i++
	}
	if i >= runes.len || runes[i] != `(` {
		return none
	}
	if cssdata.css_function(bounds.word) != none {
		return bounds.word
	}
	return none
}

fn css_pseudo_markdown(p cssdata.CssSelector) string {
	mut lines := []string{}
	kind := if p.name.starts_with('::') { 'pseudo-element' } else { 'pseudo-class' }
	lines << 'CSS ${kind} `${p.name}`'
	status := css_status_line(p.status)
	if status != '' {
		lines << ''
		lines << status
	}
	if p.syntax != '' {
		lines << ''
		lines << css_syntax_block(p.syntax)
	}
	if p.groups.len > 0 {
		lines << ''
		lines << 'Groups: ${p.groups.join(', ')}'
	}
	if p.mdn_url != '' {
		lines << ''
		lines << '[MDN](${p.mdn_url})'
	}
	return lines.join('\n')
}

fn css_unit_markdown(name string) string {
	if name == '%' {
		return 'CSS percentage `%`\n\nA percentage of the property-specific reference value.'
	}
	u := cssdata.unit(name) or { return '' }
	mut lines := []string{}
	lines << 'CSS unit `${u.name}`'
	status := css_status_line(u.status)
	if status != '' {
		lines << ''
		lines << status
	}
	if u.groups.len > 0 {
		lines << ''
		lines << 'Groups: ${u.groups.join(', ')}'
	}
	return lines.join('\n')
}

struct PseudoCompletion {
	start       int
	colon_count int
}

// pseudo_completion_context recognizes a selector pseudo token at the cursor.
// The returned start includes the leading colon(s), so replacing `:ho` with
// `:hover` does not leave the typed colon behind.
fn pseudo_completion_context(prefix string) ?PseudoCompletion {
	mut i := prefix.len
	for i > 0 && vcss.is_css_ident_char(prefix[i - 1]) {
		i--
	}
	mut start := i
	mut colons := 0
	for start > 0 && prefix[start - 1] == `:` && colons < 2 {
		start--
		colons++
	}
	if colons == 0 {
		return none
	}
	return PseudoCompletion{
		start:       start
		colon_count: colons
	}
}

fn completion_css_pseudo_items(doc Document, line int, character int, context PseudoCompletion, snippets bool) []json2.Any {
	mut items := []json2.Any{}
	if context.colon_count < 2 {
		for p in cssdata.pseudo_classes() {
			items << completion_css_pseudo_item(doc, line, character, context.start, p, snippets)
		}
	}
	for p in cssdata.pseudo_elements() {
		items << completion_css_pseudo_item(doc, line, character, context.start, p, snippets)
	}
	return items
}

fn completion_css_pseudo_item(doc Document, line int, character int, token_start int, p cssdata.CssSelector, snippets bool) json2.Any {
	mut item := map[string]json2.Any{}
	item['label'] = p.name
	item['kind'] = 14
	item['detail'] = if p.name.starts_with('::') {
		'CSS pseudo-element'
	} else {
		'CSS pseudo-class'
	}
	item['sortText'] = completion_sort_text(.pseudo, p.name)
	item['data'] = completion_css_data('cssPseudo', p.name)
	if snippets && p.name.ends_with('()') {
		item['insertText'] = p.name.trim_right('()') + '(\${1})'
		item['insertTextFormat'] = 2
	}
	return completion_item(doc, line, character, token_start, item)
}

struct UnitCompletion {
	start int
}

// unit_completion_context recognizes a numeric value and the partial unit
// after it. `10` appends a unit at the cursor; `10p` replaces only `p`.
fn unit_completion_context(prefix string) ?UnitCompletion {
	mut i := prefix.len
	for i > 0 && vcss.is_css_ident_char(prefix[i - 1]) {
		i--
	}
	token := prefix[i..]
	mut j := 0
	if j < token.len && (token[j] == `-` || token[j] == `+`) {
		j++
	}
	mut digits := 0
	for j < token.len && token[j] >= `0` && token[j] <= `9` {
		j++
		digits++
	}
	if j < token.len && token[j] == `.` {
		j++
		for j < token.len && token[j] >= `0` && token[j] <= `9` {
			j++
			digits++
		}
	}
	if digits == 0 {
		return none
	}
	if j < token.len && (token[j] == `e` || token[j] == `E`) {
		mut k := j + 1
		if k < token.len && (token[k] == `-` || token[k] == `+`) {
			k++
		}
		mut exp_digits := 0
		for k < token.len && token[k] >= `0` && token[k] <= `9` {
			k++
			exp_digits++
		}
		if exp_digits > 0 {
			j = k
		}
	}
	for c in token[j..] {
		if !((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)) {
			return none
		}
	}
	return UnitCompletion{
		start: i + j
	}
}

fn completion_css_unit_items(doc Document, line int, character int, context UnitCompletion, property string) []json2.Any {
	mut items := []json2.Any{cap: cssdata.units().len + 1}
	for u in cssdata.units() {
		mut item := map[string]json2.Any{}
		item['label'] = u.name
		item['kind'] = 14
		item['detail'] = 'CSS unit'
		item['sortText'] = completion_sort_text(.unit, u.name)
		item['data'] = completion_css_data('cssUnit', u.name)
		items << completion_item(doc, line, character, context.start, item)
	}
	if property == '' || property_allows_percentage(property) {
		mut percent := map[string]json2.Any{}
		percent['label'] = '%'
		percent['kind'] = 14
		percent['detail'] = 'CSS percentage'
		percent['sortText'] = completion_sort_text(.unit, '%')
		percent['data'] = completion_css_data('cssUnit', '%')
		items << completion_item(doc, line, character, context.start, percent)
	}
	return items
}

fn css_pseudo_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
	if character < 0 || character > runes.len {
		return none
	}
	mut start := character
	for start > 0 && vcss.is_css_ident_char(runes[start - 1]) {
		start--
	}
	mut end := character
	for end < runes.len && vcss.is_css_ident_char(runes[end]) {
		end++
	}
	if start == end {
		// The cursor may be on a colon before the name.
		mut j := character
		for j < runes.len && runes[j] == `:` {
			j++
		}
		if j == character {
			return none
		}
		mut e := j
		for e < runes.len && vcss.is_css_ident_char(runes[e]) {
			e++
		}
		if e == j {
			return none
		}
		start = character
		end = e
	}
	mut colons := 0
	for start > 0 && runes[start - 1] == `:` && colons < 2 {
		start--
		colons++
	}
	name := runes[start..end].string()
	if cssdata.selector(name) == none {
		return none
	}
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	if st := doc.parsed.index.statement_at(offset) {
		if st.kind != .rule || offset < st.header_start || offset > st.header_end {
			return none
		}
	} else {
		return none
	}
	return name
}

fn css_unit_at(doc Document, line int, character int) ?string {
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' || line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
	mut start := bounds.start
	if start < bounds.end && (runes[start] == `-` || runes[start] == `+`) {
		start++
	}
	for start < bounds.end && ((runes[start] >= `0` && runes[start] <= `9`) || runes[start] == `.`) {
		start++
	}
	if start >= bounds.end {
		return none
	}
	name := runes[start..bounds.end].string()
	if name == '%' {
		return '%'
	}
	if cssdata.unit(name) != none {
		return name
	}
	return none
}
