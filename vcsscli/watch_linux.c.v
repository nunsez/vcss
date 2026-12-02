module vcsscli

import os

#flag -D_GNU_SOURCE
#include <sys/inotify.h>
#include <unistd.h>
#include <errno.h>

const in_modify = u32(0x00000002)
const in_attrib = u32(0x00000004)
const in_close_write = u32(0x00000008)
const in_moved_from = u32(0x00000040)
const in_moved_to = u32(0x00000080)
const in_create = u32(0x00000100)
const in_delete = u32(0x00000200)
const in_delete_self = u32(0x00000400)
const in_move_self = u32(0x00000800)
const in_q_overflow = u32(0x00004000)
const in_ignored = u32(0x00008000)
const in_cloexec = u32(0x00080000)

const inotify_mask = in_modify | in_attrib | in_close_write | in_moved_from | in_moved_to |
	in_create | in_delete | in_delete_self | in_move_self | in_ignored

fn C.inotify_init1(flags u32) int
fn C.inotify_add_watch(fd int, pathname &char, mask u32) int
fn C.read(fd int, buf voidptr, count int) int
fn C.close(fd int) int

struct NativeWatch {
mut:
	fd   int
	dirs map[int]string
}

fn native_watch_available() bool {
	return true
}

fn new_native_watch(paths []string) !NativeWatch {
	dirs := watch_parent_dirs(paths)
	if dirs.len == 0 {
		return error('no directories to watch')
	}
	fd := C.inotify_init1(in_cloexec)
	if fd < 0 {
		return error('inotify_init1: ${os.last_error().msg()}')
	}
	mut watcher := NativeWatch{
		fd:   fd
		dirs: map[int]string{}
	}
	for dir in dirs {
		wd := C.inotify_add_watch(fd, &char(dir.str), inotify_mask)
		if wd < 0 {
			C.close(fd)
			return error('inotify_add_watch "${dir}": ${os.last_error().msg()}')
		}
		watcher.dirs[wd] = dir
	}
	return watcher
}

fn watch_le_u32(bytes []u8, off int) u32 {
	return u32(bytes[off]) | (u32(bytes[off + 1]) << 8) | (u32(bytes[off + 2]) << 16) |
		(u32(bytes[off + 3]) << 24)
}

fn (mut w NativeWatch) wait() ![]string {
	mut buf := []u8{len: 64 * 1024}
	for {
		n := C.read(w.fd, &char(buf.data), buf.len)
		if n < 0 {
			return error('inotify read: ${os.last_error().msg()}')
		}
		if n == 0 {
			return []string{}
		}
		total := int(n)
		mut events := []string{}
		mut off := 0
		for off + 16 <= total {
			wd := int(watch_le_u32(buf, off))
			mask := watch_le_u32(buf, off + 4)
			name_len := int(watch_le_u32(buf, off + 12))
			if name_len < 0 || off + 16 + name_len > total {
				break
			}
			if mask & in_q_overflow != 0 {
				events << ''
			} else if dir := w.dirs[wd] {
				name := buf[off + 16..off + 16 + name_len].bytestr().trim_right('\x00')
				events << if name == '' { dir } else { os.join_path(dir, name) }
			}
			off += 16 + name_len
		}
		if events.len > 0 {
			return events
		}
	}
	return []string{}
}

fn (mut w NativeWatch) close() {
	if w.fd >= 0 {
		C.close(w.fd)
		w.fd = -1
	}
}
