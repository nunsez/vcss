module cssdata

// property returns the CSS property entry with the exact name.
pub fn property(name string) ?CssProperty {
	mut lo := 0
	mut hi := property_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := property_table[mid]
		if entry.name == name {
			return entry
		}
		if entry.name < name {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// css_function returns the CSS function entry. The trailing `()` is optional.
pub fn css_function(name string) ?CssFunction {
	key := name.trim_right('()')
	mut lo := 0
	mut hi := function_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := function_table[mid]
		if entry.name == key {
			return entry
		}
		if entry.name < key {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// at_rule returns the CSS at-rule entry. The leading `@` is optional.
pub fn at_rule(name string) ?CssAtRule {
	key := name.trim_left('@')
	mut lo := 0
	mut hi := at_rule_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := at_rule_table[mid]
		if entry.name == key {
			return entry
		}
		if entry.name < key {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// properties returns all known CSS properties in name order.
pub fn properties() []CssProperty {
	return property_table
}

// functions returns all known CSS functions in name order.
pub fn functions() []CssFunction {
	return function_table
}

// at_rules returns all known CSS at-rules in name order.
pub fn at_rules() []CssAtRule {
	return at_rule_table
}

// selector returns the selector entry with the exact name, including the
// leading `:` or `::` for pseudo selectors.
pub fn selector(name string) ?CssSelector {
	mut lo := 0
	mut hi := selector_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := selector_table[mid]
		if entry.name == name {
			return entry
		}
		if entry.name < name {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// pseudo_classes returns the single-colon pseudo-class entries in name order.
pub fn pseudo_classes() []CssSelector {
	mut out := []CssSelector{}
	for entry in selector_table {
		if entry.name.starts_with(':') && !entry.name.starts_with('::') {
			out << entry
		}
	}
	return out
}

// pseudo_elements returns the double-colon pseudo-element entries in name
// order.
pub fn pseudo_elements() []CssSelector {
	mut out := []CssSelector{}
	for entry in selector_table {
		if entry.name.starts_with('::') {
			out << entry
		}
	}
	return out
}

// unit returns the CSS unit entry with the exact name.
pub fn unit(name string) ?CssUnit {
	mut lo := 0
	mut hi := unit_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := unit_table[mid]
		if entry.name == name {
			return entry
		}
		if entry.name < name {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// units returns all known CSS units in name order.
pub fn units() []CssUnit {
	return unit_table
}

// css_type returns the CSS value type entry with the exact name.
pub fn css_type(name string) ?CssType {
	mut lo := 0
	mut hi := type_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := type_table[mid]
		if entry.name == name {
			return entry
		}
		if entry.name < name {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// css_types returns all known CSS value types in name order.
pub fn css_types() []CssType {
	return type_table
}

// css_syntax returns the grammar syntax entry with the exact name.
pub fn css_syntax(name string) ?CssSyntax {
	mut lo := 0
	mut hi := syntax_table.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		entry := syntax_table[mid]
		if entry.name == name {
			return entry
		}
		if entry.name < name {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return none
}

// css_syntaxes returns all known grammar syntax entries in name order.
pub fn css_syntaxes() []CssSyntax {
	return syntax_table
}
