module main

import os
import rand
import v.vmod
import vcss

const usage = 'usage: vcss [options] <input>'

const help_text = 'vcss — CSS preprocessor (v1)

usage: vcss [options] <input>

arguments:
  <input>              path to a .vcss file, or - for stdin

options:
  -o, --out <path>     write output to <path>; - means stdout (default)
  --root <dir>         restrict @load to <dir>
  --no-io              disable @load entirely
  -h, --help           show this help
  -V, --version        show version
  --                   end of options; everything after is <input>

notes:
  @import is CSS passthrough (it never reads the disk).
  To include a file use @load: a .vcss file is parsed, any other file is
  inserted verbatim.
'

struct Options {
mut:
	input     string
	has_input bool
	out       string
	has_out   bool
	root      string
	has_root  bool
	no_io     bool
	help      bool
	version   bool
}

@[noreturn]
fn fail_usage(msg string) {
	eprintln('vcss: ${msg}')
	eprintln(usage)
	exit(2)
}

@[noreturn]
fn fail_io(msg string) {
	eprintln('vcss: ${msg}')
	exit(1)
}

fn parse_args(args []string) Options {
	mut o := Options{}
	mut i := 0
	mut end_flags := false
	for i < args.len {
		a := args[i]
		if !end_flags {
			if a == '--' {
				end_flags = true
				i++
				continue
			}
			if a == '-h' || a == '--help' {
				o.help = true
				i++
				continue
			}
			if a == '-V' || a == '--version' {
				o.version = true
				i++
				continue
			}
			if a == '-o' || a == '--out' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')
				}
				o.out = args[i + 1]
				o.has_out = true
				i += 2
				continue
			}
			if a.starts_with('--out=') {
				o.out = a['--out='.len..]
				o.has_out = true
				i++
				continue
			}
			if a.starts_with('-o') && a.len > 2 {
				o.out = a[2..]
				o.has_out = true
				i++
				continue
			}
			if a == '--root' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')
				}
				o.root = args[i + 1]
				o.has_root = true
				i += 2
				continue
			}
			if a.starts_with('--root=') {
				o.root = a['--root='.len..]
				o.has_root = true
				i++
				continue
			}
			if a == '--no-io' {
				o.no_io = true
				i++
				continue
			}
			if a.len > 1 && a.starts_with('-') && a != '-' {
				fail_usage('unknown option "${a}"')
			}
		}
		if o.has_input {
			fail_usage('unexpected extra argument "${a}"')
		}
		o.input = a
		o.has_input = true
		i++
	}
	return o
}

fn version_string() string {
	m := vmod.decode(@VMOD_FILE) or { vmod.Manifest{} }
	if m.version == '' {
		return '0.1.0'
	}
	return m.version
}

fn read_stdin() string {
	return os.get_raw_stdin().bytestr()
}

fn normalized(path string) string {
	if os.exists(path) {
		return os.real_path(path)
	}
	return os.norm_path(os.abs_path(path))
}

fn write_output(path string, content string) ! {
	if os.is_dir(path) {
		return error('output path is a directory: ${path}')
	}
	dir := os.dir(path)
	os.mkdir_all(dir, os.MkdirParams{}) or {
		return error('cannot create directory "${dir}": ${err.msg()}')
	}
	// Random suffix makes the temp path unpredictable. The destination is
	// never removed until the replacement file is ready.
	tmp := '${path}.vcss-tmp-${rand.ulid()}'
	write_new_file(tmp, content) or {
		os.rm(tmp) or {}
		return error('cannot write "${tmp}": ${err.msg()}')
	}
	os.rename(tmp, path) or {
		// Windows fallback: rename does not replace an existing file.
		if !os.exists(path) {
			os.rm(tmp) or {}
			return error('cannot write "${path}": ${err.msg()}')
		}
		backup := '${path}.vcss-bak-${rand.ulid()}'
		os.rename(path, backup) or {
			os.rm(tmp) or {}
			return error('cannot write "${path}": ${err.msg()}')
		}
		os.rename(tmp, path) or {
			os.rename(backup, path) or {}
			os.rm(tmp) or {}
			return error('cannot write "${path}": ${err.msg()}')
		}
		os.rm(backup) or {}
	}
	sync_dir(dir)
}

fn main() {
	opts := parse_args(os.args[1..])
	if opts.help {
		print(help_text)
		exit(0)
	}
	if opts.version {
		println(version_string())
		exit(0)
	}
	if !opts.has_input {
		fail_usage('missing <input>')
	}
	if opts.input != '-'
		&& os.file_ext(opts.input).to_lower() != '.vcss' {
		fail_usage('input must be a .vcss file (or - for stdin); .css files are inserted via @load, not compiled')
	}
	if opts.has_out && opts.out == '' {
		fail_usage('option -o requires a non-empty path')
	}
	if opts.has_root && opts.root == '' {
		fail_usage('option --root requires a non-empty path')
	}
	if opts.has_out && opts.out != '-' && opts.input != '-' {
		if normalized(opts.out) == normalized(opts.input) {
			fail_usage('-o must not be the same file as <input>')
		}
	}
	mut source := ''
	if opts.input == '-' {
		source = read_stdin()
	} else {
		source = os.read_file(opts.input) or {
			fail_io('cannot read "${opts.input}": ${err.msg()}')
		}
	}
	filename := if opts.input == '-' { '<stdin>' } else { opts.input }
	css := vcss.compile_with_options(source, filename, vcss.CompileOptions{
		root:  opts.root
		no_io: opts.no_io
	}) or {
		eprintln(err.msg())
		exit(1)
	}
	if opts.has_out && opts.out != '-' {
		write_output(opts.out, css) or { fail_io(err.msg()) }
	} else {
		print(css)
	}
	exit(0)
}
