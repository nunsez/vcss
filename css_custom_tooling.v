module vcss

struct CssCustomTarget {
	name string
	path string
	span Span
}

fn css_custom_target_at(path string, line int, col int, mut w Workspace) ?CssCustomTarget {
	key := w.canonical(path)
	index := w.load(key) or { return none }
	norm := key
	for decl in index.css_decls {
		name := decl.property.trim_space()
		if name.starts_with('--') && span_hit(decl.span, line, col, name.runes().len) {
			return CssCustomTarget{
				name: name
				path: norm
				span: decl.span
			}
		}
	}
	for r in index.css_custom_refs {
		if span_hit(r.name_span, line, col, r.name.runes().len) {
			return CssCustomTarget{
				name: r.name
				path: norm
				span: r.name_span
			}
		}
	}
	for registration in index.css_custom_registrations {
		if span_hit(registration.name_span, line, col, registration.name.runes().len) {
			return CssCustomTarget{
				name: registration.name
				path: norm
				span: registration.name_span
			}
		}
	}
	return none
}

fn css_custom_name_in_index(index SourceIndex, line int, col int) ?string {
	for decl in index.css_decls {
		name := decl.property.trim_space()
		if name.starts_with('--') && span_hit(decl.span, line, col, name.runes().len) {
			return name
		}
	}
	for r in index.css_custom_refs {
		if span_hit(r.name_span, line, col, r.name.runes().len) {
			return r.name
		}
	}
	for registration in index.css_custom_registrations {
		if span_hit(registration.name_span, line, col, registration.name.runes().len) {
			return registration.name
		}
	}
	return none
}

// css_custom_property_name_at returns the custom property name at a source
// position. It is the cheap check the LSP uses before a workspace scan.
pub fn css_custom_property_name_at(path string, src string, line int, col int) ?string {
	return css_custom_name_in_index(source_index(src, path), line, col)
}

fn collect_css_custom_locations(mut w Workspace, target CssCustomTarget, include_declaration bool) []ReferenceLocation {
	mut out := []ReferenceLocation{}
	mut seen := map[string]bool{}
	for path in w.paths {
		index := w.load(path) or { continue }
		norm := path
		for decl in index.css_decls {
			if decl.property.trim_space() != target.name {
				continue
			}
			if !include_declaration {
				continue
			}
			key := '${norm}:${decl.span.offset}'
			if !seen[key] {
				seen[key] = true
				out << ReferenceLocation{
					path: norm
					span: decl.span
				}
			}
		}
		for registration in index.css_custom_registrations {
			if registration.name != target.name || !include_declaration {
				continue
			}
			key := '${norm}:${registration.name_span.offset}'
			if !seen[key] {
				seen[key] = true
				out << ReferenceLocation{
					path: norm
					span: registration.name_span
				}
			}
		}
		for r in index.css_custom_refs {
			if r.name != target.name {
				continue
			}
			key := '${norm}:${r.name_span.offset}'
			if !seen[key] {
				seen[key] = true
				out << ReferenceLocation{
					path: norm
					span: r.name_span
				}
			}
		}
	}
	out.sort_with_compare(fn (a &ReferenceLocation, b &ReferenceLocation) int {
		if a.path != b.path {
			return a.path.compare(b.path)
		}
		return a.span.offset - b.span.offset
	})
	return out
}

// find_css_custom_property_references returns every declaration and `var()`
// reference of the custom property at the cursor across the workspace.
pub fn find_css_custom_property_references(path string, src string, line int, col int, opts ReferenceOptions) ![]ReferenceLocation {
	mut w := new_workspace_full(RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}, path, true, true)
	if w.truncated {
		return error('workspace has more than ${opts.max_files} files; raise max_files to find references safely')
	}
	w.set_current(path, src)
	target := css_custom_target_at(path, line, col, mut w) or {
		return error('no CSS custom property at the cursor')
	}
	return collect_css_custom_locations(mut w, target, opts.include_declaration)
}

