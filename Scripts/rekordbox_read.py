"""Prototype: read a rekordbox 6/7 library, list its music folders and write a rekordbox XML.

Works on a private copy of master.db and never writes into the library.
Setup: python3 -m pip install pyrekordbox
The database key is not part of this repository. It comes from RB_DB_KEY or from
an installed pyrekordbox. It is never printed or saved.
"""
import argparse
from collections import Counter
import os
from pathlib import Path, PurePosixPath
import shutil
import struct
import subprocess
import sys
import tempfile
from urllib.parse import quote
import xml.etree.ElementTree as ET

MARK = "RB Sync"
# Folders macOS creates for everybody. Their children are the useful suggestions.
SHARED = {"Music", "Documents", "Downloads", "Desktop", "Movies"}


class Problem(Exception):
    pass


def database_key():
    key = os.environ.get("RB_DB_KEY")
    if key:
        return key
    try:
        from pyrekordbox.masterdb.database import BLOB
        from pyrekordbox.utils import deobfuscate
        return deobfuscate(BLOB)
    except ImportError:
        raise Problem("No database key. Install pyrekordbox or set RB_DB_KEY.")


def rekordbox_running():
    result = subprocess.run(["pgrep", "-x", "rekordbox"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode not in (0, 1):
        raise Problem("Cannot confirm rekordbox is closed.")
    return result.returncode == 0


def fingerprint(files):
    result = []
    for file in files:
        try:
            info = file.stat()
            result.append((info.st_size, info.st_mtime_ns, info.st_ino))
        except FileNotFoundError:
            result.append(None)
    return result


def copy_database(library, target):
    """Copy the database with its write-ahead log, which can hold the latest edits."""
    source = library / "master.db"
    if not source.is_file():
        raise Problem("No master.db in the selected library.")
    files = [source, library / "master.db-wal"]
    before = fingerprint(files)
    for file, info in zip(files, before):
        if info:
            shutil.copyfile(file, target / file.name)
    if fingerprint(files) != before:
        raise Problem("The library changed while it was copied. Close rekordbox and retry.")
    return target / "master.db"


def open_database(file, key):
    try:
        from sqlcipher3 import dbapi2 as sqlite
    except ImportError:
        raise Problem("sqlcipher3 is missing. Run: python3 -m pip install pyrekordbox")
    db = sqlite.connect(str(file))
    try:
        db.execute("PRAGMA key = '" + key.replace("'", "''") + "'")
        db.execute("SELECT count(*) FROM sqlite_master").fetchone()
        db.execute("PRAGMA query_only = ON")
    except sqlite.DatabaseError:
        db.close()
        raise Problem("Cannot unlock master.db. The key or the database format does not match.")
    db.row_factory = sqlite.Row
    return db


def rows(db, sql):
    try:
        return [dict(row) for row in db.execute(sql)]
    except Exception as error:
        raise Problem(f"Unexpected database structure: {error}")


def is_file(path):
    # Streaming entries use service identifiers. Beatport ones start with a slash.
    return bool(path) and path.startswith("/") and not path.startswith("/v4/catalog/")


def read_library(db):
    live = "coalesce({0}.rb_local_deleted, 0) = 0"
    tracks = rows(db, """
        SELECT c.ID, c.FolderPath, c.Title, c.BPM, c.Length, c.TrackNo, c.DiscNo, c.BitRate, c.SampleRate,
               c.FileSize, c.ReleaseYear, c.Rating, c.Commnt, c.StockDate, c.AnalysisDataPath,
               a.Name AS Artist, r.Name AS Remixer, al.Name AS Album, g.Name AS Genre,
               l.Name AS Label, k.ScaleName AS Tonality
        FROM djmdContent c
        LEFT JOIN djmdArtist a ON a.ID = c.ArtistID
        LEFT JOIN djmdArtist r ON r.ID = c.RemixerID
        LEFT JOIN djmdAlbum al ON al.ID = c.AlbumID
        LEFT JOIN djmdGenre g ON g.ID = c.GenreID
        LEFT JOIN djmdLabel l ON l.ID = c.LabelID
        LEFT JOIN djmdKey k ON k.ID = c.KeyID
        WHERE """ + live.format("c") + " ORDER BY c.ID")
    cues = rows(db, "SELECT q.ContentID, q.InMsec, q.OutMsec, q.Kind, q.Comment FROM djmdCue q WHERE "
                + live.format("q") + " ORDER BY q.ContentID, q.InMsec, q.ID")
    playlists = rows(db, "SELECT p.ID, p.Seq, p.Name, p.Attribute, p.ParentID FROM djmdPlaylist p WHERE "
                     + live.format("p") + " ORDER BY p.Seq, p.ID")
    songs = rows(db, "SELECT s.PlaylistID, s.ContentID FROM djmdSongPlaylist s WHERE "
                 + live.format("s") + " ORDER BY s.PlaylistID, s.TrackNo, s.ID")
    return tracks, cues, playlists, songs


def music_folders(paths):
    """Suggest separate folders for RB Sync: the first specific folder below a disk or home."""
    folders, loose = Counter(), 0
    for path in paths:
        parts = PurePosixPath(path).parts[1:-1]
        depth = 2 if parts[:1] in (("Volumes",), ("Users",)) else 0
        if parts[:1] == ("Users",) and len(parts) > depth and parts[depth] in SHARED:
            depth += 1
        if len(parts) > depth:
            folders["/" + "/".join(parts[:depth + 1])] += 1
        else:
            # Never suggest a whole disk, home or shared folder.
            loose += 1
    return folders, loose


def beatgrid(file):
    """Return (seconds, bpm, beat) wherever the tempo changes."""
    try:
        data = file.read_bytes()
    except OSError:
        return []
    if data[:4] != b"PMAI" or len(data) < 12:
        return []
    offset = struct.unpack_from(">I", data, 4)[0]
    while 12 <= offset <= len(data) - 12:
        kind, header, length = struct.unpack_from(">4sII", data, offset)
        if length < 12 or offset + length > len(data):
            return []
        if kind == b"PQTZ":
            if header != 24 or length < 24:
                return []
            count = struct.unpack_from(">I", data, offset + 20)[0]
            if 24 + count * 8 > length:
                return []
            result = []
            for index in range(count):
                beat, tempo, time = struct.unpack_from(">HHI", data, offset + 24 + index * 8)
                if not result or result[-1][1] != tempo / 100:
                    result.append((time / 1000, tempo / 100, beat))
            return result
        offset += length
    return []


def hot_cue_slot(kinds):
    """Kind 0 is a memory cue. Some libraries number hot cues 1-3 and 5-9 and leave out 4."""
    skips = 4 not in kinds and any(kind > 4 for kind in kinds)
    return lambda kind: -1 if kind == 0 else kind - 2 if skips and kind > 4 else kind - 1


def clean(value):
    text = "" if value is None else str(value)
    return "".join(c for c in text if c in "\t\n\r" or 0x20 <= ord(c) < 0xD800
                   or 0xE000 <= ord(c) <= 0xFFFD or ord(c) >= 0x10000)


def build_xml(library, tracks, cues, playlists, songs):
    root = ET.Element("DJ_PLAYLISTS", Version="1.0.0")
    ET.SubElement(root, "PRODUCT", Name=MARK, Version="prototype", Company=MARK)
    collection = ET.SubElement(root, "COLLECTION", Entries=str(len(tracks)))
    stats = Counter()
    by_track = {}
    for cue in cues:
        by_track.setdefault(cue["ContentID"], []).append(cue)
    slot = hot_cue_slot({cue["Kind"] or 0 for cue in cues})
    # XML track keys are numbers. Renumber everything if a library uses other IDs.
    numeric = all(str(track["ID"]).isdigit() for track in tracks)
    ids = {}
    share = library / "share"
    for number, track in enumerate(tracks, 1):
        key = ids[track["ID"]] = str(track["ID"] if numeric else number)
        values = {
            "TrackID": key, "Name": track["Title"], "Artist": track["Artist"], "Remixer": track["Remixer"],
            "Album": track["Album"], "Genre": track["Genre"], "Label": track["Label"],
            "Tonality": track["Tonality"], "Comments": track["Commnt"], "Size": track["FileSize"],
            "TotalTime": track["Length"], "TrackNumber": track["TrackNo"], "DiscNumber": track["DiscNo"],
            "Year": track["ReleaseYear"], "BitRate": track["BitRate"], "SampleRate": track["SampleRate"],
            "DateAdded": (track["StockDate"] or "")[:10], "Rating": (track["Rating"] or 0) * 51,
            "AverageBpm": f"{(track['BPM'] or 0) / 100:.2f}",
            "Location": "file://localhost" + quote(track["FolderPath"], safe="/"),
        }
        node = ET.SubElement(collection, "TRACK", {k: clean(v) for k, v in values.items() if v not in (None, "")})
        analysis = (track["AnalysisDataPath"] or "").lstrip("/")
        grid = beatgrid(share / analysis) if analysis and ".." not in Path(analysis).parts else []
        stats["grids"] += bool(grid)
        for start, bpm, beat in grid:
            ET.SubElement(node, "TEMPO", Inizio=f"{start:.3f}", Bpm=f"{bpm:.2f}", Metro="4/4", Battito=str(beat))
        for cue in by_track.get(track["ID"], []):
            start, end = cue["InMsec"], cue["OutMsec"]
            if start is None or start < 0:
                continue
            loop = end is not None and end > start
            mark = {"Name": clean(cue["Comment"]), "Type": "4" if loop else "0", "Start": f"{start / 1000:.3f}"}
            if loop:
                mark["End"] = f"{end / 1000:.3f}"
            mark["Num"] = str(slot(cue["Kind"] or 0))
            ET.SubElement(node, "POSITION_MARK", mark)
            stats["cues"] += 1

    members = {}
    for song in songs:
        members.setdefault(song["PlaylistID"], []).append(song["ContentID"])
    children = {}
    for playlist in playlists:
        children.setdefault(playlist["ParentID"] or "root", []).append(playlist)
    top = ET.SubElement(ET.SubElement(root, "PLAYLISTS"), "NODE", Type="0", Name="ROOT")
    visited = 0

    def add(parent, node, trail):
        nonlocal visited
        count = 0
        for item in children.get(parent, []):
            if item["ID"] in trail:
                continue
            visited += 1
            name = clean(item["Name"])
            if item["Attribute"] == 1:
                folder = ET.SubElement(node, "NODE", Type="0", Name=name)
                add(item["ID"], folder, trail | {item["ID"]})
            elif item["Attribute"] == 0:
                entries = [ids[c] for c in members.get(item["ID"], []) if c in ids]
                stats["playlists"] += 1
                stats["left out"] += len(members.get(item["ID"], [])) - len(entries)
                child = ET.SubElement(node, "NODE", Name=name, Type="1", KeyType="0", Entries=str(len(entries)))
                for entry in entries:
                    ET.SubElement(child, "TRACK", Key=entry)
            else:
                # Smart playlists store rules, not their current tracks.
                stats["smart"] += 1
                continue
            count += 1
        node.set("Count", str(count))

    add("root", top, frozenset())
    stats["unreachable"] = len(playlists) - visited
    return ET.ElementTree(root), stats


def write_xml(tree, target):
    if target.exists() or target.is_symlink():
        try:
            product = ET.parse(target).getroot().find("PRODUCT")
        except (ET.ParseError, OSError):
            product = None
        if target.is_symlink() or product is None or product.get("Name") != MARK:
            raise Problem("The XML target exists and was not written by RB Sync. Choose another name.")
    handle, name = tempfile.mkstemp(prefix=".RB-", suffix=".xml", dir=target.parent)
    try:
        with os.fdopen(handle, "wb") as file:
            tree.write(file, encoding="UTF-8", xml_declaration=True)
        os.chmod(name, 0o644)
        os.replace(name, target)
    except BaseException:
        os.unlink(name)
        raise


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("library", type=Path, help="rekordbox folder containing master.db")
    parser.add_argument("--xml", type=Path, help="write a rekordbox XML, e.g. rekordbox.xml in a synced media folder")
    args = parser.parse_args(arguments)
    library = args.library.expanduser().resolve()
    target = args.xml and args.xml.expanduser().absolute()
    if target:
        if not target.parent.is_dir():
            raise Problem("The folder for the XML does not exist.")
        if library in [target.parent.resolve(), *target.parent.resolve().parents]:
            raise Problem("Choose an XML location outside the rekordbox library.")
    if rekordbox_running():
        raise Problem("Close rekordbox first.")
    with tempfile.TemporaryDirectory(prefix="rb-read-") as work:
        db = open_database(copy_database(library, Path(work)), database_key())
        try:
            tracks, cues, playlists, songs = read_library(db)
        finally:
            db.close()

    local = [track for track in tracks if is_file(track["FolderPath"])]
    print(f"{len(local)} tracks with a file, {len(tracks) - len(local)} streaming or without an absolute path")
    folders, loose = music_folders(track["FolderPath"] for track in local)
    names = Counter(PurePosixPath(folder).name.lower() for folder in folders)
    print("Suggested music folders:")
    for folder, count in folders.most_common():
        notes = [] if os.path.isdir(folder) else ["not on this Mac"]
        if names[PurePosixPath(folder).name.lower()] > 1:
            notes.append("name used twice, RB Sync needs unique names")
        print(f"  {folder} · {count} tracks" + "".join(" · " + note for note in notes))
    if loose:
        print(f"  {loose} tracks sit directly on a disk, in home or in a folder like Music. Move them into a subfolder.")
    if target:
        tree, stats = build_xml(library, local, cues, playlists, songs)
        write_xml(tree, target)
        print(f"XML written: {stats['playlists']} playlists, {stats['cues']} cues, "
              f"beatgrids for {stats['grids']} of {len(local)} tracks")
        for key, text in [("smart", "smart playlists skipped, they only store rules"),
                          ("left out", "playlist entries left out, no local file or deleted"),
                          ("unreachable", "playlists without a valid parent folder skipped")]:
            if stats[key]:
                print(f"  {stats[key]} {text}")


if __name__ == "__main__":
    try:
        main()
    except Problem as problem:
        sys.exit(f"Error: {problem}")
