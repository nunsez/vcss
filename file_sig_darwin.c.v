module vcss

#include <sys/stat.h>

struct VcssTimespec {
	tv_sec  i64
	tv_nsec i64
}

struct VcssStat {
	st_dev           i32
	st_mode          u16
	st_nlink         u16
	st_ino           u64
	st_uid           u32
	st_gid           u32
	st_rdev          i32
	st_atimespec     VcssTimespec
	st_mtimespec     VcssTimespec
	st_ctimespec     VcssTimespec
	st_birthtimespec VcssTimespec
	st_size          i64
	st_blocks        i64
	st_blksize       i32
	st_flags         u32
	st_gen           u32
	st_lspare        i32
	st_qspare        [2]i64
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
	return '${st.st_mtimespec.tv_sec}.${st.st_mtimespec.tv_nsec}:${st.st_size}:${st.st_ino}'
}