// prepare_css_custom_property_rename validates a rename target without
// collecting edits.
pub fn prepare_css_custom_property_rename(path string, src string, line int, col int, opts RenameOptions) ?RenameResult {
	wopts := RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}
	mut w := new_workspace_full(wopts, path, false, true)
	w.set_current(path, src)
	target := css_custom_target_at(path, line, col, mut w) or { return none }
	return RenameResult{
		placeholder: target.name
		span:        target.span
	}
}

fn is_valid_css_custom_property_name(name string) bool {
	if !name.starts_with('--') || name.len <= 2 {
		return false
	}
	for c in name[2..] {
		if !is_css_ident_char(c) {
			return false
		}
	}
	return true
}

// rename_css_custom_property renames a custom property and every `var()`
// reference across the workspace.
pub fn rename_css_custom_property(path string, src string, line int, col int, new_name string, opts RenameOptions) !RenameResult {
	if !is_valid_css_custom_property_name(new_name) {
		return error('invalid CSS custom property name "${new_name}"')
	}
	wopts := RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}
	mut w := new_workspace_full(wopts, path, true, true)
	if w.truncated {
		return error('workspace has more than ${opts.max_files} files; raise max_files to rename safely')
	}
	w.set_current(path, src)
	target := css_custom_target_at(path, line, col, mut w) or {
		return error('no CSS custom property at the cursor')
	}
	if target.name == new_name {
		return RenameResult{
			placeholder: target.name
			span:        target.span
		}
	}
	mut edits := []RenameEdit{}
	for loc in collect_css_custom_locations(mut w, target, true) {
		edits << RenameEdit{
			path: loc.path
			span: loc.span
			text: new_name
		}
	}
	return RenameResult{
		placeholder: target.name
		span:        target.span
		edits:       edits
	}
}

// document_css_custom_property_highlights returns declaration and reference
// spans for the custom property at the cursor in the current file.
pub fn document_css_custom_property_highlights(index SourceIndex, line int, col int) ?[]Span {
	name := css_custom_name_in_index(index, line, col) or { return none }
	mut spans := []Span{}
	for decl in index.css_decls {
		if decl.property.trim_space() == name {
			spans << decl.span
		}
	}
	for r in index.css_custom_refs {
		if r.name == name {
			spans << r.name_span
		}
	}
	for registration in index.css_custom_registrations {
		if registration.name == name {
			spans << registration.name_span
		}
	}
	spans.sort_with_compare(fn (a &Span, b &Span) int {
		return a.offset - b.offset
	})
	return spans
}

// CssCustomPropertyWorkspace is the set of custom property declarations,
// @property registrations and var() references found in a workspace.
pub struct CssCustomPropertyWorkspace {
pub:
	declarations []string
	references   []string
	// truncated reports that the workspace exceeded max_files and the result
	// covers only part of it.
	truncated bool
}

// CssCustomPropertyOptions bounds a workspace custom property scan.
@[params]
pub struct CssCustomPropertyOptions {
pub:
	roots      []string
	overlay    map[string]string
	aliases    map[string]string
	max_files  int             = 20000
	cache      &WorkspaceCache = unsafe { nil }
	sig_cache  &SigCache       = unsafe { nil }
	path_cache &PathCache      = unsafe { nil }
}

// collect_css_custom_property_workspace scans roots for custom property
// declarations, @property registrations and references. Results are sorted and
// deduplicated.
pub fn collect_css_custom_property_workspace(opts CssCustomPropertyOptions) CssCustomPropertyWorkspace {
	mut w := new_workspace_full(RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}, '', true, true)
	mut declarations := map[string]bool{}
	mut references := map[string]bool{}
	for path in w.paths {
		index := w.load(path) or { continue }
		for decl in index.css_decls {
			name := decl.property.trim_space()
			if name.starts_with('--') && name != '--' {
				declarations[name] = true
			}
		}
		for registration in index.css_custom_registrations {
			declarations[registration.name] = true
		}
		for reference in index.css_custom_refs {
			references[reference.name] = true
		}
	}
	mut decls := declarations.keys()
	decls.sort()
	mut refs := references.keys()
	refs.sort()
	return CssCustomPropertyWorkspace{
		declarations: decls
		references:   refs
		truncated:    w.truncated
	}
}
