module vcss

import math
import strings

struct BuiltinFunction {
pub:
	name      string
	signature string
}

struct BuiltinModuleDef {
pub:
	path      string
	functions []BuiltinFunction
}

const builtin_defs = [
	BuiltinModuleDef{
		path:      'vcss:list'
		functions: [
			BuiltinFunction{
				name:      'length'
				signature: 'length($list)'
			},
			BuiltinFunction{
				name:      'get'
				signature: 'get($list, $index, $default)'
			},
			BuiltinFunction{
				name:      'join'
				signature: 'join($a, $b)'
			},
			BuiltinFunction{
				name:      'append'
				signature: 'append($list, $value)'
			},
			BuiltinFunction{
				name:      'to-text'
				signature: 'to-text($list, $sep)'
			},
			BuiltinFunction{
				name:      'index'
				signature: 'index($list, $value)'
			},
			BuiltinFunction{
				name:      'contains'
				signature: 'contains($list, $value)'
			},
		]
	},
	BuiltinModuleDef{
		path:      'vcss:map'
		functions: [
			BuiltinFunction{
				name:      'get'
				signature: 'get($map, $key, $default)'
			},
			BuiltinFunction{
				name:      'set'
				signature: 'set($map, $key, $value)'
			},
			BuiltinFunction{
				name:      'merge'
				signature: 'merge($base, $overrides)'
			},
			BuiltinFunction{
				name:      'keys'
				signature: 'keys($map)'
			},
			BuiltinFunction{
				name:      'values'
				signature: 'values($map)'
			},
		]
	},
	BuiltinModuleDef{
		path:      'vcss:string'
		functions: [
			BuiltinFunction{
				name:      'replace'
				signature: 'replace($text, $from, $to)'
			},
			BuiltinFunction{
				name:      'slice'
				signature: 'slice($text, $start, $end)'
			},
			BuiltinFunction{
				name:      'length'
				signature: 'length($text)'
			},
			BuiltinFunction{
				name:      'encode-url'
				signature: 'encode-url($text)'
			},
			BuiltinFunction{
				name:      'to-upper'
				signature: 'to-upper($text)'
			},
			BuiltinFunction{
				name:      'to-lower'
				signature: 'to-lower($text)'
			},
			BuiltinFunction{
				name:      'split'
				signature: 'split($text, $sep)'
			},
			BuiltinFunction{
				name:      'starts-with'
				signature: 'starts-with($text, $prefix)'
			},
			BuiltinFunction{
				name:      'ends-with'
				signature: 'ends-with($text, $suffix)'
			},
		]
	},
	BuiltinModuleDef{
		path:      'vcss:math'
		functions: [
			BuiltinFunction{
				name:      'round'
				signature: 'round($n)'
			},
			BuiltinFunction{
				name:      'floor'
				signature: 'floor($n)'
			},
			BuiltinFunction{
				name:      'ceil'
				signature: 'ceil($n)'
			},
			BuiltinFunction{
				name:      'abs'
				signature: 'abs($n)'
			},
			BuiltinFunction{
				name:      'min'
				signature: 'min($a, $b)'
			},
			BuiltinFunction{
				name:      'max'
				signature: 'max($a, $b)'
			},
			BuiltinFunction{
				name:      'clamp'
				signature: 'clamp($value, $min, $max)'
			},
			BuiltinFunction{
				name:      'pow'
				signature: 'pow($base, $exponent)'
			},
			BuiltinFunction{
				name:      'percentage'
				signature: 'percentage($n)'
			},
		]
	},
]!

fn builtin_def(path string) ?BuiltinModuleDef {
	for def in builtin_defs {
		if def.path == path {
			return def
		}
	}
	return none
}

// builtin_modules returns the built-in module paths supported by vcss.
pub fn builtin_modules() []string {
	mut out := []string{cap: builtin_defs.len}
	for def in builtin_defs {
		out << def.path
	}
	return out
}

// builtin_functions returns the public function names of a built-in module.
pub fn builtin_functions(path string) []string {
	def := builtin_def(path) or { return []string{} }
	mut out := []string{cap: def.functions.len}
	for f in def.functions {
		out << f.name
	}
	return out
}

