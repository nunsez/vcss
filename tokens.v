module vcss

// DesignToken is one resolved top-level variable, exported for tooling. It is a
// structural view of the value, not a CSS-semantic one: vcss never guesses that
// a text value is a color or a keyword.
pub struct DesignToken {
pub:
	name   string
	type_  string @[json: 'type']
	value  string
	source string
}

// TokenCollector is shared by the entry context and every module context.
@[heap]
struct TokenCollector {
mut:
	items []DesignToken
}

fn design_token_text(v Value) string {
	match v {
		VNumber {
			return v.text
		}
		VText {
			return v.text
		}
		VList {
			mut parts := []string{cap: v.items.len}
			for item in v.items {
				parts << design_token_text(item)
			}
			return parts.join(', ')
		}
		VMap {
			mut parts := []string{cap: v.entries.len}
			for entry in v.entries {
				parts << '${design_token_text(entry.key)}: ${design_token_text(entry.value)}'
			}
			return '{${parts.join(', ')}}'
		}
	}
}

fn design_token_type(v Value) string {
	return match v {
		VNumber {
			if v.unit == '' {
				'number'
			} else if v.unit == '%' {
				'percentage'
			} else {
				'dimension'
			}
		}
		VText { 'text' }
		VList { 'list' }
		VMap { 'map' }
	}
}

fn dedupe_design_tokens(items []DesignToken) []DesignToken {
	mut index := map[string]int{}
	mut out := []DesignToken{}
	for item in items {
		key := '${item.source}\x00${item.name}'
		if existing := index[key] {
			out[existing] = item
		} else {
			index[key] = out.len
			out << item
		}
	}
	return out
}

fn sort_design_tokens(mut tokens []DesignToken) {
	tokens.sort_with_compare(fn (a &DesignToken, b &DesignToken) int {
		if a.name != b.name {
			return if a.name < b.name { -1 } else { 1 }
		}
		if a.source != b.source {
			return if a.source < b.source { -1 } else { 1 }
		}
		return 0
	})
}

fn (mut ctx EvalCtx) push_token(name string, v Value) {
	if is_private_name(name) {
		return
	}
	ctx.tokens.items << DesignToken{
		name:   name
		type_:  design_token_type(v)
		value:  design_token_text(v)
		source: ctx.filename
	}
}

fn (mut ctx EvalCtx) record_token(name string, v Value) {
	if !ctx.collect_tokens || ctx.scopes.len != 1 {
		return
	}
	ctx.push_token(name, v)
}

// record_global_token records a value written through !global. The assignment
// targets the root scope even when it runs inside a mixin or loop, so it is a
// top-level design token and must replace the earlier root value.
fn (mut ctx EvalCtx) record_global_token(name string, v Value) {
	if !ctx.collect_tokens {
		return
	}
	ctx.push_token(name, v)
}
