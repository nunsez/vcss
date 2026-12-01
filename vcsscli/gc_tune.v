@[has_globals]
module vcsscli

__global gc_tuned = false

// GC_expand_hp grows the Boehm heap before the compiler allocates its token and
// AST arrays. Parsing a large stylesheet otherwise triggers repeated full
// collections while those arrays are still growing.
//
// `@[c_extern]` marks both symbols as coming from the linked collector rather
// than from a header, so V always emits their prototypes. Without it a
// module-cache build can drop the declaration while keeping the call, and GCC
// rejects the implicit declaration on Windows.
@[c_extern]
fn C.GC_expand_hp(bytes uint) int

@[c_extern]
fn C.GC_enable_incremental()

// tune_gc gives the collector a larger initial heap for large one-shot CLI
// inputs. Small inputs keep the default policy so loop-heavy workloads do not
// pay for a heap they never use. Inputs above the single-pass parse limit also
// switch to incremental collection: the chunked path keeps a large AST alive
// and full collections would rescan it repeatedly. The LSP keeps the default
// policy because it is long-lived and reuses its caches.
pub fn tune_gc(source_len int) {
	if source_len < 128 * 1024 || gc_tuned {
		return
	}
	gc_tuned = true
	$if gcboehm ? {
		C.GC_expand_hp(512 * 1024 * 1024)
		if source_len >= 8 * 1024 * 1024 {
			C.GC_enable_incremental()
		}
	}
}
