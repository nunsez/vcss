module vcss

fn limit_error(err IError) CompileError {
	if err is CompileErrors {
		assert err.errors.len > 0
		return err.errors[0]
	}
	assert false, 'expected CompileErrors, got ${err.msg()}'
	return CompileError{}
}

fn test_compile_options_default_limits_still_work() {
	css := compile('.a { color: red; }\n', 'app.vcss', CompileOptions{})!
	assert css.contains('color: red;')
}

fn test_compile_options_step_limit() {
	compile('.a { color: red; }\n.b { color: blue; }\n', 'app.vcss', CompileOptions{
		max_eval_steps: 1
	}) or {
		e := limit_error(err)
		assert e.category == .limit
		assert e.message.contains('evaluation step limit')
		return
	}
	assert false, 'expected an evaluation step limit error'
}

fn test_compile_options_output_limit() {
	compile('.a { color: red; }\n', 'app.vcss', CompileOptions{
		max_output_bytes: 4
	}) or {
		e := limit_error(err)
		assert e.category == .limit
		assert e.message.contains('output is too large')
		return
	}
	assert false, 'expected an output limit error'
}

fn test_compile_options_loaded_bytes_limit() {
	mut overlay := new_overlay(EmptyProvider{})
	overlay.set('theme.vcss', '$brand := red;\n')
	compile('@use "theme.vcss";\n', 'app.vcss', CompileOptions{
		fs:               SourceProvider(overlay)
		max_loaded_bytes: 4
	}) or {
		e := limit_error(err)
		assert e.category == .limit
		assert e.message.contains('total module size')
		return
	}
	assert false, 'expected a loaded-bytes limit error'
}

fn test_compile_options_module_depth_limit() {
	mut overlay := new_overlay(EmptyProvider{})
	overlay.set('a.vcss', '@use "b.vcss";\n')
	overlay.set('b.vcss', '$brand := red;\n')
	compile('@use "a.vcss";\n', 'app.vcss', CompileOptions{
		fs:               SourceProvider(overlay)
		max_module_depth: 1
	}) or {
		e := limit_error(err)
		assert e.category == .limit
		assert e.message.contains('module nesting')
		return
	}
	assert false, 'expected a module-depth limit error'
}

fn test_compile_options_timeout() {
	src := '.a { color: red; }\n'.repeat(50_000)
	compile(src, 'app.vcss', CompileOptions{
		timeout_ms:     1
		max_eval_steps: 10_000_000
	}) or {
		e := limit_error(err)
		assert e.category == .limit
		assert e.message.contains('timed out')
		return
	}
	assert false, 'expected a timeout error'
}

fn test_collect_dependencies_limit() {
	mut overlay := new_overlay(EmptyProvider{})
	overlay.set('a.vcss', '@use "b.vcss";\n')
	overlay.set('b.vcss', '$brand := red;\n')
	graph := collect_dependency_graph('@use "a.vcss";\n', '', CompileOptions{
		fs:                   SourceProvider(overlay)
		max_dependency_files: 1
	})
	assert graph.paths.len == 1
	assert graph.truncated
}
