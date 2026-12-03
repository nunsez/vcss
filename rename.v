module vcss

import os

// RenameTargetKind distinguishes a member rename from a namespace-alias
// rename. An alias is local to one file; a member may be used anywhere in the
// workspace.
enum RenameTargetKind {
	declaration
	namespace
}

// RenameTarget is the symbol found at the cursor.
struct RenameTarget {
	kind       RenameTargetKind
	decl       ResolvedDeclaration
	alias      SourceUse
	path       string
	occurrence Span
}

// RenameEdit is one text replacement. `span` covers the identifier only, so
// `$`, `@include`, `ns.` and `show`/`hide` syntax are left alone.
pub struct RenameEdit {
pub:
	path string
	span Span
	text string
}

// RenameResult is the payload for prepareRename (span + placeholder, no edits)
// and rename (edits).
pub struct RenameResult {
pub:
	placeholder string
	span        Span
	edits       []RenameEdit
}

// RenameOptions describes the workspace to search. `overlay` maps absolute
// paths to unsaved buffer text. Workspaces contain `.vcss` files only; raw
// `.css` modules are reached through `@use` when they are needed as data.
@[params]
pub struct RenameOptions {
pub:
	roots      []string
	overlay    map[string]string
	aliases    map[string]string
	max_files  int             = 20000
	cache      &WorkspaceCache = unsafe { nil }
	sig_cache  &SigCache       = unsafe { nil }
	path_cache &PathCache      = unsafe { nil }
}

// WorkspaceCache caches parsed source indexes between tooling requests. It is
// not thread-safe; use one cache per editor worker.
@[heap]
pub struct WorkspaceCache {
mut:
	indexes map[string]CachedWorkspaceIndex
	order   []string
}

struct CachedWorkspaceIndex {
	sig   SourceSig
	index SourceIndex
}

// new_workspace_cache creates an empty cache for workspace tooling.
pub fn new_workspace_cache() &WorkspaceCache {
	return &WorkspaceCache{
		indexes: map[string]CachedWorkspaceIndex{}
		order:   []string{}
	}
}

struct Workspace {
mut:
	comp       &Compiler
	overlay    &Overlay
	provider   &CachedProvider
	paths      []string
	texts      map[string]string
	indexes    map[string]SourceIndex
	cache      &WorkspaceCache = unsafe { nil }
	path_cache &PathCache      = unsafe { nil }
	truncated  bool
}

// root_for_path picks the deepest configured root that contains path. An
// empty path means a workspace-wide request, so the first root is used. A path
// outside every root is rooted at its own directory: returning '' would remove
// the @use/@forward restriction entirely.
pub fn root_for_path(roots []string, path string) string {
	if path == '' || path == '<stdin>' {
		if roots.len == 0 {
			return ''
		}
		return canonical_path(roots[0], false)
	}
	norm := os.norm_path(os.abs_path(path))
	mut best := ''
	for root in roots {
		resolved := canonical_path(root, false)
		if norm == resolved || norm.starts_with(resolved + os.path_separator) {
			if resolved.len > best.len {
				best = resolved
			}
		}
	}
	if best != '' {
		return best
	}
	dir := os.dir(norm)
	if dir == '' {
		return canonical_path(norm, false)
	}
	return canonical_path(dir, false)
}

fn new_workspace(opts RenameOptions, current_path string, scan bool) &Workspace {
	return new_workspace_full(opts, current_path, scan, false)
}

// new_workspace_full is the internal constructor. `include_css` is reserved
// for custom-property tooling, which reads raw `.css` modules as data.
fn workspace_path(path string, cache &PathCache) string {
	if cache != unsafe { nil } {
		return cache.key(path)
	}
	return canonical_path(os.norm_path(os.abs_path(path)), false)
}

