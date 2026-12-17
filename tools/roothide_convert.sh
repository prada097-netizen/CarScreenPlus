#!/bin/bash
# Minimal RootHide Patcher (default mode) for rootless debs, run on Linux.
# Usage: tools/roothide_convert.sh in_iphoneos-arm64.deb out_iphoneos-arm64e.deb
# Same steps as RootHide Patcher default mode: move /var/jb/* to the package root,
# /var/jb rpaths -> @loader_path/.jbroot, re-sign, Architecture -> iphoneos-arm64e.
set -e
IN="$1"; OUT="$2"; BIN=${THEOS:?set THEOS}/toolchain/linux/iphone/bin
W=$(mktemp -d); mkdir "$W/old" "$W/new"
dpkg-deb -R "$IN" "$W/old"
mv "$W/old/DEBIAN" "$W/new/"
mv "$W/old/var/jb/"* "$W/new/"
rmdir "$W/old/var/jb" "$W/old/var"
[ -z "$(ls -A "$W/old")" ]
find "$W/new" -type f -size +0c ! -path "*/DEBIAN/*" | while read -r f; do
  if file -b "$f" | grep -q Mach-O; then
    echo "=> $f"
    $BIN/otool -l "$f" | awk '/^[^ ]/{f=0} $2=="LC_RPATH"&&$1=="cmd"{f=1} f&&gsub(/^ *path | \(offset [0-9]+\)$/,"")==2' | sort -u | while read -r r; do
      if [[ $r == /var/jb/* ]]; then $BIN/install_name_tool -rpath "$r" "${r/\/var\/jb\//@loader_path/.jbroot/}" "$f"; echo "  rpath $r"; fi
    done
    $BIN/otool -L "$f" | tail -n +2 | awk '{print $1}' | while read -r l; do
      if [[ $l == /var/jb/* ]]; then $BIN/install_name_tool -change "$l" "${l/\/var\/jb\//@loader_path/.jbroot/}" "$f"; echo "  lib $l"; fi
    done
    $BIN/ldid -S "$f"
  fi
done
sed -i '/^$/d; s|iphoneos-arm64|iphoneos-arm64e|g' "$W/new/DEBIAN/control"
dpkg-deb -Zxz --root-owner-group -b "$W/new" "$OUT"
