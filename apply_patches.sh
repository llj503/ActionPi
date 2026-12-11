#!/bin/bash
cd "$HOME/linux-6.18.55" || exit 1
ok=0
fail=0
for p in "$HOME"/opi4a/patches/*.patch; do
    if patch -p1 -N -s --forward < "$p" > /dev/null 2>&1; then
        ok=$((ok + 1))
    else
        fail=$((fail + 1))
        echo "FAIL $(basename "$p")"
    fi
done
echo "ok=$ok fail=$fail"
