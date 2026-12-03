module vcss

import os
import time

// MapProvider serves a fixed in-memory tree. It exists to prove that a provider
// with is_virtual() == true never needs the filesystem. Keys are normalised the
// same way the compiler normalises virtual paths, so the tree is
// platform-independent.
struct MapProvider {
	files map[string]string
}

fn (p &MapProvider) load(path string) ?Source {
	key := norm_virtual_path(path)
	text := p.files[key] or { return none }
	return Source{
		path: key
		text: text
		sig:  p.sig(key)
	}
}

fn (p &MapProvider) sig(path string) SourceSig {
	key := norm_virtual_path(path)
	text := p.files[key] or { return missing_sig }
	return SourceSig{
		origin: .overlay
		hash:   text.hash().str()
		size:   text.len
	}
}

fn (p &MapProvider) size(path string) ?i64 {
	key := norm_virtual_path(path)
	text := p.files[key] or { return none }
	return text.len
}

fn (p &MapProvider) invalidate(path string) {
	_ = path
}

fn (p &MapProvider) clear() {}

fn (p &MapProvider) is_virtual() bool {
	return true
}

fn (p &MapProvider) revision() int {
	return 0
}

fn prov_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-provider-${os.getpid()}-${name}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn prov_write(path string, content string) {
	os.write_file(path, content) or { panic(err.msg()) }
}

fn test_sig_str_contract() {
	assert missing_sig.str() == 'missing'
	assert missing_sig.is_missing()
	assert SourceSig{
		origin: .disk
		hash:   'abc'
		mtime:  7
		size:   9
	}.str() == 'disk:abc:7:9'
	assert SourceSig{
		origin: .overlay
		hash:   'abc'
	}.str() == 'overlay:abc'
	assert !SourceSig{
		origin: .overlay
		hash:   'abc'
	}.is_missing()
}

fn test_same_content_ignores_metadata() {
	a := SourceSig{
		origin: .disk
		hash:   'abc'
		mtime:  1
		size:   2
	}
	b := SourceSig{
		origin: .disk
		hash:   'abc'
		mtime:  99
		size:   2
	}
	assert a.same_content(b), 'a touch must not invalidate a cache entry'
	assert !a.same_content(SourceSig{
		origin: .disk
		hash:   'abd'
		mtime:  1
		size:   2
	})
	assert !a.same_content(missing_sig)
	assert !missing_sig.same_content(missing_sig)
}

fn test_provider_virtualness() {
	assert !new_disk_provider().is_virtual()
	assert EmptyProvider{}.is_virtual()
	base := new_disk_provider()
	assert new_overlay(base).is_virtual() == base.is_virtual()
	assert new_overlay(EmptyProvider{}).is_virtual()
	assert cached_provider(new_disk_provider()).is_virtual() == false
	assert cached_provider(EmptyProvider{}).is_virtual()
}

fn test_disk_provider_is_stateless_and_cached_provider_memoises() {
	dir := prov_temp_dir('sig-cache')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'a.vcss')
	prov_write(path, '.a { x: 1; }\n')

	disk := new_disk_provider()
	first := disk.sig(path)
	prov_write(path, '.a { x: 2; }\n')
	second := disk.sig(path)
	assert first != second, 'a stateless provider must observe the edit'
	assert first.origin == .disk

	cached := cached_provider(new_disk_provider())
	cached_first := cached.sig(path)
	prov_write(path, '.a { x: 3; }\n')
	assert cached.sig(path) == cached_first, 'a cached provider must serve the memoised signature'
	cached.invalidate(path)
	assert cached.sig(path) != cached_first, 'invalidate must drop the memoised signature'
}

fn test_overlay_sig_origin_distinguishes_buffers_from_disk() {
	dir := prov_temp_dir('sig-origin')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'a.vcss')
	prov_write(path, '.a { x: 1; }\n')
	mut overlay := new_overlay(new_disk_provider())
	assert overlay.sig(path).origin == .disk
	overlay.set(path, '.a { x: 2; }\n')
	sig := overlay.sig(path)
	assert sig.origin == .overlay
	assert sig.hash != new_disk_provider().sig(path).hash
	overlay.remove(path)
	assert overlay.sig(path).origin == .disk
}

fn test_resolve_module_path_virtual_does_not_use_cwd() {
	assert resolve_module_path('<stdin>', 'x.vcss', virtual: true) == 'x.vcss'
	assert resolve_module_path('', 'parts/x.vcss', virtual: true) == 'parts/x.vcss'
}

