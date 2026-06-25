// HyperLogLog : a probabilistic cardinality estimator.
//
// This is a high-performance, fixed-memory ( O( 2^p ) bytes ) implementation of the
// HyperLogLog algorithm ( Flajolet, Fusy, Gandouet, Meunier 2007 ), generalised to
// a 64-bit hash space.
//
// The configurable precision parameter `p` selects the number of register
// streams `m = 2^p` ( each register is one byte ). Internally HyperLogLog uses a
// *single* 64-bit hash per element which is split into :
//   * the top `p` bits  -> register ( stream ) index, and
//   * the remaining bits -> the rank ( position of the leftmost 1-bit ).
// The relative standard error of the estimate is approximately 1.04 / sqrt( m ),
// so larger `p` -> more streams -> lower error at the cost of more memory.
package hyperloglog

import "core:fmt"
import "core:math"
import "core:time"
import "base:intrinsics"

// Minimum / maximum precision. `p` in [ 4, 18 ] keeps `m` in [ 16, 262144 ] bytes,
// which is plenty for cardinalities up to ~2^63 with sub-1% error.
HLL_MIN_P :: 4
HLL_MAX_P :: 18

// One HyperLogLog estimator.
HLL :: struct {

	p         : u32,     // precision: number of index bits
	m         : u32,     // number of registers = 2^p
	alpha     : f64,     // bias-correction constant for `m`
	registers : [ ]u8,   // the `m` registers (each stores a rank, 1 byte)
}

// Bias-correction constant alpha_m.
hll_alpha :: proc "contextless" ( m : u32 ) -> f64 {

	switch m {

	case 16:  return 0.673
	case 32:  return 0.697
	case 64:  return 0.709
	case:     return 0.7213 / ( 1.0 + 1.079 / f64( m ) )
	}
}

// Create a HyperLogLog with the given precision `p` ( number of index bits ).
// `m = 2^p` registers are allocated and zero-initialised.
hll_init :: proc ( h : ^HLL, p : u32 ) {

	assert( p >= HLL_MIN_P && p <= HLL_MAX_P, "HyperLogLog precision p must be in [ 4, 18 ]" )
	h.p = p
	h.m = u32( 1 ) << p
	h.alpha = hll_alpha( h.m )
	h.registers = make( [ ]u8, h.m )
}

// Free the register storage.
hll_deinit :: proc ( h : ^HLL ) {

	delete( h.registers )
	h.registers = nil
}

// Reset all registers to zero ( reuse the estimator without reallocating ).
hll_reset :: proc ( h : ^HLL ) {

	for i in 0 ..< len( h.registers ) {

		h.registers[ i ] = 0
	}
}

// Exact number of bytes the estimator occupies on the heap ( the register array ).
hll_memory_bytes :: proc ( h : ^HLL ) -> int {

	return int( h.m )
}

// Fast, high-quality 64-bit hash for integer keys ( a SplitMix64-style finaliser ).
// `seed` allows independent trials / independent hash instances for precision
// testing and for merging separately-seeded sketches.
hll_hash_u64 ::  proc "contextless" ( x, seed : u64 ) -> u64 #no_bounds_check {

	z := x + seed + u64( 0x9E3779B97F4A7C15 )
	z = ( z ~ ( z >> 30 ) ) * u64( 0xBF58476D1CE4E5B9 )
	z = ( z ~ ( z >> 27 ) ) * u64( 0x94D049BB133111EB )
	z = z ~ ( z >> 31 )
	return z
}

// FNV-1a 64-bit hash for arbitrary byte data (used by hll_add_bytes).
hll_hash_bytes :: proc "contextless" ( data : [ ]byte, seed : u64 ) -> u64 #no_bounds_check {

	h := u64( 0xCBF29CE484222325 ) ~ seed
	for b in data {

		h = h ~ u64( b )
		h = h * u64( 0x100000001B3 )
	}
	return h
}

// Core update: fold a 64-bit hash into the registers. This is the hot path, so
// bounds checks are removed (the index is computed to be in range by construction).
hll_add_hash :: #force_inline proc "contextless" ( h : ^HLL, hash : u64 ) {

	#no_bounds_check {

		// Top `p` bits select the register.
		idx := u32( hash >> ( 64 - h.p ) )
		// The remaining (64-p) bits, shifted to the top of the word: the rank is the
		// position of the leftmost 1-bit (+1). If they are all zero, the rank is the
		// full width of the field + 1.
		w    := hash << h.p
		rank : u8
		if w == 0 do rank = u8( 64 - h.p + 1 )
		else do rank = u8( intrinsics.count_leading_zeros( w ) + 1 )
		if rank > h.registers[ idx ] {

			h.registers[ idx ] = rank
		}
	}
}