// builtin_signature returns the call signature of a built-in function.
pub fn builtin_signature(path string, name string) string {
	def := builtin_def(path) or { return '' }
	for f in def.functions {
		if f.name == name {
			return f.signature
		}
	}
	return ''
}

fn builtin_module(path string) ?&Module {
	def := builtin_def(path) or { return none }
	mut exports := map[string]ModuleExport{}
	for f in def.functions {
		exports[f.name] = ModuleExport(ExportFunction{
			name:         f.name
			module_key:   path
			builtin_name: f.name
		})
	}
	return &Module{
		key:     path
		path:    path
		root:    map[string]Value{}
		mixins:  map[string]MixinDir{}
		uses:    map[string]string{}
		exports: exports
	}
}

fn (ctx &EvalCtx) check_arity(name string, args []Value, want int, span Span) ! {
	if args.len != want {
		return ctx.err(span, .type_, '${name} expects ${want} argument(s), got ${args.len}')
	}
}

fn (mut ctx EvalCtx) check_collection_size(n int, span Span, what string) ! {
	if n > max_collection_items {
		return ctx.err(span, .limit, '${what} has too many items (max ${max_collection_items})')
	}
	if ctx.registry.collection_items + n > max_total_collection_items {
		return ctx.err(span, .limit,
			'${what} exceeds the total collection limit (max ${max_total_collection_items} items)')
	}
	ctx.registry.collection_items += n
}

fn (ctx &EvalCtx) check_text_size(n int, span Span, what string) ! {
	if n > max_output_bytes {
		return ctx.err(span, .limit, '${what} is too large (max ${max_output_bytes} bytes)')
	}
}

fn (mut ctx EvalCtx) call_builtin(ns string, name string, args []Value, span Span) !Value {
	key := ctx.uses[ns] or {
		return ctx.err(span, .name, 'unknown module namespace "${ns}"')
	}
	mod := ctx.registry.modules[key] or {
		return ctx.err(span, .name, 'unknown module namespace "${ns}"')
	}
	exp := mod.exports[name] or {
		return ctx.err(span, .name, 'unknown function "${ns}.${name}"')
	}
	mut fn_key := key
	mut fn_name := name
	match exp {
		ExportFunction {
			if exp.module_key != '' {
				fn_key = exp.module_key
			}
			if exp.builtin_name != '' {
				fn_name = exp.builtin_name
			}
		}
		else {
			return ctx.err(span, .name, '"${ns}.${name}" is not a function')
		}
	}
	if fn_key == 'vcss:list' {
		return ctx.call_list(fn_name, args, span)
	}
	if fn_key == 'vcss:map' {
		return ctx.call_map(fn_name, args, span)
	}
	if fn_key == 'vcss:string' {
		return ctx.call_string(fn_name, args, span)
	}
	if fn_key == 'vcss:math' {
		return ctx.call_math(fn_name, args, span)
	}
	return ctx.err(span, .name, 'function "${ns}.${name}" is not callable')
}

