#!/bin/sh
# check_headless_symbols.sh <binary>...: law W5 (Term core Spec v0, tab
# session_wire) — a headless binary carries no symbol of the GUI libraries
# (SDL3, wgpu, FreeType, HarfBuzz). Exit 1 and name them when one does.
# The patterns are those libraries' public symbol prefixes.
GUI_SYMBOLS='(^|[^A-Za-z0-9])(_?SDL_|_?wgpu[A-Z]|_?FT_|_?hb_)'
status=0
for bin in "$@"; do
	if [ ! -f "$bin" ]; then echo "W5: $bin: not built"; status=1; continue; fi
	found=$(nm -g "$bin" 2>/dev/null | grep -E "$GUI_SYMBOLS" | head -5)
	if [ -n "$found" ]; then
		echo "W5: $bin carries GUI symbols:"; echo "$found"; status=1
	else
		echo "W5: $bin: no GUI symbol"
	fi
done
exit $status