fn new_workspace_full(opts RenameOptions, current_path string, scan bool, include_css bool) &Workspace {
	base := SourceProvider(new_disk_provider())
	sig_cache := if opts.sig_cache != unsafe { nil } { opts.sig_cache } else { new_sig_cache() }
	provider := new_cached_provider(base, sig_cache)
	mut overlay := new_overlay(SourceProvider(provider))
	for path, text in opts.overlay {
		overlay.set(os.norm_path(os.abs_path(path)), text)
	}
	root := root_for_path(opts.roots, current_path)
	comp := new_compiler(CompileOptions{
		fs:      SourceProvider(overlay)
		root:    root
		aliases: opts.aliases
	})
	mut paths := []string{}
	mut truncated := false
	if scan {
		mut roots := opts.roots.clone()
		if roots.len == 0 && current_path != '' {
			roots << os.dir(current_path)
		}
		if include_css {
			paths, truncated = collect_workspace_files_with(roots, opts.overlay,
				opts.max_files, true)
		} else {
			paths, truncated = collect_workspace_files(roots, opts.overlay, opts.max_files)
		}
	}
	mut canonical_paths := []string{cap: paths.len}
	mut seen_paths := map[string]bool{}
	for path in paths {
		key := workspace_path(path, opts.path_cache)
		if key in seen_paths {
			continue
		}
		seen_paths[key] = true
		canonical_paths << key
	}
	canonical_paths.sort()
	return &Workspace{
		comp:       comp
		overlay:    overlay
		provider:   provider
		paths:      canonical_paths
		texts:      map[string]string{}
		indexes:    map[string]SourceIndex{}
		cache:      opts.cache
		path_cache: opts.path_cache
		truncated:  truncated
	}
}

fn collect_workspace_files(roots []string, overlay map[string]string, max_files int) ([]string, bool) {
	return collect_workspace_files_with(roots, overlay, max_files, false)
}

fn path_within_roots(roots []string, path string) bool {
	if roots.len == 0 {
		return true
	}
	norm := os.norm_path(os.abs_path(path))
	for root in roots {
		raw := os.norm_path(os.abs_path(root))
		resolved := canonical_path(root, false)
		if norm == raw || norm.starts_with(raw + os.path_separator) || norm == resolved
			|| norm.starts_with(resolved + os.path_separator) {
			return true
		}
	}
	return false
}

fn collect_workspace_files_with(roots []string, overlay map[string]string, max_files int, include_css bool) ([]string, bool) {
	extensions := if include_css { ['.vcss', '.css'] } else { ['.vcss'] }
	result := collect_files(
		roots:       roots
		extensions:  extensions
		max_files:   max_files
		skip_hidden: true
	)
	mut out := result.paths.clone()
	mut seen := map[string]bool{}
	for path in out {
		seen[path] = true
	}
	mut truncated := result.truncated
	for path, _ in overlay {
		key := os.norm_path(os.abs_path(path))
		if key in seen || os.file_ext(key).to_lower() !in extensions {
			continue
		}
		if !path_within_roots(roots, key) {
			continue
		}
		if out.len >= max_files {
			truncated = true
			break
		}
		seen[key] = true
		out << key
	}
	out.sort()
	return out, truncated
}

fn (w &Workspace) canonical(path string) string {
	return workspace_path(path, w.path_cache)
}

fn (mut w Workspace) set_current(path string, src string) {
	key := w.canonical(path)
	w.set_current_index(path, src, source_index(src, key))
}

fn (mut w Workspace) set_current_index(path string, src string, index SourceIndex) {
	key := w.canonical(path)
	w.texts[key] = src
	w.indexes[key] = index
	w.overlay.set(key, src)
	if key !in w.paths {
		w.paths << key
		w.paths.sort()
	}
}

