"""Black-box interruption tests for the Xcode-built CLI, with disposable data."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def run_tests(binary, local, repo):
    def config(device):
        base = local / device
        return dict(PATH="/usr/bin:/bin", HOME=str(base), RB_REPO=str(repo),
                    RB_LIBRARY=str(base / "library"), RB_MEDIA=str(base / "Tracks"),
                    RB_TRAKTOR3=str(base / "T3"), RB_TRAKTOR4=str(base / "T4"),
                    RB_STATE=str(base / "state"))

    def run(device, *args, expected=0, stop=None):
        with subprocess.Popen([binary, *args], env=config(device), cwd=local,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as proc:
            try:
                if stop:
                    deadline = time.monotonic() + 240
                    while proc.poll() is None and time.monotonic() < deadline:
                        if stop():
                            proc.kill()
                            break
                        time.sleep(.002)
                    expected = -signal.SIGKILL
                output, _ = proc.communicate(timeout=240)
            finally:
                if proc.poll() is None:
                    proc.kill()
            require(proc.returncode == expected, f"{device} {args} exit {proc.returncode}, expected {expected}: {output}")
            return output

    files = ("Tracks/Grüße 01.wav", "T3/collection.nml", "T4/collection.nml", "library/master.db")

    def populate(device, version):
        for name in files:
            (local / device / name).write_bytes((version + name).encode())

    def verify(device, versions):
        for name, version in zip(files, versions):
            require((local / device / name).read_bytes() == (version + name).encode(), "Unexpected data: " + name)

    def head():
        return json.loads((repo / "HEAD.json").read_text())

    for device in ("a", "b"):
        for folder in ("library", "Tracks", "T3", "T4"):
            (local / device / folder).mkdir(parents=True)
    populate("a", "1")
    run("a", "init")
    run("a", "push")
    first = head()
    run("b", "pull")
    verify("b", "1111")
    print("PASS initial transfer with both Traktor profiles and shared Unicode media", flush=True)

    populate("b", "2")
    snapshots = repo / "snapshots"
    existing = set(snapshots.iterdir())
    run("b", "push", stop=lambda: any((d / "media/Tracks").exists() for d in set(snapshots.iterdir()) - existing))
    require(head() == first, "Interrupted upload advanced HEAD")
    require(run("a", "history").strip().split()[0] == first, "Unexpected history")
    verify("b", "2222")
    print("PASS SIGKILL during upload, previous HEAD retained", flush=True)

    run("b", "push", stop=lambda: (local / "b/state/pending.json").exists() and any((repo / "publish.lock").glob("*")))
    require(head() == first, "Missed the pre-HEAD lock interval")
    run("b", "status", expected=6)
    require(not (repo / "publish.lock").exists(), "Recovery did not release its own lock")
    run("b", "push")
    second = head()
    require(second != first, "Retry did not advance HEAD")
    print("PASS SIGKILL under publish lock, recovery and retry", flush=True)

    run("a", "pull", stop=lambda: any((local / "a").glob("RB-Backup-*-0")))
    verify("a", "1111")
    require(not (local / "a/state/pending.json").exists(), "Missed download interval")
    print("PASS SIGKILL while staging download, active data unchanged", flush=True)

    def swapped():
        return (local / "a/state/pending.json").exists() and (local / "a" / files[0]).read_bytes().startswith(b"2")

    run("a", "pull", stop=swapped)
    verify("a", "2111")
    run("a", "status", expected=6)
    verify("a", "1111")
    run("a", "pull")
    verify("a", "2222")
    print("PASS SIGKILL after first swap, entire setup rolled back and pulled again", flush=True)

    populate("a", "3")
    populate("b", "4")
    run("a", "push")
    winner = head()
    run("b", "push", expected=4)
    require(head() == winner, "Conflict replaced HEAD")
    verify("b", "4444")
    run("b", "restore", first)
    verify("b", "1111")
    print("PASS conflict protection and restore", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--smb", type=Path, help="Existing writable directory on a mounted SMB share")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="rb-local-") as working:
        local = Path(working)
        base = local
        if args.smb:
            base = args.smb.resolve(strict=True)
            mount = base
            while not mount.is_mount():
                mount = mount.parent
            mounts = subprocess.check_output(["/sbin/mount"], text=True).splitlines()
            require(any(f" on {mount} (smbfs," in line for line in mounts),
                    "Expected an SMB mount, refusing to fall back to local storage")
        with tempfile.TemporaryDirectory(prefix="rb-test-", dir=base) as remote:
            run_tests(binary, local, Path(remote))
