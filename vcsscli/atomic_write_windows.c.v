module vcsscli

import os

const win_o_wronly = 0x0001
const win_o_creat = 0x0100
const win_o_excl = 0x0400
const win_o_binary = 0x8000

fn C._open(path &char, flags i32, mode ...int) i32
fn C._write(fd i32, buf &char, count int) int
fn C._close(fd i32) int
fn C._commit(fd i32) int

// write_new_file creates path exclusively (_O_EXCL) and commits it to disk.
fn write_new_file(path string, content string) ! {
	p := path.replace('/', '\\')
	fd := C._open(&char(p.str), win_o_wronly | win_o_creat | win_o_excl | win_o_binary,
		0o600)
	if fd < 0 {
		return error(os.last_error().msg())
	}
	defer {
		C._close(fd)
	}
	mut remaining := content
	for remaining.len > 0 {
		n := C._write(fd, &char(remaining.str), remaining.len)
		if n <= 0 {
			return error(os.last_error().msg())
		}
		remaining = remaining[n..]
	}
	if C._commit(fd) != 0 {
		return error(os.last_error().msg())
	}
}

fn sync_dir(_ string) {
	// Windows has no portable directory fsync; _commit above covers the file.
}
