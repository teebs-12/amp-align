#!/bin/sh
# Install Phase Align into REAPER on this Mac: the script and its lib/ go to Scripts/PhaseAlign.
# Only this script's own folder is written to. A running Phase Align window keeps the old code until it is
# closed and opened again.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
dest="$HOME/Library/Application Support/REAPER/Scripts/PhaseAlign"
mkdir -p "$dest/lib"
cp "$here/PhaseAlign.lua" "$dest/"
cp "$here"/lib/*.lua "$dest/lib/"
echo "Installed in $dest"
