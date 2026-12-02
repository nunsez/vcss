// FSEvents backend for vcss --watch. The C side owns the CoreFoundation
// stream and writes event paths to a pipe; V reads the pipe with a normal
// blocking read. This avoids exposing FSEvents callbacks to V's GC.
#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
	FSEventStreamRef stream;
	dispatch_queue_t queue;
	FILE *reader;
	int read_fd;
	int write_fd;
} VcssWatch;

static void vcss_set_error(char *err, int errlen, const char *message) {
	if (err != NULL && errlen > 0) {
		snprintf(err, (size_t)errlen, "%s", message);
	}
}

static void vcss_write_path(int fd, const char *path) {
	size_t left = strlen(path);
	const char *p = path;
	while (left > 0) {
		ssize_t n = write(fd, p, left);
		if (n < 0) {
			if (errno == EINTR) {
				continue;
			}
			// The read end is full or gone. A pending event is already in the
			// pipe, so dropping this one cannot hide a rebuild signal.
			return;
		}
		p += n;
		left -= (size_t)n;
	}
	if (write(fd, "\n", 1) < 0) {
		// Same as above: the pipe already has at least one event.
	}
}

static void vcss_fsevents_callback(ConstFSEventStreamRef stream, void *info,
	size_t num_events, void *event_paths,
	const FSEventStreamEventFlags event_flags[],
	const FSEventStreamEventId event_ids[]) {
	(void)stream;
	(void)event_flags;
	(void)event_ids;
	VcssWatch *watch = (VcssWatch *)info;
	char **paths = (char **)event_paths;
	for (size_t i = 0; i < num_events; i++) {
		if (paths[i] != NULL && paths[i][0] != '\0') {
			vcss_write_path(watch->write_fd, paths[i]);
		}
	}
}

void *vcss_watch_create(const char *dirs_nl, char *err, int errlen) {
	if (dirs_nl == NULL || dirs_nl[0] == '\0') {
		vcss_set_error(err, errlen, "no directories to watch");
		return NULL;
	}
	VcssWatch *watch = (VcssWatch *)calloc(1, sizeof(VcssWatch));
	if (watch == NULL) {
		vcss_set_error(err, errlen, "out of memory");
		return NULL;
	}
	watch->read_fd = -1;
	watch->write_fd = -1;

	int fds[2];
	if (pipe(fds) != 0) {
		vcss_set_error(err, errlen, "pipe failed");
		free(watch);
		return NULL;
	}
	watch->read_fd = fds[0];
	watch->write_fd = fds[1];
	watch->reader = fdopen(watch->read_fd, "r");
	if (watch->reader == NULL) {
		vcss_set_error(err, errlen, "fdopen failed");
		goto fail;
	}
	int flags = fcntl(watch->write_fd, F_GETFL, 0);
	if (flags >= 0) {
		fcntl(watch->write_fd, F_SETFL, flags | O_NONBLOCK);
	}

	CFMutableArrayRef paths = CFArrayCreateMutable(kCFAllocatorDefault, 0,
		&kCFTypeArrayCallBacks);
	if (paths == NULL) {
		vcss_set_error(err, errlen, "CFArrayCreateMutable failed");
		goto fail;
	}
	const char *start = dirs_nl;
	while (*start != '\0') {
		const char *end = strchr(start, '\n');
		size_t len = end == NULL ? strlen(start) : (size_t)(end - start);
		if (len > 0) {
			char *dir = (char *)malloc(len + 1);
			if (dir == NULL) {
				vcss_set_error(err, errlen, "out of memory");
				CFRelease(paths);
				goto fail;
			}
			memcpy(dir, start, len);
			dir[len] = '\0';
			CFStringRef value = CFStringCreateWithCString(kCFAllocatorDefault,
				dir, kCFStringEncodingUTF8);
			free(dir);
			if (value != NULL) {
				CFArrayAppendValue(paths, value);
				CFRelease(value);
			}
		}
		if (end == NULL) {
			break;
		}
		start = end + 1;
	}

	FSEventStreamContext context;
	memset(&context, 0, sizeof(context));
	context.info = watch;
	FSEventStreamCreateFlags stream_flags = kFSEventStreamCreateFlagFileEvents |
		kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot;
	watch->stream = FSEventStreamCreate(kCFAllocatorDefault,
		vcss_fsevents_callback, &context, paths,
		kFSEventStreamEventIdSinceNow, 0.05, stream_flags);
	CFRelease(paths);
	if (watch->stream == NULL) {
		vcss_set_error(err, errlen, "FSEventStreamCreate failed");
		goto fail;
	}
	watch->queue = dispatch_queue_create("vcss.watch", DISPATCH_QUEUE_SERIAL);
	if (watch->queue == NULL) {
		vcss_set_error(err, errlen, "dispatch_queue_create failed");
		goto fail;
	}
	FSEventStreamSetDispatchQueue(watch->stream, watch->queue);
	if (!FSEventStreamStart(watch->stream)) {
		vcss_set_error(err, errlen, "FSEventStreamStart failed");
		goto fail;
	}
	return watch;

fail:
	if (watch->stream != NULL) {
		FSEventStreamInvalidate(watch->stream);
		FSEventStreamRelease(watch->stream);
	}
	if (watch->queue != NULL) {
		dispatch_release(watch->queue);
	}
	if (watch->reader != NULL) {
		fclose(watch->reader);
	} else if (watch->read_fd >= 0) {
		close(watch->read_fd);
	}
	if (watch->write_fd >= 0) {
		close(watch->write_fd);
	}
	free(watch);
	return NULL;
}

int vcss_watch_wait(void *handle, char *buf, int buflen) {
	if (handle == NULL || buf == NULL || buflen <= 1) {
		return -1;
	}
	VcssWatch *watch = (VcssWatch *)handle;
	for (;;) {
		if (fgets(buf, buflen, watch->reader) == NULL) {
			if (ferror(watch->reader) && errno == EINTR) {
				clearerr(watch->reader);
				continue;
			}
			return 0;
		}
		return (int)strlen(buf);
	}
}

static void vcss_watch_noop(void *context) {
	(void)context;
}

void vcss_watch_free(void *handle) {
	if (handle == NULL) {
		return;
	}
	VcssWatch *watch = (VcssWatch *)handle;
	if (watch->stream != NULL) {
		FSEventStreamStop(watch->stream);
		FSEventStreamInvalidate(watch->stream);
		FSEventStreamRelease(watch->stream);
	}
	if (watch->queue != NULL) {
		dispatch_sync_f(watch->queue, NULL, vcss_watch_noop);
		dispatch_release(watch->queue);
	}
	if (watch->reader != NULL) {
		fclose(watch->reader);
	} else if (watch->read_fd >= 0) {
		close(watch->read_fd);
	}
	if (watch->write_fd >= 0) {
		close(watch->write_fd);
	}
	free(watch);
}
