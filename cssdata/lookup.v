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
