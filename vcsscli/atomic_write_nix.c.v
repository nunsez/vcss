module vcsscli

import os

fn C.open(path &char, flags i32, mode ...int) i32
fn C.write(fd i32, buf &char, count int) int
fn C.close(fd i32) int
fn C.fsync(fd i32) int
fn C.umask(mask u32) u32

// process_umask reads the current umask. The CLI is single-threaded while it
// writes output, so the temporary zero mask cannot race another writer.
fn process_umask() u32 {
	old := C.umask(0)
	C.umask(old)
	return old
}

// write_new_file creates path exclusively (O_EXCL) and fsyncs it.
fn write_new_file(path string, content string) ! {
	fd := C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		return error(os.last_error().msg())
	}
	defer {
		C.close(fd)
	}
	mut remaining := content
	for remaining.len > 0 {
		n := C.write(fd, &char(remaining.str), remaining.len)
		if n <= 0 {
			return error(os.last_error().msg())
		}
		remaining = remaining[n..]
	}
	if C.fsync(fd) != 0 {
		return error(os.last_error().msg())
	}
}

// sync_dir is best-effort: some filesystems reject fsync on directories.
fn sync_dir(dir string) {
	fd := C.open(&char(dir.str), C.O_RDONLY | C.O_CLOEXEC, 0)
	if fd < 0 {
		return
	}
	C.fsync(fd)
	C.close(fd)
}
