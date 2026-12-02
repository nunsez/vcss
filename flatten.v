module vcss

// Selector combination helpers used by the streaming emitter.

fn flatten_error(filename string, span Span, msg string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     span
			category: .structure
			message:  msg
		}]
	})
}

fn flatten_limit_error(filename string, span Span, msg string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     span
			category: .limit
			message:  msg
		}]
	})
}

fn combine_selectors(parents []string, prelude CssFragment, span Span, filename string) ![]string {
	children := split_selector_fragment(prelude)
	return combine_selector_parts(parents, children, span, filename)
}

// combine_selector_text combines already-split parent selectors with one
// authored selector string. It is the tooling entry point for selector hover;
// the compiler uses combine_selectors with a parsed fragment.
pub fn combine_selector_text(parents []string, child string) ![]string {
	scan := scan_selector_list(child)
	if !scan.valid {
		return flatten_error('', Span{}, scan.error)
	}
	return combine_selector_parts(parents, scan.parts, Span{}, '')
}

fn combine_selector_parts(parents []string, children []string, span Span, filename string) ![]string {
	if children.len == 0 {
		return flatten_error(filename, span, 'empty selector')
	}
	if parents.len == 0 {
		for child in children {
			if scan_selector_list(child).parent_refs.len > 0 {
				return flatten_error(filename, span, '`&` is not allowed at the root')
			}
		}
		return children
	}
	mut out := []string{}
	mut budget := ParentRefBudget{
		left: max_selector_expansions
	}
	for child in children {
		refs := scan_selector_list(child).parent_refs
		if refs.len > 0 {
			out << expand_parent_refs(child, refs, parents, 0, '', mut budget, 0, span, filename)!
		} else {
			for parent in parents {
				out << '${parent} ${child}'
				if out.len > max_selector_expansions {
					return flatten_limit_error(filename, span,
						'selector expansion is too large (max ${max_selector_expansions} selectors)')
				}
			}
		}
		if out.len > max_selector_expansions {
			return flatten_limit_error(filename, span,
				'selector expansion is too large (max ${max_selector_expansions} selectors)')
		}
	}
	return out
}

struct ParentRefBudget {
mut:
	left int
}

// expand_parent_refs replaces every `&` position from one initial scan. It
// never re-tokenizes the selector, so a deep BEM expansion stays linear in the
// number of generated selectors.
fn expand_parent_refs(s string, refs []int, parents []string, start int, acc string,
	mut budget ParentRefBudget, depth int, span Span, filename string) ![]string {
	if depth >= refs.len {
		return [acc + s[start..]]
	}
	if depth >= max_parent_refs {
		return flatten_limit_error(filename, span, '`&` nesting is too deep (max ${max_parent_refs})')
	}
	pos := refs[depth]
	mut out := []string{}
	for parent in parents {
		if budget.left <= 0 {
			return flatten_limit_error(filename, span,
				'selector expansion is too large (max ${max_selector_expansions} selectors)')
		}
		budget.left--
		out << expand_parent_refs(s, refs, parents, pos + 1, acc + s[start..pos] + parent,
			mut budget, depth + 1, span, filename)!
	}
	return out
}
