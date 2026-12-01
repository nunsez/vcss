module langserver

fn C._read(fd i32, buf &char, count int) int

fn C._setmode(fd i32, mode int) int

fn init_stdin_binary() {
	C._setmode(0, 0x8000) // _O_BINARY
}

// read_stdin_some reads up to n bytes in one syscall. An empty string means EOF.
fn read_stdin_some(n int) !string {
	mut buf := []u8{len: n}
	got := C._read(0, &char(buf.data), n)
	if got < 0 {
		return error('cannot read stdin')
	}
	if got == 0 {
		return ''
	}
	return buf[..got].bytestr()
}
