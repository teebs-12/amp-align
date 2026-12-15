#!/bin/sh
# Install Amp Align into REAPER on this Mac: the script and its lib/ go to Scripts/AmpAlign.
# Only this script's own folder is written to. A running Amp Align window keeps the old code until it is
# closed and opened again.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
dest="$HOME/Library/Application Support/REAPER/Scripts/AmpAlign"
mkdir -p "$dest/lib"
cp "$here/AmpAlign.lua" "$dest/"
cp "$here"/lib/*.lua "$dest/lib/"
echo "Installed in $dest"