fn test_virtual_root_does_not_touch_filesystem() {
	// The root does not exist on disk: with a virtual provider it must still be
	// accepted and enforced as a string prefix.
	prov := &MapProvider{
		files: {
			'/virtual/app.vcss':          "@use 'parts/tokens.vcss';\n.a { color: #{tokens.$brand}; }\n"
			'/virtual/parts/tokens.vcss': '$brand := #06c;\n'
		}
	}
	css := compile(prov.files['/virtual/app.vcss'], '/virtual/app.vcss', fs: prov, root: '/virtual') or {
		panic(err.msg())
	}
	assert css.contains('color: #06c;')
}

fn test_virtual_root_rejects_paths_outside_prefix() {
	prov := &MapProvider{
		files: {
			'/virtual/app.vcss': "@use '../outside.vcss';\n.a { x: y; }\n"
			'/outside.vcss':     '.o { x: y; }\n'
		}
	}
	if _ := compile(prov.files['/virtual/app.vcss'], '/virtual/app.vcss',
		fs:   prov
		root: '/virtual'
	) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('outside --root')
	}
}

fn test_overlay_above_signature_cache_sees_unsaved_module() {
	dir := prov_temp_dir('overlay-cache')
	defer {
		os.rmdir_all(dir) or {}
	}
	tokens := os.join_path(dir, 'tokens.vcss')
	app := os.join_path(dir, 'app.vcss')
	prov_write(tokens, '$brand := #06c;\n')
	prov_write(app, "@use 'tokens.vcss';\n.a { color: #{tokens.$brand}; }\n")
	// The signature cache wraps the disk, never the overlay: memoising an
	// unsaved buffer would freeze it until the next save.
	mut overlay := new_overlay(cached_provider(new_disk_provider()))
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(overlay) })
	first := comp.compile_file(app) or { panic(err.msg()) }
	assert first.css.contains('color: #06c;')
	overlay.set(tokens, '$brand := #c00;\n')
	second := comp.compile_file(app) or { panic(err.msg()) }
	assert second.css.contains('color: #c00;')
}

fn test_metadata_only_change_keeps_module_cache_entry() {
	dir := prov_temp_dir('touch')
	defer {
		os.rmdir_all(dir) or {}
	}
	dep := os.join_path(dir, 'dep.vcss')
	app := os.join_path(dir, 'app.vcss')
	prov_write(dep, '.dep { x: 1; }\n')
	prov_write(app, "@use 'dep.vcss';\n.app { y: 2; }\n")
	cache := new_module_cache()
	compile_file_result(app, cache: cache) or { panic(err.msg()) }
	misses := cache.misses()
	// Touch the dependency without changing its bytes: the content hash is
	// unchanged, so the cached module must stay valid.
	later := time.now().unix() + 5
	os.utime(dep, later, later) or { panic(err.msg()) }
	compile_file_result(app, cache: cache) or { panic(err.msg()) }
	assert cache.misses() == misses, 'a metadata-only change must not reload the module'
	assert cache.hits() > 0
}

fn test_module_cache_hit_returns_the_same_module() {
	mut cache := new_module_cache()
	prov := EmptyProvider{}
	mod := &Module{
		key:  'k'
		path: 'k'
	}
	cache.put('ck', mod)
	first := cache.get('ck', prov) or { panic('expected a hit') }
	second := cache.get('ck', prov) or { panic('expected a hit') }
	assert uint(first) == uint(second), 'a cache hit must not copy the module'
	assert cache.hits() == 2
	assert cache.misses() == 0
}

fn test_compiler_reset_clears_provider_signature_cache() {
	dir := prov_temp_dir('reset-sig')
	defer {
		os.rmdir_all(dir) or {}
	}
	dep := os.join_path(dir, 'dep.vcss')
	prov_write(dep, '.dep { x: 1; }\n')
	mut cached := cached_provider(new_disk_provider())
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(cached) })
	comp.compile_file(dep) or { panic(err.msg()) }
	assert cached.cache.len() > 0
	comp.reset()
	assert cached.cache.len() == 0
}

fn test_overlay_canonicalizes_symlink_paths() {
	$if windows {
		return
	}
	dir := prov_temp_dir('overlay-symlink')
	defer {
		os.rmdir_all(dir) or {}
	}
	real := os.join_path(dir, 'real.vcss')
	link := os.join_path(dir, 'link.vcss')
	app := os.join_path(dir, 'app.vcss')
	prov_write(real, '$brand := #06c;\n')
	prov_write(app, "@use 'link.vcss';\n.a { color: #{link.$brand}; }\n")
	os.symlink(real, link) or { return }
	mut overlay := new_overlay(new_disk_provider())
	overlay.set(link, '$brand := #c00;\n')
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(overlay) })
	out := comp.compile_file(app) or { panic(err.msg()) }
	assert out.css.contains('color: #c00;')
}

