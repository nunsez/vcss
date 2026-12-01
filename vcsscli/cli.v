module vcsscli

import json2
import os
import rand
import strconv
import time
import vcss

$if langserver ? {
	import langserver
}

const usage = 'usage: vcss [options] <input>'

const help_text = 'vcss — CSS preprocessor (v1)

usage: vcss [options] <input>

arguments:
  <input>              path to a .vcss file, or - for stdin

options:
  -o, --out <path>     write output to <path>; - means stdout (default)
  --root <dir>         restrict @use/@forward to <dir>
  --flatten            output flat CSS with `&` support
  --no-flatten         keep nested CSS (default)
  --check              compile only; exit 1 on error
  --max-warnings <n>   exit 1 when more than <n> warnings; 0 = any warning
  --warnings-as-errors  treat warnings as errors
  --diagnostics=json   write errors and warnings as JSON to stdout (no CSS)
  --lint               enable opt-in lint warnings (never blocks emit)
  --config <path>      read lint config from <path> instead of discovery
  --no-config          disable vcss.config discovery
  --deps               print a Make/Ninja depfile (no CSS is written)
  --deps=json          print the dependency graph as JSON (no CSS is written)
  --debug              print dependency paths to stderr
  --ast                print the emitted CSS component-value tree as JSON
  --watch              recompile when a dependency changes (file input only)
  --source-map         write <out>.map (requires -o <path>)
  --filename <path>    virtual filename for stdin diagnostics/@use base
  -h, --help           show this help
  -V, --version        show version
  --                   end of options; everything after is <input>

subcommands:
  fmt [options] <path> format a .vcss file (stdout by default; -w writes in place)
  tokens [options] <input>  print resolved design tokens as JSON
  lsp                  language server (build with -d langserver)

notes:
  @import is CSS passthrough (it never reads the disk).
  To include a module use @use: a .vcss file is parsed, any other file is
  inserted verbatim.
'

struct CliError {
	code    int
	message string
	usage   string
}

fn (e CliError) msg() string {
	return e.message
}

fn (e CliError) code() int {
	return e.code
}

struct Options {
mut:
	input              string
	has_input          bool
	out                string
	has_out            bool
	root               string
	has_root           bool
	flatten            ?bool
	filename           string
	check              bool
	max_warnings       ?int
	warnings_as_errors bool
	lint               bool
	config_path        string
	no_config          bool
	diagnostics_json   bool
	deps               bool
	deps_json          bool
	debug              bool
	ast                bool
	watch              bool
	source_map         bool
	cache              ?&vcss.ModuleCache
	help               bool
	version            bool
}

fn fail_usage(msg string) ! {
	return CliError{
		code:    2
		message: msg
		usage:   usage
	}
}

fn fail_fmt_usage(msg string) ! {
	return CliError{
		code:    2
		message: msg
		usage:   fmt_help_text
	}
}

fn parse_max_warnings(value string) !int {
	n := strconv.atoi(value) or {
		return CliError{
			code:    2
			message: '--max-warnings requires a non-negative integer'
			usage:   usage
		}
	}
	if n < 0 {
		return CliError{
			code:    2
			message: '--max-warnings requires a non-negative integer'
			usage:   usage
		}
	}
	return n
}

fn parse_diagnostics(value string) !bool {
	if value == 'json' {
		return true
	}
	return CliError{
		code:    2
		message: 'unknown diagnostics format "${value}"; supported: json'
		usage:   usage
	}
}

fn report_error(err IError) int {
	if err is CliError {
		eprintln('vcss: ${err.msg()}')
		if err.code == 2 {
			eprintln(if err.usage != '' { err.usage } else { usage })
		}
		return err.code
	}
	eprintln('vcss: ${err.msg()}')
	return 1
}

