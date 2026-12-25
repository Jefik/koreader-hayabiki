#!/bin/sh
# Runs every spec with KOReader's own LuaJIT. KOREADER_DIR is the directory that has its luajit.
spec=$(cd "$(dirname "$0")" && pwd)
cd "${KOREADER_DIR:?must be the folder of KOReader}" || exit 1
status=0
for file in "$spec"/*_spec.lua; do
    timeout 120 ./luajit "$spec/helper.lua" "$file" || status=1
done
exit $status
