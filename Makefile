all:
	odin build . -out:cardinality.exe -o:speed -no-bounds-check

clean:
	rm -f cardinality.exe

run:
	./cardinality.exe

# Run with the hashmap capped at 1M ( fast, low RAM ).
run_fast:
	./cardinality.exe 14 1000000

# Run everything including the 1B hashmap case ( needs ~34 GiB RAM ).
run_full:
	./cardinality.exe 14 0