fn parse_args(args []string) !Options {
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
					fail_usage('option ${a} requires a value')!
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
					fail_usage('option ${a} requires a value')!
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
			if a == '--flatten' {
				o.flatten = true
				i++
				continue
			}
			if a == '--no-flatten' {
				o.flatten = false
				i++
				continue
			}
			if a == '--check' {
				o.check = true
				i++
				continue
			}
			if a == '--max-warnings' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				o.max_warnings = parse_max_warnings(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--max-warnings=') {
				o.max_warnings = parse_max_warnings(a['--max-warnings='.len..])!
				i++
				continue
			}
			if a == '--warnings-as-errors' {
				o.warnings_as_errors = true
				i++
				continue
			}
			if a == '--lint' {
				o.lint = true
				i++
				continue
			}
			if a == '--config' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				o.config_path = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--config=') {
				o.config_path = a['--config='.len..]
				i++
				continue
			}
			if a == '--no-config' {
				o.no_config = true
				i++
				continue
			}
			if a == '--diagnostics' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				o.diagnostics_json = parse_diagnostics(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--diagnostics=') {
				o.diagnostics_json = parse_diagnostics(a['--diagnostics='.len..])!
				i++
				continue
			}
			if a == '--deps' {
				o.deps = true
				i++
				continue
			}
			if a == '--deps=json' {
				o.deps_json = true
				i++
				continue
			}
			if a == '--debug' {
				o.debug = true
				i++
				continue
			}
			if a == '--ast' {
				o.ast = true
				i++
				continue
			}
			if a == '--watch' {
				o.watch = true
				i++
				continue
			}
			if a == '--source-map' {
				o.source_map = true
				i++
				continue
			}
			if a == '--filename' {
				if i + 1 >= args.len {
					fail_usage('option --filename requires a value')!
				}
				o.filename = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--filename=') {
				o.filename = a['--filename='.len..]
				i++
				continue
			}
			if a.len > 1 && a.starts_with('-') && a != '-' {
				fail_usage('unknown option "${a}"')!
			}
		}
		if o.has_input {
			fail_usage('unexpected extra argument "${a}"')!
		}
		o.input = a
		o.has_input = true
		i++
	}
	if o.config_path != '' && o.no_config {
		fail_usage('--config and --no-config are mutually exclusive')!
	}
	return o
}

fn run_fmt(args []string) !int {
	mut verify := false
	mut write := false
	mut input := ''
	mut virtual_filename := ''
	mut has_input := false
	mut end_flags := false
	mut i := 0
	for i < args.len {
		a := args[i]
		if !end_flags {
			if a == '--' {
				end_flags = true
				i++
				continue
			}
			if a == '--verify' {
				verify = true
				i++
				continue
			}
			if a == '-w' || a == '--write' {
				write = true
				i++
				continue
			}
			if a == '--filename' {
				if i + 1 >= args.len {
					fail_fmt_usage('option --filename requires a value')!
				}
				virtual_filename = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--filename=') {
				virtual_filename = a['--filename='.len..]
				i++
				continue
			}
			if a == '-h' || a == '--help' {
				print(fmt_help_text)
				return 0
			}
			if a.len > 1 && a.starts_with('-') && a != '-' {
				fail_fmt_usage('unknown fmt option "${a}"')!
			}
		}
		if has_input {
			fail_fmt_usage('unexpected extra argument "${a}"')!
		}
		input = a
		has_input = true
		i++
	}
	if !has_input {
		fail_fmt_usage('fmt requires <path> or -')!
	}
	if write && verify {
		fail_fmt_usage('--write and --verify are mutually exclusive')!
	}
	if write && input == '-' {
		fail_fmt_usage('--write requires a file path')!
	}
	if virtual_filename != '' && input != '-' {
		fail_fmt_usage('--filename is only valid with stdin (-)')!
	}
	src := if input == '-' {
		read_stdin() or {
			return report_error(CliError{
				code:    1
				message: err.msg()
			})
		}
	} else {
		read_source_file(input) or {
			return report_error(CliError{
				code:    1
				message: err.msg()
			})
		}
	}
	source_name := if input != '-' {
		input
	} else if virtual_filename != '' {
		virtual_filename
	} else {
		'<stdin>'
	}
	formatted := vcss.format_source(src, source_name, '\t') or {
		eprintln(err.msg())
		return 1
	}
	if verify {
		if formatted != src {
			eprintln('${input} is not formatted')
			return 1
		}
		return 0
	}
	if write {
		write_output(input, formatted)!
		return 0
	}
	print(formatted)
	return 0
}

