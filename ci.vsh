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
		id:   'fmt'
		help: 'fail if anything is unformatted'
		flow: cmd('v', 'fmt', '-verify', '.')
	)
	ctx.add_flow(
		id:   'vet'
		help: 'vet the whole module, warnings are errors'
		flow: cmd('v', 'vet', '-W', '.')
	)
	ctx.add_flow(
		id:   'test'
		help: 'run the tests'
		flow: cmd('v', 'test', '.')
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
			imp.FlowDep{ id: 'fmt' },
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
			imp.FlowDep{ id: 'fmt' },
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

fn cmd_seq(commands [][]string) imp.FlowFn {
	return fn [commands] (_ imp.Flow) ! {
		for command in commands {
			imp.system_args(command)!
		}
	}
}