fn (mut w Workspace) load(path string) ?SourceIndex {
	key := w.canonical(path)
	if size := w.provider.size_key(key) {
		if size > max_source_bytes {
			return none
		}
	}
	if index := w.indexes[key] {
		return index
	}
	if src := w.overlay.file_by_key(key) {
		index := source_index(src.text, key)
		w.indexes[key] = index
		w.texts[key] = src.text
		if w.cache != unsafe { nil } {
			w.cache.put(key, CachedWorkspaceIndex{
				sig:   src.sig
				index: index
			})
		}
		return index
	}
	mut sig := SourceSig{}
	if w.cache != unsafe { nil } {
		sig = w.provider.sig_key(key)
		if cached := w.cache.indexes[key] {
			if cached.sig.same_content(sig) {
				w.indexes[key] = cached.index
				return cached.index
			}
		}
	}
	src := w.provider.load_key(key) or { return none }
	index := source_index(src.text, key)
	w.indexes[key] = index
	w.texts[key] = src.text
	if w.cache != unsafe { nil } {
		w.cache.put(key, CachedWorkspaceIndex{
			sig:   src.sig
			index: index
		})
	}
	return index
}

fn (mut c WorkspaceCache) put(key string, entry CachedWorkspaceIndex) {
	if key !in c.indexes {
		c.order << key
	}
	c.indexes[key] = entry
	if c.order.len > max_workspace_cache_entries {
		oldest := c.order[0]
		c.order.delete(0)
		c.indexes.delete(oldest)
	}
}

fn span_hit(span Span, line int, col int, name_len int) bool {
	return span.line == line && col >= span.col && col < span.col + name_len
}

fn module_target_path(base_file string, rel string, aliases map[string]string) string {
	if rel == '' || rel.starts_with('vcss:') {
		return ''
	}
	return resolve_module_path(base_file, rel, PathOptions{
		aliases: aliases
	})
}

fn find_mixin_parameter(decls []SourceDeclaration, mixin_decl SourceDeclaration, name string) ?SourceDeclaration {
	for d in decls {
		if d.kind != .parameter || d.name != name {
			continue
		}
		if d.scope.start.offset == mixin_decl.span.offset {
			return d
		}
	}
	return none
}

fn resolve_reference(path string, index SourceIndex, r SourceReference, mut w Workspace) ?ResolvedDeclaration {
	match r.kind {
		.variable, .mixin {
			if r.namespace == '' {
				if r.kind == .variable {
					if d := find_variable_at(index.declarations, r.name, r.name_span) {
						return ResolvedDeclaration{
							path: path
							decl: d
						}
					}
				} else {
					if d := find_export_declaration(index.declarations, .mixin, r.name) {
						return ResolvedDeclaration{
							path: path
							decl: d
						}
					}
				}
				return none
			}
			mut target_path := ''
			for use in index.uses {
				if use.namespace == r.namespace {
					target_path = module_target_path(path, use.path, w.comp.options.aliases)
					break
				}
			}
			if target_path == '' {
				return none
			}
			kind := if r.kind == .variable {
				DeclarationKind.variable
			} else {
				DeclarationKind.mixin
			}
			return resolve_module_member(target_path, r.name, kind, mut w.comp)
		}
		.parameter {
			target_path := if r.namespace == '' {
				path
			} else {
				mut ns_path := ''
				for use in index.uses {
					if use.namespace == r.namespace {
						ns_path = module_target_path(path, use.path, w.comp.options.aliases)
						break
					}
				}
				ns_path
			}
			if target_path == '' {
				return none
			}
			mut target_index := index
			mut mixin_decl := SourceDeclaration{}
			if r.namespace == '' {
				mixin_decl = find_export_declaration(index.declarations, .mixin,
					r.owner) or { return none }
			} else {
				res := resolve_module_member(target_path, r.owner, .mixin, mut w.comp) or {
					return none
				}
				target_index = w.load(res.path) or { return none }
				mixin_decl = res.decl
				target_path = res.path
			}
			param := find_mixin_parameter(target_index.declarations, mixin_decl,
				r.name) or { return none }
			return ResolvedDeclaration{
				path: target_path
				decl: param
			}
		}
		.config_key {
			target_path := module_target_path(path, r.module_path, w.comp.options.aliases)
			if target_path == '' {
				return none
			}
			kind := if r.kind == .config_key || r.is_var {
				DeclarationKind.variable
			} else {
				DeclarationKind.mixin
			}
			return resolve_module_member(target_path, r.name, kind, mut w.comp)
		}
	}
}