fn (mut ctx EvalCtx) call_list(name string, args []Value, span Span) !Value {
	match name {
		'length' {
			ctx.check_arity('list.length', args, 1, span)!
			match args[0] {
				VList {
					return Value(VNumber{
						text:  '${args[0].items.len}'
						value: f64(args[0].items.len)
						unit:  ''
					})
				}
				else {
					return ctx.err(span, .type_, 'list.length expects a list')
				}
			}
		}
		'get' {
			ctx.check_arity('list.get', args, 3, span)!
			list := match args[0] {
				VList { args[0] }
				else {
					return ctx.err(span, .type_, 'list.get expects a list')
				}
			}
			n := value_as_number(args[1]) or {
				return ctx.err(span, .type_, 'list.get index must be a number')
			}
			mut i := int_value(n) or {
				return ctx.err(span, .type_, 'list.get index must be a unitless integer')
			}
			if i < 0 {
				i = list.items.len + i + 1
			}
			if i < 1 || i > list.items.len {
				return args[2]
			}
			return list.items[i - 1]
		}
		'join' {
			ctx.check_arity('list.join', args, 2, span)!
			a := match args[0] {
				VList { args[0] }
				else {
					return ctx.err(span, .type_, 'list.join expects lists')
				}
			}
			b := match args[1] {
				VList { args[1] }
				else {
					return ctx.err(span, .type_, 'list.join expects lists')
				}
			}
			ctx.check_collection_size(a.items.len + b.items.len, span, 'list.join result')!
			mut items := []Value{cap: a.items.len + b.items.len}
			items << a.items
			items << b.items
			return Value(VList{
				items: items
			})
		}
		'append' {
			ctx.check_arity('list.append', args, 2, span)!
			list := match args[0] {
				VList { args[0] }
				else {
					return ctx.err(span, .type_, 'list.append expects a list')
				}
			}
			ctx.check_collection_size(list.items.len + 1, span, 'list.append result')!
			mut items := []Value{cap: list.items.len + 1}
			items << list.items
			items << args[1]
			return Value(VList{
				items: items
			})
		}
		'to-text' {
			ctx.check_arity('list.to-text', args, 2, span)!
			list := match args[0] {
				VList { args[0] }
				else {
					return ctx.err(span, .type_, 'list.to-text expects a list')
				}
			}
			sep := match args[1] {
				VText { args[1].text }
				else {
					return ctx.err(span, .type_, 'list.to-text separator must be text')
				}
			}
			if list.items.len == 0 {
				return ctx.err(span, .type_, 'list.to-text cannot serialize an empty list')
			}
			mut parts := []string{cap: list.items.len}
			mut total := 0
			for item in list.items {
				part := ctx.value_to_text(item, span)!
				parts << part
				total += part.len
			}
			if parts.len > 1 {
				total += sep.len * (parts.len - 1)
			}
			ctx.check_text_size(total, span, 'list.to-text result')!
			return Value(VText{
				text: parts.join(sep)
			})
		}
		'index' {
			ctx.check_arity('list.index', args, 2, span)!
			list := match args[0] {
				VList { args[0] }
				else { return ctx.err(span, .type_, 'list.index expects a list') }
			}
			for i, item in list.items {
				eq := values_equal(item, args[1]) or {
					return ctx.err(span, .type_, err.msg())
				}
				if eq {
					return number_value(f64(i + 1), '')
				}
			}
			return number_value(0, '')
		}
		'contains' {
			ctx.check_arity('list.contains', args, 2, span)!
			list := match args[0] {
				VList { args[0] }
				else { return ctx.err(span, .type_, 'list.contains expects a list') }
			}
			for item in list.items {
				eq := values_equal(item, args[1]) or {
					return ctx.err(span, .type_, err.msg())
				}
				if eq {
					return number_value(1, '')
				}
			}
			return number_value(0, '')
		}
		else {
			return ctx.err(span, .name, 'unknown function "list.${name}"')
		}
	}
}

