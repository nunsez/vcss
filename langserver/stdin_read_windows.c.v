module langserver

fn C._read(fd i32, buf &char, count int) int

fn C._setmode(fd i32, mode int) int

fn init_stdin_binary() {
	C._setmode(0, 0x8000) // _O_BINARY
}

fn read_stdin_exact(n int) !string {
	mut out := []u8{cap: n}
	buf_len := if n < 65536 { n } else { 65536 }
	mut buf := []u8{len: buf_len}
	for out.len < n {
		want := if n - out.len < buf.len { n - out.len } else { buf.len }
		got := C._read(0, &char(buf.data), want)
		if got <= 0 {
			return error('unexpected end of stdin')
		}
		out << buf[..got]
	}
	return out.bytestr()
}
