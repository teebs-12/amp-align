#!/bin/sh
# Run the offline unit tests (plain Lua, no REAPER) and syntax-check every file.
# Interpreter: $LUA, else lua5.4 / lua on PATH, else ~/.local/bin/lua5.4. REAPER runs scripts with Lua 5.4.
here=$(cd "$(dirname "$0")/.." && pwd)
if [ -z "$LUA" ]; then LUA=$(command -v lua5.4 || command -v lua); fi
if [ -z "$LUA" ] && [ -x "$HOME/.local/bin/lua5.4" ]; then LUA="$HOME/.local/bin/lua5.4"; fi
if [ -z "$LUA" ]; then echo "no Lua 5.4 found: set LUA=/path/to/lua"; exit 1; fi
rc=0
for f in "$here"/PhaseAlign.lua "$here"/lib/*.lua; do
  [ -f "$f" ] || continue
  "$LUA" -e "assert(loadfile('$f'))" || { echo "SYNTAX: $f"; rc=1; }
done
for t in "$here"/tests/unit_*.lua; do
  out=$(cd "$here" && "$LUA" "$t" 2>&1)
  if [ $? -eq 0 ]; then echo "ok   $(basename "$t")"; else echo "FAIL $(basename "$t")"; rc=1; fi
  echo "$out" | sed 's/^/     /'
done
exit $rc
