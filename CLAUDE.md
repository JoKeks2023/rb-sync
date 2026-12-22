# RB Sync · Einstieg für Claude Code

Antworte auf Deutsch. Lies zuerst `handoff.md`, `V1.md` und `TWO-MAC-TEST.md`. Prüfe mit `git status -sb` und `git log -3 --oneline` den aktuellen Stand. Die App liegt im Worktree `codex/v1-prep`. Der übergeordnete Website-Checkout enthält fremde Änderungen. Lass ihn und seine Build-Verzeichnisse intakt.

## Arbeitsweise

- Ausschließlich Xcode MCP für Builds und Tests. Bestehende Verbindung und Workspace wiederverwenden. Projekt `RBSync.xcodeproj`, Scheme `RBSync`, Ziel My Mac. Bei fehlender Freigabe den konkreten Blocker melden. Keine Ausweichlösung über Xcode CLI oder SwiftPM.
- Nur synthetische Testdaten in isolierten temporären Verzeichnissen. Keine echten Libraries, SSDs, Freigaben oder USB-Sticks lesen, ändern oder trennen. Hardwaretests separat mit dem Nutzer koordinieren.
- macOS 12 als Mindestversion erhalten. Zielsysteme sind macOS 13.7.7 und 27. Kompakte native SwiftUI-Oberfläche und Menüleisten-App beibehalten.
- Vor jedem Commit, Push und Merge die Privacy-Prüfungen in `CONTRIBUTING.md` durchführen, einschließlich `.githooks/check`, Prüfung der gestagten Änderungen und GitHub-Noreply-Identität. Keine privaten Pfade, Medien, Logs, Signaturen oder Zugangsdaten ins Repo.
- Aktuell lokale v1-Vorbereitung. Keine Veröffentlichung, kein Push oder Merge, keine Installation ohne neuen Auftrag. Änderungen an fremden Dateien erhalten.

- Keine Disk-Images anlegen oder mounten und keinen Release-Build starten, solange der Nutzer das nicht neu freigibt (beides am 22.12.2026 abgelehnt).
- App nur über das geteilte Scheme starten. Es setzt `RB_SYNC_PROFILE=Development`. Ohne diese Variable öffnet die App das echte Setup.

## Nächster vorgeschlagener Entwicklungsauftrag

Die Musikpfadprüfung ist umgesetzt. Sofern der Nutzer keine andere Priorität setzt:

1. Nach Freigabe den universellen Release Candidate bauen und prüfen. Ablauf in `handoff.md`, Abschnitt „Build the release candidate“.
2. Die offenen Handtests der Pfadprüfung aus `TWO-MAC-TEST.md` mit synthetischen Daten durchführen.
3. Hardwaretests aus `V1.md` mit dem Nutzer koordinieren.

Der letzte geprüfte Quellstand ist 1.0.0 (7), Commit `73d7fc1`: 95 Tests, 89 bestanden, 6 übersprungen (Disk-Images). Ein installierbares 1.0.0-Paket existiert nicht, das letzte Paket ist 0.2.4 (6). Die exFAT-Korrektur ist nur simuliert geprüft. Der gemeldete exFAT-Platzfehler aus 0.2.1, der Zwei-Mac-Test und das inkrementelle USB-Update im rekordbox Sync Manager sind offen. Nicht als erfolgreich getestet ausgeben.
