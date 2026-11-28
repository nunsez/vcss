module vcss

import math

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
		]
	},
	BuiltinModuleDef{
		path:      'vcss:map'
		functions: [
			BuiltinFunction{
				name:      'get'
				signature: 'get($map, $key, $default)'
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

fn builtin_module(path string) ?Module {
	def := builtin_def(path) or { return none }
	mut exports := map[string]ModuleExport{}
	for f in def.functions {
		exports[f.name] = ModuleExport(ExportFunction{
			name:         f.name
			module_key:   path
			builtin_name: f.name
		})
	}
	return Module{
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

fn (mut ctx EvalCtx) call_builtin(ns string, name string, args []Value, span Span) !Value {
	key := ctx.uses[ns] or {
		return ctx.err(span, .name, 'unknown module namespace "${ns}"')
	}
	mod := ctx.registry.modules[key]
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
			if n.unit != '' || !is_safe_int(n.value) || n.value != f64(int(n.value)) {
				return ctx.err(span, .type_, 'list.get index must be a unitless integer')
			}
			mut i := int(n.value)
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
			mut items := []Value{}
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
			match args[1] {
				VNumber, VText {}
				else {
					return ctx.err(span, .type_, 'list.append value must be a scalar')
				}
			}
			mut items := []Value{}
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
			mut parts := []string{}
			for item in list.items {
				parts << ctx.value_to_text(item, span)!
			}
			return Value(VText{
				text: parts.join(sep)
			})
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
			key := match args[1] {
				VNumber, VText { map_key(args[1]) }
				else {
					return ctx.err(span, .type_, 'map.get key must be a number or text')
				}
			}
			for ent in m.entries {
				if map_key(ent.key) == key {
					return ent.value
				}
			}
			return args[2]
		}
		else {
			return ctx.err(span, .name, 'unknown function "map.${name}"')
		}
	}
}

fn (mut ctx EvalCtx) call_math(name string, args []Value, span Span) !Value {
	ctx.check_arity('math.${name}', args, 1, span)!
	n := value_as_number(args[0]) or {
		return ctx.err(span, .type_, 'math.${name} expects a number')
	}
	value := match name {
		'round' { math.round(n.value) }
		'floor' { math.floor(n.value) }
		'ceil' { math.ceil(n.value) }
		'abs' { math.abs(n.value) }
		else { return ctx.err(span, .name, 'unknown function "math.${name}"') }
	}
	return Value(VNumber{
		text:  number_text(value, n.unit)
		value: value
		unit:  n.unit
	})
}
