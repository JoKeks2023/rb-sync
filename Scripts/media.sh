#!/bin/bash
set -eu
binary=${1:?Provide executable path}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
export RB_REPO=$d/repo
run() {
    local root=$d/$1
    shift
    RB_STATE=$root/state RB_LIBRARY=$root/library RB_MEDIA="$root/Tracks:$root/Samples" "$binary" "$@"
}
mkdir -p "$RB_REPO" "$d"/{a,b}/{Tracks,Samples,library}
echo db > "$d/a/library/master.db"
echo music > "$d/a/Tracks/01.wav"
echo loop > "$d/a/Samples/loop.wav"
run a init
run a push
run b sync
cmp "$d/a/Tracks/01.wav" "$d/b/Tracks/01.wav"
cmp "$d/a/Samples/loop.wav" "$d/b/Samples/loop.wav"
echo mix > "$d/b/Tracks/02.wav"
run b push
run a pull
cmp "$d/a/Tracks/02.wav" "$d/b/Tracks/02.wav"
echo edit >> "$d/a/library/master.db"
echo other >> "$d/b/Samples/loop.wav"
run b push
if run a sync; then exit 1; fi
grep -q edit "$d/a/library/master.db"
echo PASS