fn symbol_at(path string, line int, col int, mut w Workspace) ?RenameTarget {
	key := w.canonical(path)
	index := w.load(key) or { return none }
	for d in index.declarations {
		if span_hit(d.name_span, line, col, d.name.runes().len) {
			return RenameTarget{
				kind:       .declaration
				decl:       ResolvedDeclaration{
					path: key
					decl: d
				}
				path:       key
				occurrence: d.name_span
			}
		}
	}
	for r in index.references {
		if span_hit(r.name_span, line, col, r.name.runes().len) {
			if res := resolve_reference(key, index, r, mut w) {
				return RenameTarget{
					kind:       .declaration
					decl:       res
					path:       res.path
					occurrence: r.name_span
				}
			}
		}
		if r.namespace != '' && r.namespace_span.line > 0
			&& span_hit(r.namespace_span, line, col, r.namespace.runes().len) {
			for use in index.uses {
				if use.namespace == r.namespace && use.namespace_span.line > 0 {
					return RenameTarget{
						kind:       .namespace
						alias:      use
						path:       key
						occurrence: r.namespace_span
					}
				}
			}
		}
	}
	for use in index.uses {
		if use.namespace_span.line > 0 && span_hit(use.namespace_span, line, col, use.namespace.runes().len) {
			return RenameTarget{
				kind:       .namespace
				alias:      use
				path:       key
				occurrence: use.namespace_span
			}
		}
	}
	return none
}

fn same_declaration(a ResolvedDeclaration, b ResolvedDeclaration) bool {
	if a.path != b.path {
		return false
	}
	return a.decl.kind == b.decl.kind && a.decl.name == b.decl.name
		&& a.decl.span.line == b.decl.span.line && a.decl.span.col == b.decl.span.col
		&& a.decl.span.offset == b.decl.span.offset
}

fn renamed_exposed_name(exposed string, old_name string, new_name string) string {
	if exposed.ends_with(old_name) {
		return exposed[..exposed.len - old_name.len] + new_name
	}
	return new_name
}

// same_scope reports whether two declarations share the same lexical scope.
pub fn same_scope(a SourceScope, b SourceScope) bool {
	return a.depth == b.depth && a.start.offset == b.start.offset
		&& a.end.offset == b.end.offset
}

fn same_declaration_identity(a SourceDeclaration, b SourceDeclaration) bool {
	return a.kind == b.kind && a.span.line == b.span.line && a.span.col == b.span.col
		&& a.span.offset == b.span.offset && same_scope(a.scope, b.scope)
}

fn same_source_declaration(a SourceDeclaration, b SourceDeclaration) bool {
	return a.name == b.name && same_declaration_identity(a, b)
}

// is_variable_kind reports whether a declaration introduces a variable-like
// name that completion and rename treat as `$name`.
pub fn is_variable_kind(kind DeclarationKind) bool {
	return kind == .variable || kind == .parameter || kind == .loop_variable
}

