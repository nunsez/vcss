module langserver

fn C._read(fd i32, buf &char, count int) int

fn read_stdin_exact(n int) !string {
	mut out := []u8{cap: n}
	for out.len < n {
		mut b := u8(0)
		got := C._read(0, &char(&b), 1)
		if got <= 0 {
			return error('unexpected end of stdin')
		}
		out << b
	}
	return out.bytestr()
}
