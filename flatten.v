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
	text := fragment_text_strip_first(prelude).trim_space()
	children := split_selector_list(text)
	if children.len == 0 {
		return flatten_error(filename, span, 'empty selector')
	}
	if parents.len == 0 {
		for child in children {
			if has_parent_ref(child) {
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
		if has_parent_ref(child) {
			out << expand_parent_refs(child, parents, mut budget, 0, span, filename)!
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

fn expand_parent_refs(s string, parents []string, mut budget ParentRefBudget, depth int, span Span,
	filename string) ![]string {
	idx := first_parent_ref_index(s)
	if idx < 0 {
		return [s]
	}
	if depth >= max_parent_refs {
		return flatten_limit_error(filename, span, '`&` nesting is too deep (max ${max_parent_refs})')
	}
	mut out := []string{}
	for parent in parents {
		if budget.left <= 0 {
			return flatten_limit_error(filename, span,
				'selector expansion is too large (max ${max_selector_expansions} selectors)')
		}
		budget.left--
		next := s[..idx] + parent + s[idx + 1..]
		out << expand_parent_refs(next, parents, mut budget, depth + 1, span, filename)!
	}
	return out
}
