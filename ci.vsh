#!/usr/bin/env -S v run

import os
import x.imp

fn main() {
	os.chdir(@VMODROOT) or {
		eprintln('cannot enter ${@VMODROOT}: ${err}')
		exit(1)
	}
	mut ctx := imp.new()
	ctx.add_flow(
		id:   'versions'
		help: 'check manifest versions and grammar revisions'
		flow: cmd('v', 'run', 'scripts/check_versions.vsh')
	)
	ctx.add_flow(
		id:   'cssdata'
		help: 'check generated CSS data against the pinned mdn-data release'
		flow: cmd('v', 'run', 'scripts/check_cssdata.vsh')
	)
	ctx.add_flow(
		id:   'schemas'
		help: 'check editor schema copies against docs/schema'
		flow: cmd('v', 'run', 'scripts/check_schemas.vsh')
	)
	ctx.add_flow(
		id:   'fmt'
		help: 'fail if anything is unformatted'
		flow: cmd('v', 'fmt', '-verify', '.')
	)
	ctx.add_flow(
		id:   'fmt-vcss'
		help: 'fail if any .vcss source is unformatted'
		flow: vcss_fmt_flow
	)
	ctx.add_flow(
		id:   'vet'
		help: 'vet the whole module, warnings are errors'
		flow: cmd('v', 'vet', '-W', '.', './tests')
	)
	ctx.add_flow(
		id:   'test'
		help: 'run the tests'
		flow: cmd('v', 'test', '.', './tests')
	)
	ctx.add_flow(
		id:   'build-cli'
		help: 'build the CLI with the embedded LSP'
		flow: cmd('v', '-d', 'langserver', 'build', '-prod', '-o', 'vcss', './cmd/cli')
	)
	ctx.add_flow(
		id:   'build-lsp'
		help: 'build the standalone language server'
		flow: cmd('v', '-prod', '-o', 'vcss-lsp', './cmd/lsp')
	)
	ctx.add_flow(
		id:   'build'
		help: 'build the CLI and the standalone LSP'
		pre:  [
			imp.FlowDep{ id: 'build-cli' },
			imp.FlowDep{ id: 'build-lsp' },
		]
		flow: fn (_ imp.Flow) ! {}
	)
	ctx.add_flow(
		id:   'ci'
		help: 'the fast gate: versions, fmt, vet, test'
		pre:  [
			imp.FlowDep{ id: 'versions' },
			imp.FlowDep{ id: 'cssdata' },
			imp.FlowDep{ id: 'schemas' },
			imp.FlowDep{ id: 'fmt' },
			imp.FlowDep{ id: 'fmt-vcss' },
			imp.FlowDep{ id: 'vet' },
			imp.FlowDep{ id: 'test' },
		]
		flow: fn (_ imp.Flow) ! {}
	)
	ctx.add_flow(
		id:   'all'
		help: 'the full gate: versions, fmt, vet, test, build'
		pre:  [
			imp.FlowDep{ id: 'versions' },
			imp.FlowDep{ id: 'cssdata' },
			imp.FlowDep{ id: 'schemas' },
			imp.FlowDep{ id: 'fmt' },
			imp.FlowDep{ id: 'fmt-vcss' },
			imp.FlowDep{ id: 'vet' },
			imp.FlowDep{ id: 'test' },
			imp.FlowDep{ id: 'build' },
		]
		flow: fn (_ imp.Flow) ! {}
	)
	ctx.default(['ci'])
	ctx.flow()
}

fn cmd(args ...string) imp.FlowFn {
	return cmd_seq([args])
}

// vcss_fmt_flow builds the CLI once and runs `fmt --verify` over every .vcss
// source in the repository. Sources use tabs; the formatter enforces that.
fn vcss_fmt_flow(_ imp.Flow) ! {
	bin := os.join_path(os.temp_dir(), 'vcss-ci-fmt-${os.getpid()}')
	defer {
		os.rm(bin) or {}
	}
	imp.system_args(['v', '-o', bin, './cmd/cli'])!
	mut paths := []string{}
	for dir in ['examples', 'tests/golden'] {
		collect_vcss_sources(dir, mut paths)
	}
	paths.sort()
	for path in paths {
		res := os.exec([bin, 'fmt', '--verify', path])
		if res.exit_code != 0 {
			return error('${path} is not formatted')
		}
	}
}

fn collect_vcss_sources(dir string, mut paths []string) {
	for name in os.ls(dir) or { []string{} } {
		path := os.join_path(dir, name)
		if os.is_dir(path) {
			collect_vcss_sources(path, mut paths)
		} else if name.ends_with('.vcss') {
			paths << path
		}
	}
}

fn cmd_seq(commands [][]string) imp.FlowFn {
	return fn [commands] (_ imp.Flow) ! {
		for command in commands {
			imp.system_args(command)!
		}
	}
}
