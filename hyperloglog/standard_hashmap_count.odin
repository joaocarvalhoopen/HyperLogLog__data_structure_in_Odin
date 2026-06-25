// Exact distinct-element counter using Odin's built-in hashmap as a set.
//
// This is the "ground truth" reference implementation: it stores every distinct
// element in a `map[u64]bool` and reports the exact cardinality via `len`.
// It is O(n) in time and O(n) in memory, so it is correct but does not scale
// nearly as well as HyperLogLog for very large cardinalities.
package hyperloglog

// A set of 64-bit integers backed by Odin's standard hashmap.
Set_Counter :: struct {

	set: map[ u64 ]bool,
}

// Create an empty counter.
set_counter_init :: proc ( s : ^Set_Counter ) {

	s.set = make( map[ u64 ]bool )
}

// Free the underlying map.
set_counter_deinit :: proc ( s : ^Set_Counter ) {

	delete( s.set )
	s.set = nil
}

// Pre-allocate capacity for `n` distinct entries, sized to account for the
// map's 75% load factor so that no rehashing occurs during insertion ( this is
// the high-performance configuration: one allocation, then pure inserts ).
set_counter_reserve :: proc ( s : ^Set_Counter, n : int ) {

	reserve( & s.set, n + n / 3 + 64 )
}

// Add an element ( idempotent: duplicates simply reassign `true` ).
set_counter_add_u64 :: proc ( s : ^Set_Counter, x : u64 ) {

	s.set[ x ] = true
}

// Exact number of distinct elements stored.
set_counter_count :: proc ( s : ^Set_Counter ) -> int {

	return len( s.set )
}