fn check_collision(mut w Workspace, target RenameTarget, new_name string) ?string {
	if target.kind == .namespace {
		index := w.load(target.path) or { return none }
		for use in index.uses {
			if use.namespace == new_name && use.namespace != target.alias.namespace {
				return 'namespace "${new_name}" is already used in this file'
			}
		}
		return none
	}
	path := target.decl.path
	index := w.load(path) or { return none }
	target_decl := target.decl.decl
	if target_decl.scope.depth == 0 && !is_private_name(target_decl.name)
		&& is_private_name(new_name) {
		kind := if target_decl.kind == .mixin { 'mixin' } else { 'variable' }
		return 'renaming a top-level public ${kind} to a private name would break @use'
	}
	if target_decl.kind == .mixin {
		for d in index.declarations {
			if d.kind == .mixin && d.name == new_name {
				return 'mixin "${new_name}" is already defined'
			}
		}
		return none
	}
	// Simulate the rename on the declaration list and verify that every local
	// reference still resolves to the same declaration. This catches both
	// directions: a reference to the renamed symbol captured by an existing
	// `new_name`, and a reference to another `new_name` captured by the renamed
	// symbol. It is precise, so a shadowing declaration in a sibling or
	// unreferenced scope does not block a safe rename.
	mut renamed := index.declarations.clone()
	mut target_index := -1
	for i, d in renamed {
		if same_source_declaration(d, target_decl) {
			target_index = i
			break
		}
	}
	if target_index < 0 {
		return none
	}
	target_copy := renamed[target_index]
	renamed[target_index] = SourceDeclaration{
		kind:      target_copy.kind
		name:      new_name
		span:      target_copy.span
		name_span: target_copy.name_span
		doc:       target_copy.doc
		signature: target_copy.signature
		scope:     target_copy.scope
	}
	for d in renamed {
		if d.name != new_name || !is_variable_kind(d.kind) {
			continue
		}
		if same_source_declaration(d, renamed[target_index]) {
			continue
		}
		if same_scope(d.scope, target_decl.scope) {
			return 'variable "${new_name}" is already defined in this scope'
		}
	}
	for r in index.references {
		if r.kind != .variable || r.namespace != '' {
			continue
		}
		old := find_variable_at(index.declarations, r.name, r.name_span) or { continue }
		ref_name := if same_source_declaration(old, target_decl) { new_name } else { r.name }
		new := find_variable_at(renamed, ref_name, r.name_span) or {
			return 'renaming to "${new_name}" would leave a reference unresolved'
		}
		if !same_declaration_identity(old, new) {
			return 'renaming to "${new_name}" would change the meaning of a reference'
		}
	}
	return none
}

fn collect_edits(mut w Workspace, target RenameTarget, new_name string) ![]RenameEdit {
	mut edits := []RenameEdit{}
	if target.kind == .namespace {
		index := w.load(target.path) or { return error('cannot read ${target.path}') }
		old := target.alias.namespace
		edits << RenameEdit{
			path: target.path
			span: target.alias.namespace_span
			text: new_name
		}
		for r in index.references {
			if r.namespace == old && r.namespace_span.line > 0 {
				edits << RenameEdit{
					path: target.path
					span: r.namespace_span
					text: new_name
				}
			}
		}
		return finalize_edits(edits)
	}
	edits << RenameEdit{
		path: target.decl.path
		span: target.decl.decl.name_span
		text: new_name
	}
	for path in w.paths {
		index := w.load(path) or { return error('cannot read ${path}') }
		for r in index.references {
			res := resolve_reference(path, index, r, mut w) or { continue }
			if !same_declaration(res, target.decl) {
				continue
			}
			mut text := new_name
			if r.namespace != '' || r.kind == .config_key {
				text = renamed_exposed_name(r.name, res.decl.name, new_name)
			}
			edits << RenameEdit{
				path: path
				span: r.name_span
				text: text
			}
		}
	}
	return finalize_edits(edits)
}

fn finalize_edits(edits []RenameEdit) []RenameEdit {
	mut sorted := edits.clone()
	sorted.sort_with_compare(fn (a &RenameEdit, b &RenameEdit) int {
		if a.path != b.path {
			return if a.path < b.path { -1 } else { 1 }
		}
		if a.span.offset != b.span.offset {
			return a.span.offset - b.span.offset
		}
		return 0
	})
	mut out := []RenameEdit{cap: sorted.len}
	for edit in sorted {
		if out.len > 0 {
			last := out[out.len - 1]
			if last.path == edit.path && last.span.offset == edit.span.offset {
				continue
			}
		}
		out << edit
	}
	return out
}

fn target_name(target RenameTarget) string {
	return if target.kind == .namespace { target.alias.namespace } else { target.decl.decl.name }
}

fn target_span(target RenameTarget) Span {
	return target.occurrence
}

