"""Test rekordbox_read.py with a synthetic encrypted library. Needs pyrekordbox for the table layout."""
import contextlib
import io
import os
from pathlib import Path, PurePosixPath
import struct
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

import rekordbox_read as reader

KEY = "synthetic-test-key"
HOME = str(PurePosixPath("/", "Users", "dj"))


def analysis(beats):
    grid = struct.pack(">4sIIIII", b"PQTZ", 24, 24 + 8 * len(beats), 0, 0x80000, len(beats))
    grid += b"".join(struct.pack(">HHI", *beat) for beat in beats)
    path = struct.pack(">4sIII", b"PPTH", 16, 20, 4) + b"\0a\0\0"
    return struct.pack(">4sII", b"PMAI", 28, 28 + len(path) + len(grid)) + bytes(16) + path + grid


class ReaderTest(unittest.TestCase):
    def setUp(self):
        from pyrekordbox.masterdb import models
        from sqlalchemy import create_engine
        from sqlalchemy.schema import CreateTable
        from sqlcipher3 import dbapi2 as sqlite
        work = tempfile.TemporaryDirectory(prefix="rb-read-test-")
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.library, self.media = self.root / "Library", self.root / "Media"
        self.library.mkdir()
        self.media.mkdir()
        self.db = sqlite.connect(str(self.library / "master.db"))
        self.addCleanup(self.db.close)
        self.db.execute(f"PRAGMA key = '{KEY}'")
        self.db.execute("PRAGMA journal_mode = WAL")
        engine = create_engine("sqlite://")
        for table in models.Base.metadata.sorted_tables:
            self.db.execute(str(CreateTable(table).compile(engine)))
        self.db.commit()
        for patch in [mock.patch.dict(os.environ, RB_DB_KEY=KEY),
                      mock.patch.object(reader, "rekordbox_running", return_value=False)]:
            patch.start()
            self.addCleanup(patch.stop)

    def add(self, table, **values):
        columns = {row[1]: row for row in self.db.execute(f"PRAGMA table_info({table})")}
        values.setdefault("rb_local_deleted", 0)
        for name, row in columns.items():
            if row[3] and name not in values:
                values[name] = "" if "CHAR" in row[2] else 0
        names = ", ".join(values)
        self.db.execute(f"INSERT INTO {table} ({names}) VALUES ({', '.join('?' * len(values))})", list(values.values()))
        self.db.commit()

    def run_reader(self, *arguments):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            reader.main([str(self.library), *map(str, arguments)])
        return output.getvalue()

    def fill(self):
        self.add("djmdArtist", ID="7", Name="Ä & <Artist>")
        self.add("djmdKey", ID="3", ScaleName="Am")
        self.add("djmdContent", ID="1", FolderPath="/Volumes/DJ/Tracks/House/Söng #1 100%.mp3", Title="One",
                 ArtistID="7", KeyID="3", BPM=12850, Length=300, Rating=4, AnalysisDataPath="/PIONEER/USBANLZ/1/ANLZ0000.DAT")
        self.add("djmdContent", ID="2", FolderPath=HOME + "/Music/Sets/two.wav", Title="Two")
        self.add("djmdContent", ID="3", FolderPath="tidal:tracks:1", Title="Stream")
        self.add("djmdContent", ID="4", FolderPath="/Volumes/DJ/Tracks/gone.mp3", Title="Gone", rb_local_deleted=1)
        file = self.library / "share/PIONEER/USBANLZ/1/ANLZ0000.DAT"
        file.parent.mkdir(parents=True)
        file.write_bytes(analysis([(1, 12850, 100), (2, 12850, 567), (3, 13000, 1034)]))
        self.add("djmdCue", ID="1", ContentID="1", InMsec=1500, OutMsec=-1, Kind=0, Comment="Intro")
        self.add("djmdCue", ID="2", ContentID="1", InMsec=2000, OutMsec=4000, Kind=1, Comment="Loop")
        self.add("djmdCue", ID="3", ContentID="1", InMsec=9000, OutMsec=-1, Kind=5)
        self.add("djmdPlaylist", ID="10", Name="Gigs", Attribute=1, ParentID="root", Seq=1)
        self.add("djmdPlaylist", ID="11", Name="Friday", Attribute=0, ParentID="10", Seq=1)
        self.add("djmdPlaylist", ID="12", Name="Smart", Attribute=4, ParentID="root", Seq=2)
        self.add("djmdPlaylist", ID="13", Name="Orphan", Attribute=0, ParentID="99", Seq=1)
        for number, content in enumerate(["2", "1", "3", "4"], 1):
            self.add("djmdSongPlaylist", ID=str(number), PlaylistID="11", ContentID=content, TrackNo=number)

    def test_folders_and_xml(self):
        self.fill()
        before = {f: f.read_bytes() for f in self.library.rglob("*") if f.is_file()}
        self.assertGreater((self.library / "master.db-wal").stat().st_size, 0)
        target = self.media / "rekordbox.xml"
        output = self.run_reader("--xml", target)
        self.assertEqual(before, {f: f.read_bytes() for f in self.library.rglob("*") if f.is_file()})
        self.assertIn("2 tracks with a file, 1 streaming", output)
        self.assertIn("/Volumes/DJ/Tracks · 1 tracks", output)
        self.assertIn(HOME + "/Music/Sets · 1 tracks", output)
        for text in ["1 playlists, 3 cues, beatgrids for 1 of 2", "1 smart playlists", "2 playlist entries",
                     "1 playlists without"]:
            self.assertIn(text, output)
        self.assertNotIn(KEY, output)

        root = ET.parse(target).getroot()
        first, second = root.findall("COLLECTION/TRACK")
        self.assertEqual(first.get("Location"), "file://localhost/Volumes/DJ/Tracks/House/S%C3%B6ng%20%231%20100%25.mp3")
        self.assertEqual([first.get(k) for k in ["Artist", "Tonality", "AverageBpm", "Rating"]],
                         ["Ä & <Artist>", "Am", "128.50", "204"])
        self.assertEqual([(t.get("Inizio"), t.get("Bpm"), t.get("Battito")) for t in first.findall("TEMPO")],
                         [("0.100", "128.50", "1"), ("1.034", "130.00", "3")])
        self.assertEqual([(m.get("Type"), m.get("Start"), m.get("End"), m.get("Num")) for m in first.findall("POSITION_MARK")],
                         [("0", "1.500", None, "-1"), ("4", "2.000", "4.000", "0"), ("0", "9.000", None, "3")])
        friday = root.find("PLAYLISTS/NODE/NODE[@Name='Gigs']/NODE[@Name='Friday']")
        self.assertEqual([t.get("Key") for t in friday], ["2", "1"])
        self.assertEqual(friday.get("Entries"), "2")
        self.assertEqual(root.find("PLAYLISTS/NODE").get("Count"), "1")

        # pyrekordbox reads the same file independently. It drops the leading slash on macOS paths.
        from pyrekordbox.rbxml import RekordboxXml
        parsed = RekordboxXml(target)
        self.assertEqual(parsed.get_track(0)["Location"], "Volumes/DJ/Tracks/House/Söng #1 100%.mp3")
        self.assertEqual(parsed.get_playlist("Gigs", "Friday").get_tracks(), [2, 1])

        self.run_reader("--xml", target)
        target.write_text("<DJ_PLAYLISTS><PRODUCT Name='rekordbox'/></DJ_PLAYLISTS>")
        with self.assertRaisesRegex(reader.Problem, "not written by RB Sync"):
            self.run_reader("--xml", target)

    def test_refuses_unsafe_input(self):
        with self.assertRaisesRegex(reader.Problem, "outside"):
            self.run_reader("--xml", self.library / "rekordbox.xml")
        with mock.patch.dict(os.environ, RB_DB_KEY="wrong"), self.assertRaisesRegex(reader.Problem, "unlock"):
            self.run_reader()
        with mock.patch.object(reader, "rekordbox_running", return_value=True), \
                self.assertRaisesRegex(reader.Problem, "Close"):
            self.run_reader()
        copy = reader.shutil.copyfile

        def edited(source, target):
            copy(source, target)
            with open(source, "ab") as file:
                file.write(b"x")
        with mock.patch.object(reader.shutil, "copyfile", edited), self.assertRaisesRegex(reader.Problem, "changed"):
            self.run_reader()

    def test_folder_suggestions(self):
        folders, loose = reader.music_folders([
            "/Volumes/DJ/Tracks/A/1.mp3", "/Volumes/DJ/Tracks/2.mp3", "/Volumes/DJ/3.mp3",
            HOME + "/Music/4.mp3", HOME + "/Music/Sets/5.mp3", HOME + "/Beats/6.mp3", HOME + "/7.mp3", "/8.mp3"])
        self.assertEqual(folders, {"/Volumes/DJ/Tracks": 2, HOME + "/Music/Sets": 1, HOME + "/Beats": 1})
        self.assertEqual(loose, 4)

    def test_beatgrid_and_hot_cues(self):
        file = self.media / "ANLZ0000.DAT"
        data = analysis([(1, 12000, 0)])
        for damaged in [b"", b"PMAI", data[:-4], data[:40]]:
            file.write_bytes(damaged)
            self.assertEqual(reader.beatgrid(file), [])
        self.assertEqual([reader.hot_cue_slot({0, 1, 5, 9})(k) for k in [0, 1, 3, 5, 9]], [-1, 0, 2, 3, 7])
        self.assertEqual([reader.hot_cue_slot({1, 4, 5})(k) for k in [1, 4, 5, 8]], [0, 3, 4, 7])


if __name__ == "__main__":
    unittest.main()
