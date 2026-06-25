// Entry point : runs HyperLogLog precision tests, then benchmarks HyperLogLog
// against an exact hashmap set count across a range of cardinalities.
//
// Usage :  ./cardinality [precision_p] [max_hashmap_n]
//   precision_p      HyperLogLog precision ( 4 .. 18 ), default 14
//   max_hashmap_n    cap the ( memory-heavy ) hashmap test at this many elements;
//                    0 or omitted = run every size ( needs a lot of RAM for 1B )

package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import hll "./hyperloglog"


DEFAULT_P :: u32( 14 )

// Cardinalities to benchmark: 1K .. 1B distinct elements.
TEST_SIZES :: [ ]int{

	1_000,
	10_000,
	100_000,
	1_000_000,
	10_000_000,
	100_000_000,
	1_000_000_000,
}

main :: proc ( ) {

	p         := DEFAULT_P
	max_map_n := 0 // 0 = run hashmap for every size

	if len( os.args ) >= 2 {

		if v, ok := strconv.parse_int( os.args[ 1 ] ); ok {

			p = u32( v )
		}
	}
	if len( os.args ) >= 3 {

		if v, ok := strconv.parse_int( os.args[ 2 ] ); ok {

			max_map_n = v
		}
	}
	if p < hll.HLL_MIN_P do p = hll.HLL_MIN_P
	if p > hll.HLL_MAX_P do p = hll.HLL_MAX_P

	m := u32( 1 ) << p
	fmt.printfln(
		"HyperLogLog (p=%d, m=%d registers = %s, ~%.3f%% std error) vs exact hashmap set count",
		p, m, fmt_bytes( int( m ) ), 1.04 / math.sqrt( f64( m ) ) * 100.0,
	)
	fmt.println( "Usage: ./cardinality [precision_p=4..18] [max_hashmap_n=0..N]" )
	fmt.println( )

	hll.run_hll_precision_tests( )
	run_comparison( p, max_map_n )
}

run_comparison :: proc ( p : u32, max_map_n : int ) {

	fmt.println(  "================================================================" )
	fmt.printfln( " Performance & memory comparison  (HLL precision p=%d)", p )
	fmt.println(  "================================================================" )
	fmt.println(  " N            | HLL time   | HLL est     | err %   | HLL mem   | Map time   | Map count   | Map mem" )
	fmt.println(  "--------------+------------+-------------+---------+-----------+------------+-------------+-----------" )

	real_alloc := context.allocator

	for size in TEST_SIZES {

		n := u64( size )

		// ---------------- HyperLogLog ----------------
		h: hll.HLL
		hll.hll_init( & h, p )
		t0 := time.now( )
		for i in u64( 0 ) ..< n {

			hll.hll_add_u64( & h, i, 0 )
		}
		est     := hll.hll_estimate( & h )
		hll_ns  := i64( time.since( t0 ) )
		hll_mem := hll.hll_memory_bytes( & h )
		hll.hll_deinit( & h )

		abs_err := i64( est ) - i64( n )
		if abs_err < 0 do abs_err = -abs_err
		pct_err := f64( abs_err ) / f64( n ) * 100.0

		// ---------------- Exact hashmap set count ----------------
		map_ns    : i64 = 0
		map_count : int = 0
		map_mem   : int = 0
		skipped := max_map_n != 0 && size > max_map_n

		if !skipped {

			track : mem.Tracking_Allocator
			mem.tracking_allocator_init( & track, real_alloc )
			context.allocator = mem.tracking_allocator( & track )

			s: hll.Set_Counter
			hll.set_counter_init( & s )
			hll.set_counter_reserve( & s, size )

			tm0 := time.now( )
			for i in u64( 0 ) ..< n {

				hll.set_counter_add_u64( & s, i )
			}
			map_count = hll.set_counter_count( & s )
			map_ns    = i64( time.since( tm0 ) )
			map_mem   = int( track.peak_memory_allocated )

			hll.set_counter_deinit( & s )
			context.allocator = real_alloc
			mem.tracking_allocator_destroy( & track )
		}

		if skipped {

			fmt.printfln( " %s | %s | %s | %5.3f%% | %s | %-10s | %-11s | %s",
				comma( size ), fmt_time( hll_ns ), comma( int( est ) ), pct_err, fmt_bytes( hll_mem ),
				"(skipped)", "(skipped)", "(skipped)" )
		} else {

			fmt.printfln( " %s | %s | %s | %5.3f%% | %s | %s | %s | %s",
				comma( size ), fmt_time( hll_ns ), comma( int( est ) ), pct_err, fmt_bytes( hll_mem ),
				fmt_time( map_ns ), comma( map_count ), fmt_bytes( map_mem ) )
		}
	}

	fmt.println( )
	fmt.println( "Notes:" )
	fmt.println( "  * HLL memory is constant (2^p bytes) regardless of N." )
	fmt.println( "  * Map memory is O(N); shown is peak live bytes including resize spikes." )
	fmt.println( "  * HLL estimate is probabilistic; Map count is exact." )
}

// ---- formatting helpers ----

comma :: proc ( n : int ) -> string {

	if n == 0 do return "0"
	neg := n < 0
	x   := n
	if neg do x = -x
	tmp : [40]u8
	i      := 0
	digits := 0
	for x > 0 {

		if digits > 0 && digits % 3 == 0 {

			tmp[ i ] = ','
			i += 1
		}
		tmp[ i ] = u8( '0' + u8( x % 10 ) )
		i += 1
		x /= 10
		digits += 1
	}
	if neg {

		tmp[ i ] = '-'
		i += 1
	}
	res := make( [ ]u8, i )
	for j in 0 ..< i {

		res[ j ] = tmp[ i - 1 - j ]
	}
	return string( res )
}

fmt_bytes :: proc ( n : int ) -> string {

	f := f64( n )
	if f < 1024 {

		return fmt.tprintf( "%d B", n )
	}
	units := [ ]string{ "KiB", "MiB", "GiB", "TiB", "PiB" }
	u := 0
	f /= 1024.0 // now in KiB
	for f >= 1024 && u < len(units) - 1 {

		f /= 1024.0
		u += 1
	}
	return fmt.tprintf( "%.2f %s", f, units[ u ] )
}

fmt_time :: proc ( ns : i64 ) -> string {

	f := f64( ns )

	if f < 1000 {

		return fmt.tprintf( "%d ns", ns )
	}

	if f < 1_000_000 {

		return fmt.tprintf( "%.2f us", f / 1000.0 )
	}

	if f < 1_000_000_000 {

		return fmt.tprintf( "%.2f ms", f / 1_000_000.0 )
	}

	return fmt.tprintf( "%.2f s", f / 1_000_000_000.0 )
}