// Add an integer element.
hll_add_u64 :: #force_inline proc "contextless" ( h : ^HLL, x : u64, seed : u64 ) {

	hll_add_hash( h, hll_hash_u64( x, seed ) )
}

// Add an arbitrary byte-string element.
hll_add_bytes :: #force_inline proc "contextless" ( h : ^HLL, data : [ ]byte, seed: u64 ) {

	hll_add_hash( h, hll_hash_bytes( data, seed ) )
}

// Merge another ( same-precision ) sketch into this one (max of each register).
hll_merge :: proc ( dst, src : ^HLL ) {

	assert( dst.p == src.p, "hll_merge requires identical precision" )
	for i in 0 ..< len( dst.registers ) {

		if src.registers[ i ] > dst.registers[ i ] {

			dst.registers[ i ] = src.registers[ i ]
		}
	}
}

// Estimate the cardinality of the distinct elements seen so far.
hll_estimate :: proc ( h : ^HLL ) -> u64 {

	m := f64( h.m )

	// Raw estimate: E = alpha * m^2 / sum( 2^-M[ j ] )
	sum        : f64 = 0
	zero_count : u32 = 0
	for r in h.registers {

		sum += math.ldexp( f64( 1.0 ), -int( r ) ) // 2^( -r )
		if r == 0 do zero_count += 1
	}

	e := h.alpha * m * m / sum

	// Small-range correction : linear counting when the estimate is small and some
	// registers are still zero ( removes the bias of the raw estimator there ).
	if e <= 2.5 * m && zero_count != 0 {

		e = m * math.ln( m / f64( zero_count ) )
	}
	// ( Large-range correction is not needed for a 64-bit hash space at the
	// cardinalities tested here, so it is intentionally omitted. )

	return u64( e + 0.5 )
}

// ---------------------------------------------------------------------------
// Precision tests: estimated vs true cardinality, in absolute and percentage
// error. Averages over several independent hash seeds for robust statistics.
// ---------------------------------------------------------------------------

run_hll_precision_tests :: proc ( ) {
	fmt.println( "================================================================" )
	fmt.println( " HyperLogLog precision tests (estimated vs true cardinality)" )
	fmt.println( " Averaged over several independent hash seeds." )
	fmt.println( "================================================================" )

	precisions    := [ ]u32{ 10, 12, 14, 16 }
	cardinalities := [ ]u64{ 1_000, 10_000, 100_000, 1_000_000, 10_000_000 }
	trials        := 7

	for p in precisions {

		m           := u32( 1 ) << p
		std_err_pct := 1.04 / math.sqrt( f64( m ) ) * 100.0
		fmt.printfln( "--- p=%d  (m=%d registers = %d bytes, theoretical std error ~ %.4f%%) ---",
			p, m, int( m ), std_err_pct )
		fmt.println( "  true N        avg |err|     max |err|     avg err %" )

		for n in cardinalities {

			abs_sum : f64 = 0
			pct_sum : f64 = 0
			max_abs : f64 = 0
			for t in 0 ..< trials {

				h : HLL
				hll_init( & h, p )
				seed := u64( t + 1 ) * u64( 0x9E3779B97F4A7C15 )
				for i in u64( 0 ) ..< n {

					hll_add_u64( & h, i, seed )
				}
				est := hll_estimate( & h )
				abs_err := f64( i64( est ) - i64( n ) )
				if abs_err < 0 do abs_err = -abs_err
				pct_err := abs_err / f64( n ) * 100.0
				abs_sum += abs_err
				pct_sum += pct_err
				if abs_err > max_abs do max_abs = abs_err
				hll_deinit( & h )
			}
			avg_abs := abs_sum / f64( trials )
			avg_pct := pct_sum / f64( trials )
			fmt.printfln( "  % -14d % -14.0f % -14.0f % 8.4f%%", n, avg_abs, max_abs, avg_pct )
		}
		fmt.println( )
	}
}
