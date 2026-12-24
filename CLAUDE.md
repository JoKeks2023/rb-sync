# RB Sync · Einstieg für Claude Code

Antworte auf Deutsch. Lies zuerst `handoff.md`, `V1.md` und `TWO-MAC-TEST.md`. Prüfe mit `git status -sb` und `git log -3 --oneline` den aktuellen Stand. Die App liegt im Worktree `codex/v1-prep`. Der übergeordnete Website-Checkout enthält fremde Änderungen. Lass ihn und seine Build-Verzeichnisse intakt.

## Arbeitsweise

- Ausschließlich Xcode MCP für Builds und Tests. Bestehende Verbindung und Workspace wiederverwenden. Projekt `RBSync.xcodeproj`, Scheme `RBSync`, Ziel My Mac. Bei fehlender Freigabe den konkreten Blocker melden. Keine Ausweichlösung über Xcode CLI oder SwiftPM.
- Nur synthetische Testdaten in isolierten temporären Verzeichnissen. Keine echten Libraries, SSDs, Freigaben oder USB-Sticks lesen, ändern oder trennen. Hardwaretests separat mit dem Nutzer koordinieren.
- macOS 12 als Mindestversion erhalten. Zielsysteme sind macOS 13.7.7 und 27. Kompakte native SwiftUI-Oberfläche und Menüleisten-App beibehalten.
- Vor jedem Commit, Push und Merge die Privacy-Prüfungen in `CONTRIBUTING.md` durchführen, einschließlich `.githooks/check`, Prüfung der gestagten Änderungen und Commit-Identität. Erlaubt sind GitHub-Noreply-Adressen und die lokal in `rbsync.allowedEmail` eingetragenen. Solche Adressen nie in Dateien oder Commit-Nachrichten schreiben. Keine privaten Pfade, Medien, Logs, Signaturen oder Zugangsdaten ins Repo.
- Aktuell lokale v1-Vorbereitung. Keine Veröffentlichung, kein Push oder Merge, keine Installation ohne neuen Auftrag. Änderungen an fremden Dateien erhalten.

- Der Release-Build ist am 22.12.2026 freigegeben und erstellt worden. Installation, Push und Veröffentlichung brauchen eine eigene Freigabe. Kleine temporäre Disk-Images für die Tests sind seit dem 22.12.2026 erlaubt. Danach aushängen und löschen.
- App nur über das geteilte Scheme starten. Es setzt `RB_SYNC_PROFILE=Development`. Ohne diese Variable öffnet die App das echte Setup.

## Nächster vorgeschlagener Entwicklungsauftrag

Die Musikpfadprüfung ist umgesetzt. Sofern der Nutzer keine andere Priorität setzt:

1. Nach Freigabe den universellen Release Candidate bauen und prüfen. Ablauf in `handoff.md`, Abschnitt „Build the release candidate“.
2. Die offenen Handtests der Pfadprüfung aus `TWO-MAC-TEST.md` mit synthetischen Daten durchführen.
3. Hardwaretests aus `V1.md` mit dem Nutzer koordinieren.

Der letzte geprüfte Quellstand ist 1.0.0 (8): 99 Tests, 98 bestanden, 1 übersprungen (braucht eine echte externe SSD). Der Nutzer hat 1.0.0 (7) installiert und dabei eine falsche Namenssperre für exFAT gefunden, behoben in (8). Der Publish auf die echte SSD muss mit (8) wiederholt werden. Die exFAT-Korrektur ist auf einem Disk-Image geprüft, nicht auf einer echten SSD. Der gemeldete exFAT-Platzfehler aus 0.2.1, der Zwei-Mac-Test und das inkrementelle USB-Update im rekordbox Sync Manager sind offen. Nicht als erfolgreich getestet ausgeben.
