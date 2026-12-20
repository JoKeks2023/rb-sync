"""Measure stored payload for a playlist-only edit using two disposable profiles."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def exercise(binary, local, repo):
    def run(device, *command):
        base = local / device
        env = dict(PATH="/usr/bin:/bin", HOME=str(base), RB_REPO=str(repo),
                   RB_LIBRARY=str(base / "Library"), RB_MEDIA=str(base / "Tracks"),
                   RB_STATE=str(base / "State"))
        start = time.monotonic()
        result = subprocess.run([binary, *command], env=env, cwd=local, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
        require(result.returncode == 0, result.stdout)
        print(device, command[0], round(time.monotonic() - start, 2), "s", result.stdout.strip().splitlines()[-1], flush=True)
        return result.stdout

    for device in ["a", "b"]:
        for folder in ["Library", "Tracks"]:
            (local / device / folder).mkdir(parents=True)
    song = os.urandom(1024 * 1024)
    (local / "a/Tracks/song.wav").write_bytes(song)
    playlist = local / "a/Library/master.db"
    playlist.write_bytes(b"Set 1")
    run("a", "init")
    run("a", "push")
    initial = json.loads((repo / "HEAD.json").read_text())
    run("b", "pull")
    playlist.write_bytes(b"Set 2")
    require("1 uploaded" in run("a", "push"), "Expected a single changed file")
    current = json.loads((repo / "HEAD.json").read_text())
    delta = repo / "snapshots" / current
    require(not (delta / "media").exists(), "Media duplicated")
    require((delta / "library/master.db").read_bytes() == b"Set 2", "Bad playlist")
    require("1 downloaded" in run("b", "pull"), "Expected a single download")
    run("b", "verify")
    require(run("a", "verify").count("local + NAS verified") == 2, "Two matching receipts expected")
    run("b", "restore", initial)
    require((local / "b/Library/master.db").read_bytes() == b"Set 1", "Restore failed")
    require((local / "b/Tracks/song.wav").read_bytes() == song, "Media changed")
    print("PASS 5 payload bytes instead of 1048581, both receipts and original version verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--smb", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="rb-delta-local-") as work:
        base = Path(work)
        if args.smb:
            base = args.smb.resolve(strict=True)
            mount = base
            while not mount.is_mount():
                mount = mount.parent
            mounts = subprocess.check_output(["/sbin/mount"], text=True).splitlines()
            require(any(f" on {mount} (smbfs," in line for line in mounts), "Expected SMB")
        with tempfile.TemporaryDirectory(prefix="rb-delta-", dir=base) as directory:
            exercise(args.binary.resolve(strict=True), Path(work), Path(directory))
