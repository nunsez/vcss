module vcss

#include <sys/stat.h>

struct VcssStat {
	st_dev        u64
	st_ino        u64
	st_nlink      u64
	st_mode       u32
	st_uid        u32
	st_gid        u32
	st_rdev       u64
	st_size       u64
	st_blksize    u64
	st_blocks     u64
	st_atime      i64
	st_atime_nsec i64
	st_mtime      i64
	st_mtime_nsec i64
	st_ctime      i64
	st_ctime_nsec i64
	unused        [3]i64
}

fn C.stat(path &char, buf voidptr) int

// file_signature returns a cheap change detector for a file.
// It assumes the platform C `struct stat` layout (glibc on Linux).
pub fn file_signature(path string) string {
	mut st := VcssStat{}
	unsafe {
		if C.stat(&char(path.str), &st) != 0 {
			return 'missing'
		}
	}
	return '${st.st_mtime}.${st.st_mtime_nsec}:${st.st_size}:${st.st_ino}'
}