const fmt_help_text = 'usage: vcss fmt [options] <path>\n\narguments:\n  <path>               path to a .vcss file, or - for stdin\n\noptions:\n  --verify             exit 1 if the file is not formatted\n  -w, --write          write the formatted source back to <path>\n  --filename <path>    virtual filename for stdin diagnostics\n  -h, --help           show this help\n  --                   end of options; everything after is <path>\n\nBy default the formatted source is printed to stdout.\n\nfmt validates syntax and formatting only; use `vcss --check` or a compile\nfor semantic errors.\n'

fn version_string() string {
	return vcss.version()
}

// read_stdin reads stdin in bounded chunks. The CLI must never allocate an
// arbitrarily large buffer before the source-size check runs.
fn read_stdin() !string {
	mut stdin := os.stdin()
	mut buf := []u8{len: 8192}
	mut out := []u8{}
	for {
		n := stdin.read(mut buf) or {
			if err is os.Eof {
				break
			}
			return error('cannot read stdin: ${err.msg()}')
		}
		if n == 0 {
			break
		}
		if out.len + n > vcss.max_source_bytes {
			return error('input is too large (max ${vcss.max_source_bytes} bytes)')
		}
		out << buf[..n]
	}
	return out.bytestr()
}

fn normalized(path string) string {
	if os.exists(path) {
		return os.real_path(path)
	}
	return os.norm_path(os.abs_path(path))
}