fn (mut ctx EvalCtx) call_map(name string, args []Value, span Span) !Value {
	match name {
		'get' {
			ctx.check_arity('map.get', args, 3, span)!
			m := match args[0] {
				VMap { args[0] }
				else {
					return ctx.err(span, .type_, 'map.get expects a map')
				}
			}
			match args[1] {
				VNumber, VText {}
				else {
					return ctx.err(span, .type_, 'map.get key must be a number or text')
				}
			}
			if idx := map_entry_index(m, args[1]) {
				return m.entries[idx].value
			}
			return args[2]
		}
		'set' {
			ctx.check_arity('map.set', args, 3, span)!
			m := match args[0] {
				VMap { args[0] }
				else {
					return ctx.err(span, .type_, 'map.set expects a map')
				}
			}
			match args[1] {
				VNumber, VText {}
				else {
					return ctx.err(span, .type_, 'map.set key must be a number or text')
				}
			}
			if _ := map_entry_index(m, args[1]) {
				return Value(map_with_value(m, args[1], args[2]))
			}
			ctx.check_collection_size(m.entries.len + 1, span, 'map.set result')!
			return Value(map_with_value(m, args[1], args[2]))
		}
		'merge' {
			ctx.check_arity('map.merge', args, 2, span)!
			mut base := VMap{}
			match args[0] {
				VMap { base = args[0] }
				else { return ctx.err(span, .type_, 'map.merge expects maps') }
			}
			mut overrides := VMap{}
			match args[1] {
				VMap { overrides = args[1] }
				else { return ctx.err(span, .type_, 'map.merge expects maps') }
			}
			mut entries := base.entries.clone()
			mut index := base.index.clone()
			for ent in overrides.entries {
				if idx := map_entry_index(VMap{
					entries: entries
					index:   index
				}, ent.key) {
					map_replace_at(mut entries, mut index, idx, ent)
				} else {
					if entries.len >= max_collection_items {
						return ctx.err(span, .limit,
							'map.merge result has too many items (max ${max_collection_items})')
					}
					index[map_key(ent.key)] = entries.len
					entries << ent
				}
			}
			ctx.check_collection_size(entries.len, span, 'map.merge result')!
			return Value(VMap{
				entries: entries
				index:   index
			})
		}
		'keys' {
			ctx.check_arity('map.keys', args, 1, span)!
			m := match args[0] {
				VMap { args[0] }
				else {
					return ctx.err(span, .type_, 'map.keys expects a map')
				}
			}
			ctx.check_collection_size(m.entries.len, span, 'map.keys result')!
			mut items := []Value{cap: m.entries.len}
			for ent in m.entries {
				items << ent.key
			}
			return Value(VList{
				items: items
			})
		}
		'values' {
			ctx.check_arity('map.values', args, 1, span)!
			m := match args[0] {
				VMap { args[0] }
				else {
					return ctx.err(span, .type_, 'map.values expects a map')
				}
			}
			ctx.check_collection_size(m.entries.len, span, 'map.values result')!
			mut items := []Value{cap: m.entries.len}
			for ent in m.entries {
				items << ent.value
			}
			return Value(VList{
				items: items
			})
		}
		else {
			return ctx.err(span, .name, 'unknown function "map.${name}"')
		}
	}
}

// map_with_value returns a copy of m with key bound to value. An existing key
// keeps its position; a new key is appended.
fn map_with_value(m VMap, key Value, value Value) VMap {
	mut entries := m.entries.clone()
	mut index := m.index.clone()
	if idx := map_entry_index(m, key) {
		map_replace_at(mut entries, mut index, idx, VMapEntry{
			key:   key
			value: value
		})
	} else {
		index[map_key(key)] = entries.len
		entries << VMapEntry{
			key:   key
			value: value
		}
	}
	return VMap{
		entries: entries
		index:   index
	}
}

fn (ctx &EvalCtx) expect_text_arg(fn_name string, v Value, span Span) !string {
	match v {
		VText { return v.text }
		else { return ctx.err(span, .type_, '${fn_name} expects text') }
	}
}

fn text_quote(v Value) u8 {
	match v {
		VText {
			if !v.raw {
				return v.quote
			}
		}
		else {}
	}
	return 0
}

fn (ctx &EvalCtx) expect_int_arg(fn_name string, v Value, what string, span Span) !int {
	n := value_as_number(v) or {
		return ctx.err(span, .type_, '${fn_name} ${what} must be a number')
	}
	return int_value(n) or {
		return ctx.err(span, .type_, '${fn_name} ${what} must be a unitless integer')
	}
}

