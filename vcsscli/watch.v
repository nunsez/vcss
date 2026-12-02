module vcsscli

import os
import time

// watch_debounce_ms coalesces editor save bursts before recompiling.
const watch_debounce_ms = 60

// watch_hash_batch is the number of files re-hashed per polling tick when the
// dependency graph is larger than one batch. This avoids reading every file in
// one burst while still detecting same-size edits on coarse filesystems.
const watch_hash_batch = 32

enum WatchBackend {
	native
	poll
}

// watch_backend selects the native watcher unless explicitly disabled. A
// failed native watcher falls back to polling in run_watch.
fn watch_backend() WatchBackend {
	if os.getenv('VCSS_WATCH_BACKEND') == 'poll' {
		return .poll
	}
	if native_watch_available() {
		return .native
	}
	return .poll
}

// watch_parent_dirs returns the unique parent directories of dependency paths.
// Native watchers watch directories so they can observe file creation,
// deletion and atomic rename, not only writes to existing files.
fn watch_parent_dirs(paths []string) []string {
	mut seen := map[string]bool{}
	mut dirs := []string{}
	for path in paths {
		if path == '' || path == '<stdin>' {
			continue
		}
		dir := os.dir(normalized(path))
		if dir == '' || seen[dir] {
			continue
		}
		seen[dir] = true
		dirs << dir
	}
	dirs.sort()
	return dirs
}

// watch_events_relevant reports whether any native event can affect the
// current dependency graph. Unknown/overflow events are conservative: they
// trigger a rebuild rather than risking a missed edit.
fn watch_events_relevant(events []string, paths []string) bool {
	mut deps := map[string]bool{}
	mut dirs := map[string]bool{}
	for path in paths {
		if path == '' || path == '<stdin>' {
			continue
		}
		dep := normalized(path)
		deps[dep] = true
		dirs[os.dir(dep)] = true
	}
	for event in events {
		if event == '' {
			return true
		}
		path := normalized(event)
		if deps[path] || dirs[path] {
			return true
		}
		base := os.base(path)
		if base.contains('.vcss-tmp-') || base.contains('.vcss-bak-') {
			continue
		}
	}
	return false
}

// wait_native blocks until a relevant native event arrives. A caller that gets
// an error must fall back to polling.
fn wait_native(paths []string) ! {
	mut watcher := new_native_watch(paths)!
	defer {
		watcher.close()
	}
	for {
		events := watcher.wait()!
		if events.len == 0 {
			return error('native watcher closed')
		}
		if watch_events_relevant(events, paths) {
			time.sleep(watch_debounce_ms * time.millisecond)
			return
		}
	}
}
