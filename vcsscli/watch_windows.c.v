module vcsscli

// Native file watching is intentionally unavailable on Windows. The CLI uses
// the polling fallback, which has no extra platform dependencies.
struct NativeWatch {}

fn native_watch_available() bool {
	return false
}

fn new_native_watch(paths []string) !NativeWatch {
	_ = watch_parent_dirs(paths)
	return error('native watch is not available on Windows')
}

fn (mut w NativeWatch) wait() ![]string {
	return error('native watch is not available on Windows')
}

fn (mut w NativeWatch) close() {}
