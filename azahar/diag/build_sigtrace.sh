#!/bin/sh
CC=""
for c in aarch64-linux-gnu-gcc aarch64-none-linux-gnu-gcc gcc; do
  if command -v "$c" >/dev/null 2>&1; then CC="$c"; break; fi
done
echo "USING CC=$CC"
"$CC" -dumpmachine
"$CC" -shared -fPIC -O1 -o /tmp/libsigtrace.so /tmp/shim_segv.c -ldl
echo "RC=$?"
file /tmp/libsigtrace.so