fn target_mode(path string) int {
	if os.exists(path) {
		st := os.stat(path) or { return 0o644 }
		mode := int(st.mode) & 0o777
		if mode != 0 {
			return mode
		}
	}
	return 0o644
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
	mode := target_mode(path)
	os.chmod(tmp, mode) or {
		os.rm(tmp) or {}
		return error('cannot set permissions on "${tmp}": ${err.msg()}')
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

// run executes the vcss CLI with args (including argv[0]) and returns the exit code.
pub fn run(args []string) int {
	return run_inner(args) or { return report_error(err) }
}

fn run_inner(args []string) !int {
	argv := if args.len > 0 { args[1..] } else { []string{} }
	if argv.len > 0 && argv[0] == 'lsp' {
		$if langserver ? {
			langserver.run(version_string())
			return 0
		} $else {
			fail_usage('lsp support is not compiled in; rebuild with -d langserver')!
		}
	}
	if argv.len > 0 && argv[0] == 'fmt' {
		return run_fmt(argv[1..])!
	}
	if argv.len > 0 && argv[0] == 'tokens' {
		return run_tokens(argv[1..])!
	}
	opts := parse_args(argv)!
	if opts.help {
		print(help_text)
		return 0
	}
	if opts.version {
		println(version_string())
		return 0
	}
	if !opts.has_input {
		fail_usage('missing <input>')!
	}
	if opts.filename != '' && opts.input != '-' {
		fail_usage('--filename is only valid with stdin (-)')!
	}
	if opts.input != '-'
		&& os.file_ext(opts.input).to_lower() != '.vcss' {
		fail_usage('input must be a .vcss file (or - for stdin); .css files are included via @use, not compiled')!
	}
	if opts.has_out && opts.out == '' {
		fail_usage('option -o requires a non-empty path')!
	}
	if opts.source_map && !opts.check && !opts.deps && !opts.deps_json
		&& (!opts.has_out || opts.out == '-') {
		fail_usage('--source-map requires -o <path>')!
	}
	if opts.diagnostics_json {
		if opts.has_out {
			fail_usage('--diagnostics=json writes to stdout; -o is not supported')!
		}
		if opts.watch {
			fail_usage('--diagnostics=json cannot be combined with --watch')!
		}
		if opts.deps || opts.deps_json {
			fail_usage('--diagnostics=json cannot be combined with --deps')!
		}
		if opts.source_map {
			fail_usage('--diagnostics=json cannot be combined with --source-map')!
		}
	}
	if opts.has_root && opts.root == '' {
		fail_usage('option --root requires a non-empty path')!
	}
	if opts.has_out && opts.out != '-' && opts.input != '-' {
		if normalized(opts.out) == normalized(opts.input) {
			fail_usage('-o must not be the same file as <input>')!
		}
	}
	if opts.watch && opts.input == '-' {
		fail_usage('--watch requires a file input')!
	}
	if opts.watch && (opts.deps || opts.deps_json) {
		fail_usage('--watch cannot be combined with --deps')!
	}
	if opts.diagnostics_json {
		return run_diagnostics(opts)
	}
	if opts.ast {
		if opts.has_out {
			fail_usage('--ast writes to stdout; -o is not supported')!
		}
		if opts.source_map {
			fail_usage('--ast cannot be combined with --source-map')!
		}
		if opts.watch {
			fail_usage('--ast cannot be combined with --watch')!
		}
		if opts.check {
			fail_usage('--ast cannot be combined with --check')!
		}
		if opts.deps || opts.deps_json {
			fail_usage('--ast cannot be combined with --deps')!
		}
		return run_ast(opts)
	}
	if opts.watch {
		mut watch_opts := opts
		watch_opts.cache = vcss.new_module_cache()
		run_watch(watch_opts)
		return 0
	}
	if (opts.deps || opts.deps_json) && !opts.check {
		run_deps(opts)!
		return 0
	}
	if opts.deps || opts.deps_json {
		run_deps(opts)!
		mut check_opts := opts
		check_opts.deps = false
		check_opts.deps_json = false
		// run_deps already printed the debug dependency list.
		check_opts.debug = false
		run_once(check_opts)!
		return 0
	}
	run_once(opts)!
	return 0
}

fn read_source_file(path string) !string {
	st := os.stat(path) or { return error('cannot read "${path}": ${err.msg()}') }
	if st.size > vcss.max_source_bytes {
		return error('input is too large (max ${vcss.max_source_bytes} bytes): ${path}')
	}
	return os.read_file(path) or { return error('cannot read "${path}": ${err.msg()}') }
}

fn input_source(opts Options) !(string, string) {
	source := if opts.input == '-' {
		read_stdin() or {
			return error(err.msg())
		}
	} else {
		read_source_file(opts.input) or {
			return error(err.msg())
		}
	}
	filename := if opts.input == '-' && opts.filename != '' {
		opts.filename
	} else if opts.input == '-' {
		'<stdin>'
	} else {
		opts.input
	}
	return source, filename
}

fn lint_passes_for(opts Options, filename string) ![]string {
	if !opts.lint || opts.no_config {
		return []
	}
	mut path := opts.config_path
	if path == '' {
		start := if filename == '' || filename == '<stdin>' {
			os.getwd()
		} else {
			os.dir(os.abs_path(filename))
		}
		if found := vcss.find_config(start, opts.root) {
			path = found
		}
	}
	if path == '' {
		return []
	}
	cfg := vcss.load_config(path)!
	passes := cfg.lint.resolve(vcss.default_lint_pass_names())
	// An explicit config that disables every pass must not fall back to the
	// default set: `lint_passes: []` already means "default" in the API.
	return if passes.len == 0 { ['none'] } else { passes }
}

fn compile_input(opts Options) !vcss.CompileResult {
	source, filename := input_source(opts)!
	passes := lint_passes_for(opts, filename)!
	return vcss.compile_result(source, filename,
		root:            opts.root
		flatten:         opts.flatten or { false }
		source_map:      opts.source_map
		source_map_file: if opts.has_out && opts.out != '-' { os.base(opts.out) } else { '' }
		source_map_base: if opts.has_out && opts.out != '-' {
			os.abs_path(os.dir(opts.out))
		} else {
			''
		}
		cache:           opts.cache
		lint:            opts.lint
		lint_passes:     passes
	)
}

fn dep_escape(path string) string {
	mut out := path.replace('\\', '\\\\')
	out = out.replace('$', '$$')
	out = out.replace('#', '\\#')
	out = out.replace(' ', '\\ ')
	return out
}

fn depfile(out string, deps []string) string {
	mut parts := []string{}
	for dep in deps {
		parts << dep_escape(dep)
	}
	target := if out != '' && out != '-' { dep_escape(out) } else { '-' }
	return '${target}: ${parts.join(' ')}'
}

fn run_deps(opts Options) ! {
	if opts.root != '' && !os.is_dir(opts.root) {
		return error('--root is not a directory: ${opts.root}')
	}
	source, filename := input_source(opts)!
	deps := vcss.collect_dependencies(source, filename, root: opts.root)
	if opts.debug {
		for dep in deps {
			eprintln('dep: ${dep}')
		}
	}
	if opts.deps_json {
		println(json2.encode(deps, escape_unicode: true, time_as_unix: true))
	} else {
		println(depfile(if opts.has_out { opts.out } else { '' }, deps))
	}
}

fn emit_result(opts Options, result vcss.CompileResult) ! {
	warning_count := result.warnings.len
	for warning in result.warnings {
		eprintln(if opts.warnings_as_errors { warning.error_msg() } else { warning.msg() })
	}
	if opts.warnings_as_errors && warning_count > 0 {
		return error('warnings treated as errors (${warning_count})')
	}
	if max := opts.max_warnings {
		if warning_count > max {
			return error('too many warnings: ${warning_count} (max ${max})')
		}
	}
	if opts.has_out && opts.out != '-' {
		out_norm := normalized(opts.out)
		for dep in result.deps {
			if out_norm == normalized(dep) {
				fail_usage('-o must not overwrite a dependency: ${dep}')!
			}
		}
	}
	if opts.debug {
		for dep in result.deps {
			eprintln('dep: ${dep}')
		}
	}
	if opts.deps || opts.deps_json {
		if opts.deps_json {
			println(json2.encode(result.deps, escape_unicode: true, time_as_unix: true))
		} else {
			println(depfile(if opts.has_out { opts.out } else { '' }, result.deps))
		}
		return
	}
	if opts.check {
		return
	}
	if opts.has_out && opts.out != '-' {
		if opts.source_map {
			map_path := opts.out + '.map'
			mut map_backup := ''
			if os.exists(map_path) {
				map_backup = '${map_path}.vcss-bak-${rand.ulid()}'
				os.rename(map_path, map_backup) or {
					return error('cannot replace "${map_path}": ${err.msg()}')
				}
			}
			write_output(map_path, result.source_map) or {
				if map_backup != '' {
					os.rename(map_backup, map_path) or {}
				}
				return err
			}
			css := result.css + '/*# sourceMappingURL=${os.base(map_path)} */\n'
			write_output(opts.out, css) or {
				os.rm(map_path) or {}
				if map_backup != '' {
					os.rename(map_backup, map_path) or {}
				}
				return err
			}
			if map_backup != '' {
				os.rm(map_backup) or {}
			}
		} else {
			write_output(opts.out, result.css)!
		}
	} else {
		print(result.css)
	}
}

fn diagnostics_input_name(opts Options) string {
	if opts.input == '-' {
		return if opts.filename != '' { opts.filename } else { '<stdin>' }
	}
	return opts.input
}

fn run_diagnostics(opts Options) int {
	source, filename := input_source(opts) or {
		report := diagnostics_report_io(diagnostics_input_name(opts), err.msg())
		println(json2.encode(report, escape_unicode: true, time_as_unix: true))
		return 1
	}
	passes := lint_passes_for(opts, filename) or {
		report := diagnostics_report_io(diagnostics_input_name(opts), err.msg())
		println(json2.encode(report, escape_unicode: true, time_as_unix: true))
		return 1
	}
	result := vcss.check_source(source, filename,
		root:        opts.root
		flatten:     opts.flatten or { false }
		lint:        opts.lint
		lint_passes: passes
	)
	report := diagnostics_report(result, opts.warnings_as_errors)
	println(json2.encode(report, escape_unicode: true, time_as_unix: true))
	if report.error_count > 0 {
		return 1
	}
	if opts.warnings_as_errors && report.warning_count > 0 {
		return 1
	}
	if max := opts.max_warnings {
		if report.warning_count > max {
			return 1
		}
	}
	return 0
}

fn run_once(opts Options) ! {
	result := compile_input(opts)!
	emit_result(opts, result)!
}

// run_ast parses the emitted CSS into the component-value tree and prints the
// tree as JSON. It is a debugging aid for the CSS layer.
fn run_ast(opts Options) !int {
	result := compile_input(opts)!
	for warning in result.warnings {
		eprintln(warning.msg())
	}
	parsed := vcss.parse_css(result.css)
	for e in parsed.errors {
		eprintln('vcss: CSS parse error at byte ${e.start}: ${e.msg}')
	}
	println(vcss.css_tree_json(parsed.tree))
	return if parsed.errors.len > 0 { 1 } else { 0 }
}

struct JsonDesignToken {
	name   string
	type_  string @[json: 'type']
	value  string
	source string
}

struct JsonTokensReport {
	version int
	tokens  []JsonDesignToken
}

// run_tokens resolves top-level variables and prints a deterministic token
// report. It is a separate subcommand so the normal compile path stays
// unaffected.
fn run_tokens(args []string) !int {
	mut format := 'json'
	mut input := ''
	mut has_input := false
	mut out := ''
	mut has_out := false
	mut root := ''
	mut filename := ''
	mut end_flags := false
	mut i := 0
	for i < args.len {
		a := args[i]
		if !end_flags {
			if a == '--' {
				end_flags = true
				i++
				continue
			}
			if a == '--format' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				format = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--format=') {
				format = a['--format='.len..]
				i++
				continue
			}
			if a == '-o' || a == '--out' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				out = args[i + 1]
				has_out = true
				i += 2
				continue
			}
			if a.starts_with('--out=') {
				out = a['--out='.len..]
				has_out = true
				i++
				continue
			}
			if a == '--root' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				root = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--root=') {
				root = a['--root='.len..]
				i++
				continue
			}
			if a == '--filename' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				filename = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--filename=') {
				filename = a['--filename='.len..]
				i++
				continue
			}
			if a.len > 1 && a.starts_with('-') && a != '-' {
				fail_usage('unknown option "${a}"')!
			}
		}
		if has_input {
			fail_usage('unexpected extra argument "${a}"')!
		}
		input = a
		has_input = true
		i++
	}
	if !has_input {
		fail_usage('missing <input>')!
	}
	if format != 'json' {
		fail_usage('unknown tokens format "${format}"; supported: json')!
	}
	if filename != '' && input != '-' {
		fail_usage('--filename is only valid with stdin (-)')!
	}
	mut opts := Options{}
	opts.input = input
	opts.filename = filename
	source, name := input_source(opts)!
	result := vcss.compile_result(source, name, root: root, tokens: true)!
	for warning in result.warnings {
		eprintln(warning.msg())
	}
	mut items := []JsonDesignToken{cap: result.tokens.len}
	for token in result.tokens {
		items << JsonDesignToken{
			name:   token.name
			type_:  token.type_
			value:  token.value
			source: token.source
		}
	}
	text := json2.encode(JsonTokensReport{
		version: 1
		tokens:  items
	}, escape_unicode: true, time_as_unix: true)
	if has_out && out != '-' {
		write_output(out, text + '\n')!
	} else {
		println(text)
	}
	return 0
}

