module vcsscli

import json2
import os
import rand
import strconv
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
  -o, --out <path>     write output to <path>; - means stdout
  --root <dir>         restrict @use/@forward to <dir>
  --config <path>      use an explicit .vcss.json5
  --check              compile only; exit 1 on error
  --max-warnings <n>   exit 1 when more than <n> warnings; 0 = any warning
  --warnings-as-errors  treat warnings as errors
  --diagnostics=json   write errors and warnings as JSON to stdout (no CSS)
  --json               machine-readable output for build/check/deps
  --deps               print a Make/Ninja depfile (no CSS is written)
  --deps=json          print the dependency graph as JSON (no CSS is written)
  --source-map         write <out>.map for file output
  --filename <path>    virtual filename for stdin diagnostics/@use base
  -h, --help           show this help
  -V, --version        show version
  --                   end of options; everything after is an input

subcommands:
  build [options] <input> compile (the default)
  check [options] <input> validate only
  deps [options] <input>  print dependencies
  fmt [options] <path> format a .vcss file (stdout by default; -w writes)
  lint [options] <path> lint .vcss files (opt-in; not part of a build)
  transform            JSON stdin/stdout embedding contract
  lsp                  language server (build with -d langserver)

notes:
  Without -o the CSS is printed to stdout. This is a preprocessor: use Vite
  or Rollup for multi-entry builds, output naming and hashing.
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
	inputs             []string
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
	source_map         bool
	cache              ?&vcss.ModuleCache
	project_config     vcss.ProjectConfig
	has_project_config bool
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
		o.inputs << a
		i++
	}
	return o
}

fn collect_format_files(dir string) ![]string {
	result := vcss.collect_files(
		roots:      [dir]
		extensions: ['.vcss']
		max_files:  vcss.max_walk_files
	)
	if result.truncated {
		return error('directory "${dir}" has more than ${vcss.max_walk_files} .vcss files')
	}
	return result.paths
}

fn format_one(input string, verify bool, write bool, virtual_filename string) !int {
	if write && input == '-' {
		fail_fmt_usage('--write requires a file path')!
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
		if formatted != src {
			write_output(input, formatted)!
		}
		return 0
	}
	print(formatted)
	return 0
}

fn run_fmt(args []string) !int {
	mut verify := false
	mut write := false
	mut inputs := []string{}
	mut virtual_filename := ''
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
		inputs << a
		i++
	}
	if inputs.len == 0 {
		fail_fmt_usage('fmt requires <path> or -')!
	}
	if write && verify {
		fail_fmt_usage('--write and --verify are mutually exclusive')!
	}
	if virtual_filename != '' && !(inputs.len == 1 && inputs[0] == '-') {
		fail_fmt_usage('--filename is only valid with a single stdin input (-)')!
	}
	if inputs.len > 1 && !write && !verify {
		fail_fmt_usage('multiple fmt inputs require -w or --verify')!
	}
	mut files := []string{}
	mut seen := map[string]bool{}
	for input in inputs {
		if input == '-' {
			if input !in seen {
				seen[input] = true
				files << input
			}
			continue
		}
		if os.is_dir(input) {
			for path in collect_format_files(input)! {
				key := vcss.canonical_path(path, false)
				if key in seen {
					continue
				}
				seen[key] = true
				files << path
			}
			continue
		}
		if os.file_ext(input).to_lower() != '.vcss' {
			fail_fmt_usage('input must be a .vcss file or a directory: ${input}')!
		}
		key := vcss.canonical_path(input, false)
		if key in seen {
			continue
		}
		seen[key] = true
		files << input
	}
	for input in files {
		code := format_one(input, verify, write, virtual_filename)!
		if code != 0 {
			return code
		}
	}
	return 0
}

