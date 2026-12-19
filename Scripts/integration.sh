#!/bin/bash
set -eu
binary=${1:-.build/rb-sync}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
export RB_REPO=$d/repo
a() { RB_LIBRARY=$d/a RB_STATE=$d/sa "$binary" "$@"; }
b() { RB_LIBRARY=$d/b RB_STATE=$d/sb "$binary" "$@"; }
reject() { if "$@"; then echo "Unexpected success"; exit 1; fi; }
mkdir "$RB_REPO" "$d/a" "$d/a/empty"
x=$d/a/master.db
y=$d/b/master.db
echo abc > "$x"
chmod 600 "$x"
mkfile 16m "$d/a/audio"
a init
a push
first=$(a history | tail -1 | cut -d' ' -f1)
b sync
cmp "$x" "$y"
test -d "$d/b/empty"
test "$(stat -f %Lp "$y")" = 600
echo def > "$y"
mkdir "$RB_REPO/publish.lock"
reject b push
rmdir "$RB_REPO/publish.lock"
test "$(a history | tail -1 | cut -d' ' -f1)" = "$first"
b push
reject a push
a sync
cmp "$x" "$y"
a restore "$first"
grep -q abc "$x"
grep -q def "$d"/RB-Backup-*/master.db
a push
echo ghi > "$y"
reject b sync
remote=$RB_REPO/snapshots/$first/library/master.db
echo xyz > "$remote"
reject b restore "$first"
rm "$remote"
reject b restore "$first"
mv "$RB_REPO" "$d/offline"
reject b sync
grep -q ghi "$y"
echo PASS
