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
  --config <path>      use an explicit vcss.jsonc
  --check              compile only; exit 1 on error
  --max-warnings <n>   exit 1 when more than <n> warnings; 0 = any warning
  --warnings-as-errors  treat warnings as errors
  --diagnostics=json   write errors and warnings as JSON to stdout (no CSS)
  --json               machine-readable output for build/check/deps
  --deps               print a Make/Ninja depfile (no CSS is written)
  --deps=json          print the dependency graph as JSON (no CSS is written)
  --watch              recompile when a dependency changes (file input only)
  --source-map         write <out>.map (requires -o <path>)
  --filename <path>    virtual filename for stdin diagnostics/@use base
  -h, --help           show this help
  -V, --version        show version
  --                   end of options; everything after is <input>

subcommands:
  build [options] <input> compile (the default)
  check [options] <input> validate only
  deps [options] <input>  print dependencies
  fmt [options] <path> format a .vcss file (stdout by default; -w writes in place)
  lint [options] <path> lint a .vcss file (opt-in; not part of a build)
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
	config             string
	has_config         bool
	aliases            map[string]string
	filename           string
	check              bool
	max_warnings       ?int
	warnings_as_errors bool
	diagnostics_json   bool
	json               bool
	deps               bool
	deps_json          bool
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
			if a == '--config' {
				if i + 1 >= args.len {
					fail_usage('option ${a} requires a value')!
				}
				o.config = args[i + 1]
				o.has_config = true
				i += 2
				continue
			}
			if a.starts_with('--config=') {
				o.config = a['--config='.len..]
				o.has_config = true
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
			if a == '--json' {
				o.json = true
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
	if input != '-' && vcss.is_css_path(input) {
		fail_fmt_usage('input must be a .vcss file; .css files are included via @use, not formatted')!
	}
	if input == '-' && virtual_filename != '' && vcss.is_css_path(virtual_filename) {
		fail_fmt_usage('input must be a .vcss file; .css files are included via @use, not formatted')!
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
	tune_gc(src.len)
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
	$if windows {
		return 0o644
	} $else {
		return 0o666 & ~int(process_umask())
	}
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

struct LoadedProjectConfig {
	found bool
	cfg   vcss.ProjectConfig
}

fn load_project_config_for(opts &Options) !LoadedProjectConfig {
	if opts.has_config {
		return LoadedProjectConfig{
			found: true
			cfg:   vcss.load_project_config(opts.config)!
		}
	}
	if opts.input == '' || opts.input == '-' {
		return LoadedProjectConfig{}
	}
	start := if os.is_dir(opts.input) { opts.input } else { os.dir(os.abs_path(opts.input)) }
	path := vcss.find_project_config(start) or { return LoadedProjectConfig{} }
	return LoadedProjectConfig{
		found: true
		cfg:   vcss.load_project_config(path)!
	}
}

fn apply_project_config(mut opts Options) ! {
	loaded := load_project_config_for(opts)!
	if !loaded.found {
		return
	}
	cfg := loaded.cfg
	if !opts.has_root && cfg.root != '' {
		opts.root = cfg.resolve_project_path(cfg.root)
		opts.has_root = true
	}
	opts.aliases = map[string]string{}
	for key, target in cfg.aliases {
		opts.aliases[key] = cfg.resolve_project_path(target)
	}
	if cfg.warnings.as_errors {
		opts.warnings_as_errors = true
	}
	if opts.max_warnings == none && cfg.lint.max_warnings >= 0 {
		opts.max_warnings = cfg.lint.max_warnings
	}
}

fn run_inner(args []string) !int {
	mut argv := if args.len > 0 { args[1..] } else { []string{} }
	if argv.len > 0 && (argv[0] == 'build' || argv[0] == 'check' || argv[0] == 'deps') {
		cmd := argv[0]
		argv = argv[1..]
		if cmd == 'check' {
			argv.prepend('--check')
		} else if cmd == 'deps' {
			argv.prepend('--deps')
		}
	}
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
	if argv.len > 0 && argv[0] == 'lint' {
		return run_lint(argv[1..])!
	}
	mut opts := parse_args(argv)!
	if opts.json {
		if opts.deps || opts.deps_json {
			opts.deps_json = true
			opts.deps = false
		} else {
			opts.diagnostics_json = true
		}
	}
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
	apply_project_config(mut opts)!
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
		return run_once(check_opts)!
	}
	return run_once(opts)!
}

fn read_source_file(path string) !string {
	if !os.is_file(path) {
		return error('cannot read "${path}": not a regular file')
	}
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

fn compile_input(opts Options) !vcss.CompileResult {
	source, filename := input_source(opts)!
	tune_gc(source.len)
	return vcss.compile_result(source, filename,
		root:            opts.root
		aliases:         opts.aliases
		source_map:      opts.source_map
		source_map_file: if opts.has_out && opts.out != '-' { os.base(opts.out) } else { '' }
		source_map_base: if opts.has_out && opts.out != '-' {
			os.abs_path(os.dir(opts.out))
		} else {
			''
		}
		cache:           opts.cache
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
	tune_gc(source.len)
	deps := vcss.collect_dependencies(source, filename, root: opts.root, aliases: opts.aliases)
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
		if opts.source_map && !opts.check && !opts.deps && !opts.deps_json {
			map_norm := normalized(opts.out + '.map')
			for dep in result.deps {
				if map_norm == normalized(dep) {
					fail_usage('source map must not overwrite a dependency: ${dep}')!
				}
			}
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
	tune_gc(source.len)
	result := vcss.check_source(source, filename,
		root:    opts.root
		aliases: opts.aliases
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

fn run_once(opts Options) !int {
	if opts.check {
		return run_check(opts)
	}
	result := compile_input(opts)!
	emit_result(opts, result)!
	return 0
}

// run_check validates a source without building CSS or a source map. It is the
// cheap path behind --check and --check --deps.
fn run_check(opts Options) !int {
	source, filename := input_source(opts)!
	tune_gc(source.len)
	result := vcss.check_source(source, filename,
		root:    opts.root
		aliases: opts.aliases
	)
	for e in result.errors {
		eprintln(e.msg())
	}
	for w in result.warnings {
		eprintln(if opts.warnings_as_errors { w.error_msg() } else { w.msg() })
	}
	if result.errors.len > 0 {
		return 1
	}
	if opts.warnings_as_errors && result.warnings.len > 0 {
		eprintln('vcss: warnings treated as errors (${result.warnings.len})')
		return 1
	}
	if max := opts.max_warnings {
		if result.warnings.len > max {
			eprintln('vcss: too many warnings: ${result.warnings.len} (max ${max})')
			return 1
		}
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

// watch_full_hash_polls is how often --watch re-hashes every dependency when
// stat metadata looks unchanged. It is a fallback for coarse filesystems, not
// the primary change detector.
const watch_full_hash_polls = 50

fn wait_for_change(paths []string, last map[string]vcss.SourceSig) {
	mut interval_ms := 50
	mut idle_ms := 0
	mut polls := 0
	mut hash_cursor := 0
	for {
		time.sleep(interval_ms * time.millisecond)
		polls++
		for path in paths {
			previous := last[path] or { vcss.missing_sig }
			// Stat is cheap; only re-hash when metadata changed. A rolling
			// hash sweep catches same-size/same-mtime edits on coarse
			// filesystems without reading the whole graph in one burst.
			if source_metadata_changed(path, previous) {
				if vcss.file_signature(path) != previous {
					time.sleep(watch_debounce_ms * time.millisecond)
					return
				}
			}
		}
		if paths.len <= watch_hash_batch {
			if polls % watch_full_hash_polls == 0 {
				for path in paths {
					previous := last[path] or { vcss.missing_sig }
					if vcss.file_signature(path) != previous {
						time.sleep(watch_debounce_ms * time.millisecond)
						return
					}
				}
			}
		} else {
			mut checked := 0
			for checked < watch_hash_batch {
				path := paths[hash_cursor % paths.len]
				hash_cursor++
				checked++
				previous := last[path] or { vcss.missing_sig }
				if vcss.file_signature(path) != previous {
					time.sleep(watch_debounce_ms * time.millisecond)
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
	paths := vcss.collect_dependencies(src, opts.input, root: opts.root, aliases: opts.aliases)
	if paths.len == 0 {
		return [opts.input]
	}
	return paths
}

fn run_watch(opts Options) {
	mut paths := [opts.input]
	mut backend := watch_backend()
	for {
		result := compile_input(opts) or {
			_ := report_error(err)
			if opts.input != '-' {
				paths = collect_watch_paths(opts)
			}
			backend = wait_for_next_change(paths, backend)
			continue
		}
		emit_result(opts, result) or { eprintln(err.msg()) }
		paths = result.deps
		if paths.len == 0 {
			paths = [opts.input]
		}
		backend = wait_for_next_change(paths, backend)
	}
}

fn wait_for_next_change(paths []string, backend WatchBackend) WatchBackend {
	if backend == .native {
		if _ := wait_native(paths) {
			return .native
		} else {
			eprintln('vcss: native watcher failed: ${err.msg()}; falling back to polling')
		}
	}
	mut last := map[string]vcss.SourceSig{}
	for path in paths {
		last[path] = vcss.file_signature(path)
	}
	wait_for_change(paths, last)
	return .poll
}
