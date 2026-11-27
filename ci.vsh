#!/usr/bin/env -S v run

import os
import x.imp

// const exe = $if windows { '.exe' } $else { '' }

fn main() {
	os.chdir(@VMODROOT) or {
		eprintln('cannot enter ${@VMODROOT}: ${err}')
		exit(1)
	}
	// vcss_cli := os.join_path('bin', 'vcss{exe}')
	mut ctx := imp.new()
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
		id:   'ci'
		help: 'the fast gate: fmt, vet, test'
		pre:  [
			imp.FlowDep{ id: 'fmt' },
			imp.FlowDep{ id: 'vet' },
			imp.FlowDep{ id: 'test' },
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