// prepare_rename returns the symbol at the cursor without changing anything.
pub fn prepare_rename(path string, src string, line int, col int, opts RenameOptions) ?RenameResult {
	mut w := new_workspace(opts, path, false)
	w.set_current(path, src)
	target := symbol_at(path, line, col, mut w) or { return none }
	return RenameResult{
		placeholder: target_name(target)
		span:        target_span(target)
	}
}

// rename_symbol renames the symbol at the cursor across the workspace. It
// returns every edit needed to keep the program meaning the same, or an error
// when the new name is invalid or would collide.
pub fn rename_symbol(path string, src string, line int, col int, new_name string, opts RenameOptions) !RenameResult {
	if !is_valid_ident(new_name) {
		return error('invalid identifier "${new_name}"')
	}
	mut w := new_workspace(opts, path, true)
	if w.truncated {
		return error('workspace has more than ${opts.max_files} files; raise max_files to rename safely')
	}
	w.set_current(path, src)
	target := symbol_at(path, line, col, mut w) or { return error('no symbol at the cursor') }
	old_name := target_name(target)
	if old_name == new_name {
		return RenameResult{
			placeholder: old_name
			span:        target_span(target)
		}
	}
	if message := check_collision(mut w, target, new_name) {
		return error(message)
	}
	edits := collect_edits(mut w, target, new_name)!
	return RenameResult{
		placeholder: old_name
		span:        target_span(target)
		edits:       edits
	}
}

// ReferenceLocation is one occurrence of a symbol in the workspace.
pub struct ReferenceLocation {
pub:
	path string
	span Span
}

// ReferenceOptions controls a workspace-wide reference search. Overlay maps
// absolute paths to unsaved buffer text.
@[params]
pub struct ReferenceOptions {
pub:
	roots               []string
	overlay             map[string]string
	aliases             map[string]string
	max_files           int             = 20000
	include_declaration bool            = true
	cache               &WorkspaceCache = unsafe { nil }
	sig_cache           &SigCache       = unsafe { nil }
	path_cache          &PathCache      = unsafe { nil }
}

// WorkspaceSymbol is one declaration found by a workspace symbol query.
pub struct WorkspaceSymbol {
pub:
	name string
	kind DeclarationKind
	path string
	span Span
}

// WorkspaceSymbolOptions controls a workspace symbol search.
@[params]
pub struct WorkspaceSymbolOptions {
pub:
	roots      []string
	overlay    map[string]string
	aliases    map[string]string
	max_files  int             = 20000
	cache      &WorkspaceCache = unsafe { nil }
	sig_cache  &SigCache       = unsafe { nil }
	path_cache &PathCache      = unsafe { nil }
}

fn finalize_locations(locations []ReferenceLocation) []ReferenceLocation {
	mut sorted := locations.clone()
	sorted.sort_with_compare(fn (a &ReferenceLocation, b &ReferenceLocation) int {
		if a.path != b.path {
			return if a.path < b.path { -1 } else { 1 }
		}
		return a.span.offset - b.span.offset
	})
	mut out := []ReferenceLocation{cap: sorted.len}
	for loc in sorted {
		if out.len > 0 {
			last := out[out.len - 1]
			if last.path == loc.path && last.span.offset == loc.span.offset {
				continue
			}
		}
		out << loc
	}
	return out
}

fn collect_reference_locations(mut w Workspace, target RenameTarget, include_declaration bool) []ReferenceLocation {
	mut out := []ReferenceLocation{}
	if target.kind == .namespace {
		index := w.load(target.path) or { return out }
		if include_declaration && target.alias.namespace_span.line > 0 {
			out << ReferenceLocation{
				path: target.path
				span: target.alias.namespace_span
			}
		}
		for r in index.references {
			if r.namespace == target.alias.namespace && r.namespace_span.line > 0 {
				out << ReferenceLocation{
					path: target.path
					span: r.namespace_span
				}
			}
		}
		return finalize_locations(out)
	}
	if include_declaration {
		out << ReferenceLocation{
			path: target.decl.path
			span: target.decl.decl.name_span
		}
	}
	for path in w.paths {
		index := w.load(path) or { continue }
		for r in index.references {
			res := resolve_reference(path, index, r, mut w) or { continue }
			if same_declaration(res, target.decl) {
				out << ReferenceLocation{
					path: path
					span: r.name_span
				}
			}
		}
	}
	return finalize_locations(out)
}