fn (mut ctx EvalCtx) call_string(name string, args []Value, span Span) !Value {
	match name {
		'replace' {
			ctx.check_arity('string.replace', args, 3, span)!
			text := ctx.expect_text_arg('string.replace', args[0], span)!
			from := ctx.expect_text_arg('string.replace', args[1], span)!
			to := ctx.expect_text_arg('string.replace', args[2], span)!
			if from == '' {
				return ctx.err(span, .type_, 'string.replace pattern must not be empty')
			}
			count := text.count(from)
			total := if to.len >= from.len {
				text.len + count * (to.len - from.len)
			} else {
				text.len - count * (from.len - to.len)
			}
			ctx.check_text_size(total, span, 'string.replace result')!
			return Value(VText{
				text:  text.replace(from, to)
				quote: text_quote(args[0])
			})
		}
		'slice' {
			if args.len != 2 && args.len != 3 {
				return ctx.err(span, .type_, 'string.slice expects 2 or 3 argument(s), got ${args.len}')
			}
			text := ctx.expect_text_arg('string.slice', args[0], span)!
			runes := text.runes()
			mut start := ctx.expect_int_arg('string.slice', args[1], 'start', span)!
			mut end := if args.len == 3 {
				ctx.expect_int_arg('string.slice', args[2], 'end', span)!
			} else {
				runes.len
			}
			if start < 0 {
				start = runes.len + start + 1
			}
			if end < 0 {
				end = runes.len + end + 1
			}
			if start < 1 || end > runes.len || start > end {
				return ctx.err(span, .name, 'slice ${start}..${end} is out of range (1..${runes.len})')
			}
			return Value(VText{
				text:  runes[start - 1..end].string()
				quote: text_quote(args[0])
			})
		}
		'length' {
			ctx.check_arity('string.length', args, 1, span)!
			text := ctx.expect_text_arg('string.length', args[0], span)!
			n := text.runes().len
			return Value(VNumber{
				text:  '${n}'
				value: f64(n)
				unit:  ''
			})
		}
		'encode-url' {
			ctx.check_arity('string.encode-url', args, 1, span)!
			text := ctx.expect_text_arg('string.encode-url', args[0], span)!
			ctx.check_text_size(text.len * 3, span, 'string.encode-url result')!
			return Value(VText{
				text: encode_url(text)
			})
		}
		'to-upper' {
			ctx.check_arity('string.to-upper', args, 1, span)!
			text := ctx.expect_text_arg('string.to-upper', args[0], span)!
			result := text.to_upper()
			ctx.check_text_size(result.len, span, 'string.to-upper result')!
			return Value(VText{
				text:  result
				quote: text_quote(args[0])
			})
		}
		'to-lower' {
			ctx.check_arity('string.to-lower', args, 1, span)!
			text := ctx.expect_text_arg('string.to-lower', args[0], span)!
			result := text.to_lower()
			ctx.check_text_size(result.len, span, 'string.to-lower result')!
			return Value(VText{
				text:  result
				quote: text_quote(args[0])
			})
		}
		'split' {
			ctx.check_arity('string.split', args, 2, span)!
			text := ctx.expect_text_arg('string.split', args[0], span)!
			sep := ctx.expect_text_arg('string.split', args[1], span)!
			if sep == '' {
				return ctx.err(span, .type_, 'string.split separator must not be empty')
			}
			parts := text.split(sep)
			ctx.check_collection_size(parts.len, span, 'string.split result')!
			mut items := []Value{cap: parts.len}
			quote := text_quote(args[0])
			for part in parts {
				items << Value(VText{
					text:  part
					quote: quote
				})
			}
			return Value(VList{
				items: items
			})
		}
		'starts-with' {
			ctx.check_arity('string.starts-with', args, 2, span)!
			text := ctx.expect_text_arg('string.starts-with', args[0], span)!
			prefix := ctx.expect_text_arg('string.starts-with', args[1], span)!
			return number_value(if text.starts_with(prefix) { 1 } else { 0 }, '')
		}
		'ends-with' {
			ctx.check_arity('string.ends-with', args, 2, span)!
			text := ctx.expect_text_arg('string.ends-with', args[0], span)!
			suffix := ctx.expect_text_arg('string.ends-with', args[1], span)!
			return number_value(if text.ends_with(suffix) { 1 } else { 0 }, '')
		}
		else {
			return ctx.err(span, .name, 'unknown function "string.${name}"')
		}
	}
}

