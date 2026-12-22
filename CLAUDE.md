# RB Sync · Einstieg für Claude Code

Antworte auf Deutsch. Lies zuerst `handoff.md`, `V1.md` und den Abschnitt „Absolute paths before launch“ in `TWO-MAC-TEST.md`. Prüfe mit `git status -sb` und `git log -3 --oneline` den aktuellen Stand. Die App liegt im Worktree `codex/v1-prep`. Der übergeordnete Website-Checkout enthält fremde Änderungen. Lass ihn und seine Build-Verzeichnisse intakt.

## Arbeitsweise

- Ausschließlich Xcode MCP für Builds und Tests. Bestehende Verbindung und Workspace wiederverwenden. Projekt `RBSync.xcodeproj`, Scheme `RBSync`, Ziel My Mac. Bei fehlender Freigabe den konkreten Blocker melden. Keine Ausweichlösung über Xcode CLI oder SwiftPM.
- Nur synthetische Testdaten in isolierten temporären Verzeichnissen. Keine echten Libraries, SSDs, Freigaben oder USB-Sticks lesen, ändern oder trennen. Hardwaretests separat mit dem Nutzer koordinieren.
- macOS 12 als Mindestversion erhalten. Zielsysteme sind macOS 13.7.7 und 27. Kompakte native SwiftUI-Oberfläche und Menüleisten-App beibehalten.
- Vor jedem Commit, Push und Merge die Privacy-Prüfungen in `CONTRIBUTING.md` durchführen, einschließlich `.githooks/check`, Prüfung der gestagten Änderungen und GitHub-Noreply-Identität. Keine privaten Pfade, Medien, Logs, Signaturen oder Zugangsdaten ins Repo.
- Aktuell lokale v1-Vorbereitung. Keine Veröffentlichung, kein Push oder Merge, keine Installation ohne neuen Auftrag. Änderungen an fremden Dateien erhalten.

## Nächster vorgeschlagener Entwicklungsauftrag

Sofern der Nutzer keine andere Priorität setzt, die Prüfung absoluter Musikpfade vor dem Start von rekordbox umsetzen. Ausgangspunkt ist `Sources/App/Desktop.swift`. Folge `launch`, dem Online- und Offline-Pfad bis zu `openApplication`. Die Prüfung gehört nach erfolgreicher Synchronisation bzw. Offline-Prüfung und vor den App-Start. Die Pfade der beiden Macs und die tatsächlichen Track-Referenzen getrennt bewerten.

1. Zunächst die verfügbaren, unterstützten Datenquellen klären. Nur lesend prüfen. Ein aktueller XML-Export kann als eigene Quelle dienen. Den Umfang und die Aktualität transparent ausweisen. Keine Datenbankänderungen oder automatische Verschiebungen.
2. Fehlende Dateien, falsche Pfade, nicht verbundene Volumes und nicht prüfbare Referenzen getrennt ausweisen. Keine Erfolgsmeldung bei fehlender Quelle. Gleiche Dateinamen allein belegen keine Übereinstimmung. Private Pfade gehören nicht in Diagnoseprotokolle oder öffentliche Snapshots.
3. Die synthetische Testmatrix in `TWO-MAC-TEST.md` nutzen. Online- und Offline-Start prüfen, Traktor-Launcher erhalten. Xcode-MCP-Tests, verbleibende Grenzen und Änderungen in der Übergabe festhalten.

Der letzte geprüfte App-Stand ist 0.2.4 (6), Commit `dca8fd1`, 62/62 Tests. Der reale exFAT-Fehler, der Zwei-Mac-Test und das inkrementelle USB-Update im rekordbox Sync Manager sind offen. Nicht als erfolgreich getestet ausgeben.
