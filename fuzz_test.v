module vcss

import os

const fuzz_chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$@#{}[]();:,."\'\\/ \t\n-_%+*'

struct FuzzState {
mut:
	value u64
}

fn (mut s FuzzState) next() u64 {
	s.value ^= s.value << 13
	s.value ^= s.value >> 7
	s.value ^= s.value << 17
	return s.value
}

fn test_fuzz_short_inputs_do_not_panic() {
	mut state := FuzzState{
		value: u64(0x9e3779b97f4a7c15)
	}
	iters := os.getenv('FUZZ_ITERS').int()
	count := if iters > 0 { iters } else { 5000 }
	for _ in 0 .. count {
		state.next()
		length := int(state.next() % 64)
		mut src := ''
		for _ in 0 .. length {
			state.next()
			idx := int(state.next() % u64(fuzz_chars.len))
			src += fuzz_chars[idx..idx + 1]
		}
		_ := compile(src, '<fuzz>') or { continue }
	}
}
