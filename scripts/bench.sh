#!/bin/zsh
# Times everyday actions in a throwaway sandbox folder: scripts/bench.sh
set -eo pipefail
cd "${0:h}/.."
swift build -c release --build-system native -Xswiftc -module-cache-path -Xswiftc "$PWD/.build/modules" --scratch-path .build/bench --product FastFinder -j 4 -Xswiftc -DBENCH 2>&1 | grep -E "error|complete"
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
mkdir "$home"/{small,n2000,n20000,.fastfinder}
(cd "$home/small" && touch {a..z}.txt)
(cd "$home/n2000" && for i in {1..2000}; do : > "Report number $i.pdf"; done)
(cd "$home/n20000" && for i in {1..20000}; do : > "file $i.dat"; done)
python3 -c '
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1], "w")
for i in range(50000): z.writestr(f"f{i % 50:02}/file {i}.txt", "x")
z.close()' "$home/many.zip"
# The real folder index, for realistic searching and memory.
cp "$HOME/Library/Application Support/Volet/folders" "$home/.fastfinder/" 2>/dev/null || true
# Twice: the first launch of a new build includes macOS checking it.
for i in 1 2; do FF_HOME="$home" .build/bench/release/FastFinder; echo; done
