#!/usr/bin/env -S v run

// gen_cssdata regenerates cssdata/data.v from an mdn-data checkout.
//
// Usage:
//   v run scripts/gen_cssdata.vsh /path/to/mdn-data/css
//
// The input is the `css` directory of a pinned mdn-data release. mdn-data is
// CC0-1.0; the generated file keeps the version and source URL in its header.

import crypto.sha256
import json2
import os
import strings

const mdn_version = '2.38.1'
const out_path = 'cssdata/data.v'

fn any_str(v json2.Any) string {
	return match v {
		string { v }
		else { '' }
	}
}

fn get_str(m map[string]json2.Any, key string) string {
	return any_str(m[key] or { '' })
}

fn get_bool(m map[string]json2.Any, key string) bool {
	v := m[key] or { return false }
	return match v {
		bool { v }
		else { false }
	}
}

fn get_text(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	if v is []json2.Any {
		mut parts := []string{cap: v.len}
		for item in v {
			parts << any_str(item)
		}
		return parts.join(', ')
	}
	return any_str(v)
}

fn get_list(m map[string]json2.Any, key string) []string {
	v := m[key] or { return [] }
	if v is []json2.Any {
		mut out := []string{cap: v.len}
		for item in v {
			s := any_str(item)
			if s != '' {
				out << s
			}
		}
		return out
	}
	s := any_str(v)
	return if s == '' { []string{} } else { [s] }
}

// vq renders a V string literal using the quote style vfmt prefers.
fn vq(s string) string {
	quote := if !s.contains("'") {
		u8(`'`)
	} else if !s.contains('"') {
		u8(`"`)
	} else {
		u8(`'`)
	}
	mut b := strings.Builder{}
	b.write_u8(quote)
	for r in s.runes() {
		if r == `\\` {
			b.write_string('\\\\')
		} else if r == quote {
			b.write_u8(`\\`)
			b.write_u8(quote)
		} else if r == `\n` {
			b.write_string('\\n')
		} else if r == `\r` {
			b.write_string('\\r')
		} else if r == `\t` {
			b.write_string('\\t')
		} else if r == `$` {
			b.write_string('\\$')
		} else {
			b.write_rune(r)
		}
	}
	b.write_u8(quote)
	return b.str()
}

fn vq_list(items []string) string {
	mut parts := []string{cap: items.len}
	for item in items {
		parts << vq(item)
	}
	return '[${parts.join(', ')}]'
}

fn load(path string) map[string]json2.Any {
	text := os.read_file(path) or {
		eprintln('cannot read ${path}: ${err.msg()}')
		exit(1)
	}
	return json2.decode[map[string]json2.Any](text) or {
		eprintln('cannot parse ${path}: ${err.msg()}')
		exit(1)
	}
}

fn sorted_keys(m map[string]json2.Any) []string {
	mut keys := m.keys()
	keys.sort()
	return keys
}

