@[has_globals]
module vcsscli

__global gc_tuned = false

// GC_expand_hp grows the Boehm heap before the compiler allocates its token and
// AST arrays. Parsing a large stylesheet otherwise triggers repeated full
// collections while those arrays are still growing.
fn C.GC_expand_hp(bytes uint) int

// tune_gc gives the collector a larger initial heap for large one-shot CLI
// inputs. Small inputs keep the default policy so loop-heavy workloads do not
// pay for a heap they never use. The LSP keeps the default policy because it is
// long-lived and reuses its caches.
pub fn tune_gc(source_len int) {
	if source_len < 128 * 1024 || gc_tuned {
		return
	}
	gc_tuned = true
	$if gcboehm ? {
		C.GC_expand_hp(512 * 1024 * 1024)
	}
}
