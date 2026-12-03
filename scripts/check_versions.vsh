#!/usr/bin/env -S v run

import os
import v.vmod

@[noreturn]
fn fail(message string) {
	eprintln('version check: ${message}')
	exit(1)
}

fn read(path string) string {
	return os.read_file(path) or {
		fail('cannot read ${path}: ${err.msg()}')
		return ''
	}
}

fn extract_rev(text string) string {
	idx := text.index('rev = "') or { return '' }
	rest := text[idx + 7..]
	end := rest.index('"') or { return '' }
	return rest[..end]
}

fn main() {
	os.chdir(@VMODROOT) or { fail('cannot enter ${@VMODROOT}: ${err.msg()}') }
	manifest := vmod.decode(@VMOD_FILE) or { fail('cannot parse v.mod: ${err.msg()}') }
	version := manifest.version
	if version == '' {
		fail('v.mod has no version')
	}
	checks := [
		'editors/vscode/package.json',
		'editors/zed/extension.toml',
		'editors/zed/Cargo.toml',
		'editors/zed/grammar/tree-sitter.json',
		'packages/vite/package.json',
	]
	for path in checks {
		text := read(path)
		if !text.contains('version = "${version}"') && !text.contains('"version": "${version}"') {
			fail('${path} does not declare version ${version}')
		}
	}
	if !read('version.v').contains("'${version}'") {
		fail('version.v fallback does not match v.mod (${version})')
	}
	zed_rev := extract_rev(read('editors/zed/extension.toml'))
	helix_rev := extract_rev(read('editors/helix/languages.toml'))
	if zed_rev == '' || helix_rev == '' {
		fail('cannot find grammar rev in Zed/Helix manifests')
	}
	if zed_rev != helix_rev {
		fail('grammar rev mismatch: zed=${zed_rev}, helix=${helix_rev}')
	}
	println('version ${version}, grammar rev ${zed_rev}: ok')
}