// find_references returns every occurrence of the symbol at the cursor. It
// scans the workspace bounded by `max_files`; a truncated scan is an error,
// because a partial reference list is worse than no answer.
pub fn find_references(path string, src string, line int, col int, opts ReferenceOptions) ![]ReferenceLocation {
	mut w := new_workspace(RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}, path, true)
	if w.truncated {
		return error('workspace has more than ${opts.max_files} files; raise max_files to find references safely')
	}
	w.set_current(path, src)
	target := symbol_at(path, line, col, mut w) or { return error('no symbol at the cursor') }
	return collect_reference_locations(mut w, target, opts.include_declaration)
}

// document_highlights returns the occurrences of the symbol at the cursor in
// the current file only. It does not scan the workspace.
pub fn document_highlights(path string, src string, line int, col int) ![]Span {
	return document_highlights_from_index(path, src, source_index(src, path), line, col)
}

// document_highlights_from_index reuses an index built by the caller (the LSP
// document cache) instead of reparsing the current buffer.
pub fn document_highlights_from_index(path string, src string, parsed_index SourceIndex, line int, col int) ![]Span {
	mut w := new_workspace(RenameOptions{}, path, false)
	w.set_current_index(path, src, parsed_index)
	target := symbol_at(path, line, col, mut w) or { return error('no symbol at the cursor') }
	current := w.canonical(path)
	index := w.load(current) or { return [] }
	mut spans := []Span{}
	if target.kind == .namespace {
		if target.alias.namespace_span.line > 0 {
			spans << target.alias.namespace_span
		}
		for r in index.references {
			if r.namespace == target.alias.namespace && r.namespace_span.line > 0 {
				spans << r.namespace_span
			}
		}
	} else {
		if target.decl.path == current {
			spans << target.decl.decl.name_span
		}
		for r in index.references {
			res := resolve_reference(current, index, r, mut w) or { continue }
			if same_declaration(res, target.decl) {
				spans << r.name_span
			}
		}
	}
	mut sorted := spans.clone()
	sorted.sort_with_compare(fn (a &Span, b &Span) int {
		return a.offset - b.offset
	})
	mut out := []Span{cap: sorted.len}
	for span in sorted {
		if out.len > 0 && out[out.len - 1].offset == span.offset {
			continue
		}
		out << span
	}
	return out
}

// workspace_symbols returns top-level declarations whose name contains `query`
// (case-insensitive). The result is sorted by name and path.
pub fn workspace_symbols(query string, opts WorkspaceSymbolOptions) ![]WorkspaceSymbol {
	mut w := new_workspace(RenameOptions{
		roots:      opts.roots
		overlay:    opts.overlay
		aliases:    opts.aliases
		max_files:  opts.max_files
		cache:      opts.cache
		sig_cache:  opts.sig_cache
		path_cache: opts.path_cache
	}, '', true)
	if w.truncated {
		return error('workspace has more than ${opts.max_files} files; raise max_files to search symbols safely')
	}
	q := query.to_lower()
	mut out := []WorkspaceSymbol{}
	for path in w.paths {
		index := w.load(path) or { continue }
		for d in index.declarations {
			if d.scope.depth != 0 {
				continue
			}
			if q != '' && !d.name.to_lower().contains(q) {
				continue
			}
			out << WorkspaceSymbol{
				name: d.name
				kind: d.kind
				path: path
				span: d.name_span
			}
		}
	}
	out.sort_with_compare(fn (a &WorkspaceSymbol, b &WorkspaceSymbol) int {
		if a.name != b.name {
			return if a.name < b.name { -1 } else { 1 }
		}
		if a.path != b.path {
			return if a.path < b.path { -1 } else { 1 }
		}
		return a.span.offset - b.span.offset
	})
	return out
}