fn source_metadata_changed(path string, sig vcss.SourceSig) bool {
	st := os.stat(path) or { return !sig.is_missing() }
	if sig.is_missing() {
		return true
	}
	return st.mtime != sig.mtime || st.size != sig.size
}

fn wait_for_change(paths []string, last map[string]vcss.SourceSig) {
	mut interval_ms := 50
	mut idle_ms := 0
	mut polls := 0
	for {
		time.sleep(interval_ms * time.millisecond)
		polls++
		for path in paths {
			previous := last[path] or { vcss.missing_sig }
			// Stat is cheap; only re-hash when metadata changed. A periodic
			// full hash catches same-size/same-mtime edits on coarse
			// filesystems without hashing every file on every poll.
			if source_metadata_changed(path, previous) || polls % 20 == 0 {
				if vcss.file_signature(path) != previous {
					return
				}
			}
		}
		idle_ms += interval_ms
		if idle_ms >= 1000 {
			interval_ms = 200
		}
	}
}

fn collect_watch_paths(opts Options) []string {
	src := read_source_file(opts.input) or { return [opts.input] }
	paths := vcss.collect_dependencies(src, opts.input, root: opts.root)
	if paths.len == 0 {
		return [opts.input]
	}
	return paths
}

fn run_watch(opts Options) {
	mut paths := [opts.input]
	for {
		result := compile_input(opts) or {
			_ := report_error(err)
			if opts.input != '-' {
				paths = collect_watch_paths(opts)
			}
			mut last := map[string]vcss.SourceSig{}
			for path in paths {
				last[path] = vcss.file_signature(path)
			}
			wait_for_change(paths, last)
			continue
		}
		emit_result(opts, result) or { eprintln(err.msg()) }
		paths = result.deps
		if paths.len == 0 {
			paths = [opts.input]
		}
		mut last := map[string]vcss.SourceSig{}
		for path in paths {
			last[path] = vcss.file_signature(path)
		}
		wait_for_change(paths, last)
	}
}
