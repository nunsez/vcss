#!/usr/bin/env -S v run

import os

const canonical_dir = 'docs/schema'
const editor_dir = 'editors/vscode/schema'

fn main() {
	os.chdir(@VMODROOT) or { panic(err) }
	write := os.args.contains('--write')
	names := os.ls(editor_dir) or { panic(err) }
	mut failed := false
	for name in names {
		if !name.ends_with('.schema.json') {
			continue
		}
		src := os.join_path(canonical_dir, name)
		dst := os.join_path(editor_dir, name)
		if !os.is_file(src) {
			eprintln('${dst} has no canonical copy in ${canonical_dir}')
			failed = true
			continue
		}
		canonical := os.read_file(src) or { panic(err) }
		if write {
			os.write_file(dst, canonical) or { panic(err) }
			println('updated ${dst}')
			continue
		}
		copied := os.read_file(dst) or { panic(err) }
		if copied != canonical {
			eprintln('${dst} is out of sync with ${src}; run v run scripts/check_schemas.vsh --write')
			failed = true
		}
	}
	if failed {
		exit(1)
	}
	println('schemas: ok')
}
