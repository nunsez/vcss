#!/usr/bin/env -S v run

// check_cssdata verifies that cssdata/data.v is the committed artifact for the
// pinned mdn-data release. Regenerate data.v and data.sha256 together when the
// pin changes.

import crypto.sha256
import os

const mdn_version = '2.38.1'

@[noreturn]
fn fail(message string) {
	eprintln('cssdata check: ${message}')
	exit(1)
}

fn main() {
	os.chdir(@VMODROOT) or { fail('cannot enter ${@VMODROOT}: ${err.msg()}') }
	data := os.read_file('cssdata/data.v') or {
		fail('cannot read cssdata/data.v: ${err.msg()}')
		return
	}
	if !data.contains('mdn-data ${mdn_version}') {
		fail('cssdata/data.v does not declare mdn-data ${mdn_version}')
	}
	expected := os.read_file('cssdata/data.sha256') or {
		fail('cannot read cssdata/data.sha256: ${err.msg()}')
		return
	}
	actual := sha256.hexhash(data)
	if actual != expected.trim_space() {
		fail('cssdata/data.v checksum mismatch; regenerate it and data.sha256')
	}
	println('cssdata mdn-data ${mdn_version}: ok')
}
