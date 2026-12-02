module vcsscli

import os

#flag -framework CoreServices
#flag -framework CoreFoundation
#include "@VMODROOT/vcsscli/watch_macos.c"

fn C.vcss_watch_create(dirs &char, err &char, errlen int) voidptr
fn C.vcss_watch_wait(handle voidptr, buf &char, buflen int) int
fn C.vcss_watch_free(handle voidptr)

struct NativeWatch {
mut:
	handle voidptr
}

fn native_watch_available() bool {
	return true
}

fn new_native_watch(paths []string) !NativeWatch {
	dirs := watch_parent_dirs(paths)
	if dirs.len == 0 {
		return error('no directories to watch')
	}
	for dir in dirs {
		if !os.is_dir(dir) {
			return error('cannot watch missing directory "${dir}"')
		}
	}
	mut err := []u8{len: 512}
	handle := C.vcss_watch_create(&char(dirs.join('\n').str), &char(err.data), err.len)
	if isnil(handle) {
		message := err.bytestr().trim_right('\x00')
		return error(if message == '' { 'FSEvents failed' } else { message })
	}
	return NativeWatch{
		handle: handle
	}
}

fn (mut w NativeWatch) wait() ![]string {
	mut buf := []u8{len: 64 * 1024}
	n := C.vcss_watch_wait(w.handle, &char(buf.data), buf.len)
	if n < 0 {
		return error('FSEvents read failed')
	}
	if n == 0 {
		return []string{}
	}
	text := buf[..n].bytestr()
	mut events := []string{}
	for line in text.split_into_lines() {
		if line != '' {
			events << line
		}
	}
	return events
}

fn (mut w NativeWatch) close() {
	if !isnil(w.handle) {
		C.vcss_watch_free(w.handle)
		w.handle = unsafe { nil }
	}
}
