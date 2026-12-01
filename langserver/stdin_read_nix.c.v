module langserver

fn C.read(fd i32, buf &char, count int) int

fn init_stdin_binary() {}

// read_stdin_some reads up to n bytes in one syscall. An empty string means EOF.
fn read_stdin_some(n int) !string {
	mut buf := []u8{len: n}
	got := C.read(0, &char(buf.data), n)
	if got < 0 {
		return error('cannot read stdin')
	}
	if got == 0 {
		return ''
	}
	return buf[..got].bytestr()
}