fn write_properties(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst property_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		b.write_string('\tCssProperty{\n')
		b.write_string('\t\tname:           ${vq(key)}\n')
		b.write_string('\t\tsyntax:         ${vq(get_str(m, 'syntax'))}\n')
		b.write_string('\t\tinitial:        ${vq(get_text(m, 'initial'))}\n')
		b.write_string('\t\tinherited:      ${get_bool(m, 'inherited')}\n')
		b.write_string('\t\tappliesto:      ${vq(get_text(m, 'appliesto'))}\n')
		b.write_string('\t\tcomputed:       ${vq(get_text(m, 'computed'))}\n')
		b.write_string('\t\tanimation_type: ${vq(get_text(m, 'animationType'))}\n')
		b.write_string('\t\tpercentages:    ${vq(get_text(m, 'percentages'))}\n')
		b.write_string('\t\tstatus:         ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups:         ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t\tmdn_url:        ${vq(get_str(m, 'mdn_url'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_functions(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst function_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		name := key.trim_right('()')
		b.write_string('\tCssFunction{\n')
		b.write_string('\t\tname:    ${vq(name)}\n')
		b.write_string('\t\tsyntax:  ${vq(get_str(m, 'syntax'))}\n')
		b.write_string('\t\tstatus:  ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups:  ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t\tmdn_url: ${vq(get_str(m, 'mdn_url'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_at_rules(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst at_rule_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		name := key.trim_left('@')
		b.write_string('\tCssAtRule{\n')
		b.write_string('\t\tname:    ${vq(name)}\n')
		b.write_string('\t\tsyntax:  ${vq(get_str(m, 'syntax'))}\n')
		b.write_string('\t\tstatus:  ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups:  ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t\tmdn_url: ${vq(get_str(m, 'mdn_url'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_selectors(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst selector_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		b.write_string('\tCssSelector{\n')
		b.write_string('\t\tname:    ${vq(key)}\n')
		b.write_string('\t\tsyntax:  ${vq(get_str(m, 'syntax'))}\n')
		b.write_string('\t\tstatus:  ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups:  ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t\tmdn_url: ${vq(get_str(m, 'mdn_url'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_units(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst unit_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		b.write_string('\tCssUnit{\n')
		b.write_string('\t\tname:   ${vq(key)}\n')
		b.write_string('\t\tstatus: ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups: ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_types(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst type_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		b.write_string('\tCssType{\n')
		b.write_string('\t\tname:    ${vq(key)}\n')
		b.write_string('\t\tstatus:  ${vq(get_str(m, 'status'))}\n')
		b.write_string('\t\tgroups:  ${vq_list(get_list(m, 'groups'))}\n')
		b.write_string('\t\tmdn_url: ${vq(get_str(m, 'mdn_url'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn write_syntaxes(mut b strings.Builder, data map[string]json2.Any) {
	b.write_string('\nconst syntax_table = [\n')
	for key in sorted_keys(data) {
		entry := data[key] or { json2.Any(json2.Null{}) }
		m := if entry is map[string]json2.Any { entry } else { map[string]json2.Any{} }
		b.write_string('\tCssSyntax{\n')
		b.write_string('\t\tname:   ${vq(key)}\n')
		b.write_string('\t\tsyntax: ${vq(get_str(m, 'syntax'))}\n')
		b.write_string('\t},\n')
	}
	b.write_string(']\n')
}

fn main() {
	if os.args.len != 2 {
		eprintln('usage: v run scripts/gen_cssdata.vsh /path/to/mdn-data/css')
		exit(1)
	}
	css_dir := os.args[1]
	properties := load(os.join_path(css_dir, 'properties.json'))
	functions := load(os.join_path(css_dir, 'functions.json'))
	at_rules := load(os.join_path(css_dir, 'at-rules.json'))
	selectors := load(os.join_path(css_dir, 'selectors.json'))
	units := load(os.join_path(css_dir, 'units.json'))
	types := load(os.join_path(css_dir, 'types.json'))
	syntaxes := load(os.join_path(css_dir, 'syntaxes.json'))

	mut b := strings.Builder{}
	b.write_string('// Code generated by scripts/gen_cssdata.vsh from mdn-data ${mdn_version}; DO NOT EDIT.\n')
	b.write_string('// Source: https://github.com/mdn/data (CC0-1.0).\n')
	b.write_string('\nmodule cssdata\n')
	b.write_string('\npub const mdn_data_version = ${vq(mdn_version)}\n')
	struct_defs := [
		'pub struct CssProperty {'
		'pub:'
		'\tname           string'
		'\tsyntax         string'
		'\tinitial        string'
		'\tinherited      bool'
		'\tappliesto      string'
		'\tcomputed       string'
		'\tanimation_type string'
		'\tpercentages    string'
		'\tstatus         string'
		'\tgroups         []string'
		'\tmdn_url        string'
		'}'
		''
		'pub struct CssFunction {'
		'pub:'
		'\tname    string'
		'\tsyntax  string'
		'\tstatus  string'
		'\tgroups  []string'
		'\tmdn_url string'
		'}'
		''
		'pub struct CssAtRule {'
		'pub:'
		'\tname    string'
		'\tsyntax  string'
		'\tstatus  string'
		'\tgroups  []string'
		'\tmdn_url string'
		'}'
		''
		'pub struct CssSelector {'
		'pub:'
		'\tname    string'
		'\tsyntax  string'
		'\tstatus  string'
		'\tgroups  []string'
		'\tmdn_url string'
		'}'
		''
		'pub struct CssUnit {'
		'pub:'
		'\tname   string'
		'\tstatus string'
		'\tgroups []string'
		'}'
		''
		'pub struct CssType {'
		'pub:'
		'\tname    string'
		'\tstatus  string'
		'\tgroups  []string'
		'\tmdn_url string'
		'}'
		''
		'pub struct CssSyntax {'
		'pub:'
		'\tname   string'
		'\tsyntax string'
		'}'
	]
	b.write_string('\n' + struct_defs.join('\n') + '\n')
	write_properties(mut b, properties)
	write_functions(mut b, functions)
	write_at_rules(mut b, at_rules)
	write_selectors(mut b, selectors)
	write_units(mut b, units)
	write_types(mut b, types)
	write_syntaxes(mut b, syntaxes)

	root := @VMODROOT
	path := os.join_path(root, out_path)
	os.mkdir_all(os.dir(path), os.MkdirParams{}) or {
		eprintln('cannot create ${os.dir(path)}: ${err.msg()}')
		exit(1)
	}
	generated := b.str()
	os.write_file(path, generated) or {
		eprintln('cannot write ${path}: ${err.msg()}')
		exit(1)
	}
	hash_path := os.join_path(root, 'cssdata/data.sha256')
	os.write_file(hash_path, sha256.hexhash(generated) + '\n') or {
		eprintln('cannot write ${hash_path}: ${err.msg()}')
		exit(1)
	}
	println('wrote ${path}')
}
