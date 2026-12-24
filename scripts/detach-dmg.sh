#!/bin/sh
# Detaches every mounted cursoradmin disk image: images whose path ends in
# cursoradmin.dmg, and volumes mounted at /Volumes/cursoradmin*. Never fails.
command -v hdiutil >/dev/null 2>&1 || exit 0
hdiutil info 2>/dev/null | awk '
/^image-path/ {
    img = $0
    sub(/^image-path[[:space:]]*:[[:space:]]*/, "", img)
}
/^\/dev\// && index($0, "/Volumes/") {
    mnt = substr($0, index($0, "/Volumes/"))
    if (img ~ /cursoradmin\.dmg$/ || mnt ~ /^\/Volumes\/cursoradmin/) print $1
}
' | sort -u | while read -r dev; do
    [ -n "$dev" ] || continue
    echo "Detaching $dev"
    hdiutil detach "$dev" -quiet >/dev/null 2>&1 || hdiutil detach "$dev" -force -quiet >/dev/null 2>&1 || true
done
exit 0
