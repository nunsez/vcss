module vcsscli

import os
import vcss

fn test_render_output_template() {
	rendered := render_output_template('[dir]/[name]-[hash:6].[ext]', 'app', 'src/ui', 'css',
		'abcdef123456')!
	assert rendered == 'src/ui/app-abcdef.css'
	assert render_output_template('[name].css', 'a', '', 'css', '')! == 'a.css'
	if _ := render_output_template('[bogus]/[name].css', 'a', '', 'css', '') {
		assert false, 'unknown placeholder must fail'
	}
}

fn test_output_path_uses_config_dir() {
	dir := os.join_path(os.temp_dir(), 'vcss-build-plan-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'src'), os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	cfg := vcss.ProjectConfig{
		path:   os.join_path(dir, '.vcss.json5')
		output: vcss.ProjectOutput{
			dir:        'dist'
			file_names: '[dir]/[name].css'
		}
	}
	input := os.join_path(dir, 'src', 'app.vcss')
	assert output_path_for(cfg, input, cfg.output.file_names, '')! == os.join_path(dir, 'dist',
		'src', 'app.css')
	assert output_path_for(cfg, input, '[name]-[hash:8].css', '0123456789abcdef')! == os.join_path(dir,
		'dist', 'app-01234567.css')
}

fn test_build_plan_single_cli_input_is_stdout() {
	opts := Options{
		inputs: ['a.vcss']
	}
	plan := make_build_plan(opts, ['a.vcss'], false)!
	assert plan.stdout
	assert plan.entries.len == 1
	assert plan.entries[0].output == ''
}

fn test_build_plan_detects_collisions() {
	dir := os.join_path(os.temp_dir(), 'vcss-build-collision-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'a'), os.MkdirParams{}) or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, 'b'), os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	cfg := vcss.ProjectConfig{
		path:   os.join_path(dir, '.vcss.json5')
		output: vcss.ProjectOutput{
			dir:        'dist'
			file_names: '[name].css'
		}
	}
	plan := BuildPlan{
		cfg:     cfg
		has_cfg: true
		entries: [
			BuildEntry{
				input:  os.join_path(dir, 'a', 'app.vcss')
				output: os.join_path(dir, 'dist', 'app.css')
			},
			BuildEntry{
				input:  os.join_path(dir, 'b', 'app.vcss')
				output: os.join_path(dir, 'dist', 'app.css')
			},
		]
	}
	if _ := check_build_collisions(&plan) {
		assert false, 'expected a collision'
	}
}