const fmt_help_text = 'usage: vcss fmt [options] [paths...]\n\narguments:\n  [paths...]           .vcss files, directories, or - for stdin\n\noptions:\n  --verify             exit 1 if the file is not formatted\n  -w, --write          write the formatted source back in place\n  --filename <path>    virtual filename for stdin diagnostics\n  -h, --help           show this help\n  --                   end of options; everything after is a path\n\nBy default one input is printed to stdout. Multiple inputs require -w or\n--verify. fmt targets .vcss files only; raw .css modules are data for @use.\n\nfmt validates syntax and formatting only; use `vcss --check` or a compile\nfor semantic errors.\n'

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
	start := if opts.inputs.len == 0 || opts.inputs[0] == '-' {
		os.getwd()
	} else if os.is_dir(opts.inputs[0]) {
		opts.inputs[0]
	} else {
		os.dir(os.abs_path(opts.inputs[0]))
	}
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
	opts.project_config = cfg
	opts.has_project_config = true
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
	if argv.len > 0 && argv[0] == 'transform' {
		return run_transform(argv[1..])!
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
	apply_project_config(mut opts)!
	if opts.inputs.len == 0 {
		fail_usage('missing <input>')!
	}
	if opts.inputs.len > 1 {
		fail_usage('vcss accepts exactly one input; use Vite/Rollup for multi-entry builds')!
	}
	input := opts.inputs[0]
	if input != '-' && os.file_ext(input).to_lower() != '.vcss' {
		fail_usage('input must be a .vcss file (or - for stdin); .css files are included via @use, not compiled')!
	}
	if opts.filename != '' && input != '-' {
		fail_usage('--filename is only valid with stdin (-)')!
	}
	if opts.has_out && opts.out == '' {
		fail_usage('option -o requires a non-empty path')!
	}
	output := if opts.has_out && opts.out != '-' { opts.out } else { '' }
	source_map := opts.source_map && output != ''
	if opts.check && opts.source_map {
		fail_usage('--check cannot be combined with --source-map')!
	}
	if opts.source_map && !opts.check && !opts.deps && !opts.deps_json && output == '' {
		fail_usage('--source-map requires -o <path>')!
	}
	if opts.diagnostics_json {
		if opts.has_out {
			fail_usage('--diagnostics=json writes to stdout; -o is not supported')!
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
	if output != '' && input != '-' && vcss.canonical_path(output, false) == vcss.canonical_path(input, false) {
		fail_usage('-o must not be the same file as <input>')!
	}
	if opts.diagnostics_json {
		return run_diagnostics(opts, input)
	}
	if (opts.deps || opts.deps_json) && !opts.check {
		run_deps(opts, input, output)!
		return 0
	}
	if opts.deps || opts.deps_json {
		run_deps(opts, input, output)!
		mut check_opts := opts
		check_opts.deps = false
		check_opts.deps_json = false
		return run_once(check_opts, input, output, false)!
	}
	return run_once(opts, input, output, source_map)!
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

fn input_source(path string, virtual_filename string) !(string, string) {
	source := if path == '-' {
		read_stdin() or {
			return error(err.msg())
		}
	} else {
		read_source_file(path) or {
			return error(err.msg())
		}
	}
	filename := if path == '-' && virtual_filename != '' {
		virtual_filename
	} else if path == '-' {
		'<stdin>'
	} else {
		path
	}
	return source, filename
}

fn compile_input(opts Options, input string, output string, source_map bool) !vcss.CompileResult {
	source, filename := input_source(input, opts.filename)!
	tune_gc(source.len)
	map_file := if source_map && output != '' { os.base(output) } else { '' }
	map_base := if source_map && output != '' { os.abs_path(os.dir(output)) } else { '' }
	return vcss.compile_result(source, filename,
		root:            opts.root
		aliases:         opts.aliases
		source_map:      source_map
		source_map_file: map_file
		source_map_base: map_base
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

fn run_deps(opts Options, input string, output string) ! {
	if opts.root != '' && !os.is_dir(opts.root) {
		return error('--root is not a directory: ${opts.root}')
	}
	source, filename := input_source(input, opts.filename)!
	tune_gc(source.len)
	graph := vcss.collect_dependency_graph(source, filename, root: opts.root, aliases: opts.aliases)
	if graph.truncated {
		return error('dependency graph truncated at ${graph.paths.len} files')
	}
	if opts.deps_json {
		println(json2.encode(graph.paths, escape_unicode: true, time_as_unix: true))
		return
	}
	println(depfile(output, graph.paths))
}

fn report_warnings(opts Options, result vcss.CompileResult) ! {
	for warning in result.warnings {
		eprintln(if opts.warnings_as_errors { warning.error_msg() } else { warning.msg() })
	}
	if opts.warnings_as_errors && result.warnings.len > 0 {
		return error('warnings treated as errors (${result.warnings.len})')
	}
	if max := opts.max_warnings {
		if result.warnings.len > max {
			return error('too many warnings: ${result.warnings.len} (max ${max})')
		}
	}
}

fn write_build_result(output string, source_map bool, result vcss.CompileResult) ! {
	if output == '' {
		print(result.css)
		return
	}
	out_norm := vcss.canonical_path(output, false)
	for dep in result.deps {
		if out_norm == vcss.canonical_path(dep, false) {
			fail_usage('-o must not overwrite a dependency: ${dep}')!
		}
	}
	if source_map {
		map_path := output + '.map'
		for dep in result.deps {
			if vcss.canonical_path(map_path, false) == vcss.canonical_path(dep, false) {
				fail_usage('source map must not overwrite a dependency: ${dep}')!
			}
		}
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
		write_output(output, css) or {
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
		write_output(output, result.css)!
	}
}

fn run_once(opts Options, input string, output string, source_map bool) !int {
	if opts.check {
		return run_check(opts, input)
	}
	result := compile_input(opts, input, output, source_map) or {
		report_error(err)
		return 1
	}
	report_warnings(opts, result) or {
		report_error(err)
		return 1
	}
	write_build_result(output, source_map, result) or {
		if err is CliError {
			report_error(err)
			return err.code
		}
		report_error(err)
		return 1
	}
	return 0
}

fn run_check(opts Options, input string) !int {
	source, filename := input_source(input, opts.filename)!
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

fn run_diagnostics(opts Options, input string) int {
	source, filename := input_source(input, opts.filename) or {
		println(json2.encode(diagnostics_report_io(input, err.msg()),
			escape_unicode: true
			time_as_unix:   true
		))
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