fn is_url_unreserved(b u8) bool {
	return (b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`) || (b >= `0` && b <= `9`)
		|| b == `-` || b == `.` || b == `_` || b == `~`
}

fn upper_hex_digit(n u8) u8 {
	return if n < 10 { u8(`0`) + n } else { u8(`A`) + n - 10 }
}

fn encode_url(s string) string {
	mut b := strings.Builder{}
	for c in s.bytes() {
		if is_url_unreserved(c) {
			b.write_u8(c)
		} else {
			b.write_u8(`%`)
			b.write_u8(upper_hex_digit(c >> 4))
			b.write_u8(upper_hex_digit(c & 0x0f))
		}
	}
	return b.str()
}

fn (ctx &EvalCtx) common_unit(a VNumber, b VNumber, span Span) !string {
	if !units_compatible(a.unit, a.value, b.unit, b.value) {
		return ctx.err(span, .type_,
			'numbers must have compatible units: "${a.unit}" and "${b.unit}"')
	}
	return if a.unit != '' { a.unit } else { b.unit }
}

fn (ctx &EvalCtx) math_number(value f64, unit string, span Span, what string) !Value {
	if !math.is_finite(value) {
		return ctx.err(span, .type_, '${what} result is not finite')
	}
	return number_value(value, unit)
}

fn (mut ctx EvalCtx) call_math(name string, args []Value, span Span) !Value {
	match name {
		'round', 'floor', 'ceil', 'abs' {
			ctx.check_arity('math.${name}', args, 1, span)!
			n := value_as_number(args[0]) or {
				return ctx.err(span, .type_, 'math.${name} expects a number')
			}
			value := match name {
				'round' { math.round(n.value) }
				'floor' { math.floor(n.value) }
				'ceil' { math.ceil(n.value) }
				else { math.abs(n.value) }
			}
			return ctx.math_number(value, n.unit, span, 'math.${name}')
		}
		'min', 'max' {
			ctx.check_arity('math.${name}', args, 2, span)!
			a := value_as_number(args[0]) or {
				return ctx.err(span, .type_, 'math.${name} expects numbers')
			}
			b := value_as_number(args[1]) or {
				return ctx.err(span, .type_, 'math.${name} expects numbers')
			}
			unit := ctx.common_unit(a, b, span)!
			value := if name == 'min' {
				if a.value < b.value { a.value } else { b.value }
			} else {
				if a.value > b.value { a.value } else { b.value }
			}
			return ctx.math_number(value, unit, span, 'math.${name}')
		}
		'clamp' {
			ctx.check_arity('math.clamp', args, 3, span)!
			v := value_as_number(args[0]) or {
				return ctx.err(span, .type_, 'math.clamp expects numbers')
			}
			lo := value_as_number(args[1]) or {
				return ctx.err(span, .type_, 'math.clamp expects numbers')
			}
			hi := value_as_number(args[2]) or {
				return ctx.err(span, .type_, 'math.clamp expects numbers')
			}
			if !units_compatible(v.unit, v.value, lo.unit, lo.value)
				|| !units_compatible(v.unit, v.value, hi.unit, hi.value) {
				return ctx.err(span, .type_, 'math.clamp expects compatible units')
			}
			if lo.value > hi.value {
				return ctx.err(span, .type_, 'math.clamp minimum must not exceed maximum')
			}
			unit := if v.unit != '' {
				v.unit
			} else if lo.unit != '' {
				lo.unit
			} else {
				hi.unit
			}
			value := if v.value < lo.value {
				lo.value
			} else if v.value > hi.value {
				hi.value
			} else {
				v.value
			}
			return ctx.math_number(value, unit, span, 'math.clamp')
		}
		'pow' {
			ctx.check_arity('math.pow', args, 2, span)!
			base := value_as_number(args[0]) or {
				return ctx.err(span, .type_, 'math.pow expects numbers')
			}
			exponent := value_as_number(args[1]) or {
				return ctx.err(span, .type_, 'math.pow expects numbers')
			}
			if base.unit != '' || exponent.unit != '' {
				return ctx.err(span, .type_, 'math.pow expects unitless numbers')
			}
			return ctx.math_number(math.pow(base.value, exponent.value), '', span, 'math.pow')
		}
		'percentage' {
			ctx.check_arity('math.percentage', args, 1, span)!
			n := value_as_number(args[0]) or {
				return ctx.err(span, .type_, 'math.percentage expects a number')
			}
			if n.unit != '' {
				return ctx.err(span, .type_, 'math.percentage expects a unitless number')
			}
			return ctx.math_number(n.value * 100, '%', span, 'math.percentage')
		}
		else {
			return ctx.err(span, .name, 'unknown function "math.${name}"')
		}
	}
}