fn test_cached_provider_invalidates_on_overlay_revision() {
	mut base := &MapProvider{
		files: {
			'/virtual/app.vcss': '$x := 1;\n'
		}
	}
	mut overlay := new_overlay(base)
	mut cached := cached_provider(overlay)
	first := cached.sig('/virtual/app.vcss')
	overlay.set('/virtual/app.vcss', '$x := 2;\n')
	second := cached.sig('/virtual/app.vcss')
	assert first.hash != second.hash
}

fn test_cached_provider_invalidates_only_changed_overlay_path() {
	mut base := &MapProvider{
		files: {
			'/virtual/a.vcss': '$a := 1;\n'
			'/virtual/b.vcss': '$b := 1;\n'
		}
	}
	mut overlay := new_overlay(base)
	mut cached := cached_provider(overlay)
	first_a := cached.sig('/virtual/a.vcss')
	first_b := cached.sig('/virtual/b.vcss')
	overlay.set('/virtual/a.vcss', '$a := 2;\n')
	second_a := cached.sig('/virtual/a.vcss')
	assert second_a.hash != first_a.hash
	cached_b := cached.cache.get('/virtual/b.vcss') or {
		panic('unchanged path must stay in the signature cache')
	}
	assert cached_b.hash == first_b.hash
}

fn test_long_lived_caches_are_bounded() {
	mut modules := new_module_cache()
	for i in 0 .. max_module_cache_entries + 2 {
		modules.put('cache-${i}', &Module{
			key:  'module-${i}'
			path: 'module-${i}'
		})
	}
	assert modules.entries.len == max_module_cache_entries
	mut sigs := new_sig_cache()
	for i in 0 .. max_sig_cache_entries + 2 {
		sigs.put('sig-${i}', missing_sig)
	}
	assert sigs.len() == max_sig_cache_entries
	mut workspace := new_workspace_cache()
	for i in 0 .. max_workspace_cache_entries + 2 {
		workspace.put('workspace-${i}', CachedWorkspaceIndex{})
	}
	assert workspace.indexes.len == max_workspace_cache_entries
	mut indexes := new_index_cache()
	mut files := map[string]string{}
	for i in 0 .. max_index_cache_entries + 2 {
		files['/virtual/f${i}.vcss'] = '$x := ${i};\n'
	}
	prov := &MapProvider{
		files: files
	}
	for i in 0 .. max_index_cache_entries + 2 {
		_ := indexes.load_with('/virtual/f${i}.vcss', prov)
	}
	assert indexes.entries.len == max_index_cache_entries
}

fn test_compiler_invalidate_keeps_overlay_buffer() {
	dir := prov_temp_dir('invalidate-overlay')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'a.vcss')
	os.write_file(path, '$x := red;\n.a { color: $x; }\n') or { panic(err.msg()) }
	mut overlay := new_overlay(new_disk_provider())
	overlay.set(path, '$x := blue;\n.a { color: $x; }\n')
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(overlay) })
	before := comp.compile_file(path) or { panic(err.msg()) }
	comp.invalidate(path)
	after := comp.compile_file(path) or { panic(err.msg()) }
	comp.reset()
	after_reset := comp.compile_file(path) or { panic(err.msg()) }
	assert before.css.contains('blue')
	assert after.css.contains('blue')
	assert after_reset.css.contains('blue')
}

fn test_resolve_module_path_alias() {
	aliases := {
		'tokens': '/tmp/tokens'
	}
	assert resolve_module_path('x.vcss', 'tokens:colors.vcss', virtual: true, aliases: aliases) == '/tmp/tokens/colors.vcss'
	assert resolve_module_path('x.vcss', 'C:/x.vcss', virtual: true, aliases: aliases) == 'C:/x.vcss'
}

fn test_compile_uses_aliases() {
	dir := os.join_path(os.temp_dir(), 'vcss-alias-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'tokens'), os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'tokens', 'colors.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	src := '@use "tokens:colors.vcss" as t;\n.a { color: t.$brand; }\n'
	out := compile(src, 'main.vcss',
		aliases: {
			'tokens': os.join_path(dir, 'tokens')
		}
	)!
	assert out.contains('color: red;')
}

fn test_check_source_uses_aliases() {
	dir := os.join_path(os.temp_dir(), 'vcss-alias-check-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'tokens'), os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'tokens', 'colors.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	src := '@use "tokens:colors.vcss" as t;\n.a { color: t.$brand; }\n'
	res := check_source(src, 'main.vcss',
		aliases: {
			'tokens': os.join_path(dir, 'tokens')
		}
	)
	assert res.errors.len == 0, res.errors[0].msg()
}
