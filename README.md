# Silberling

![Silberling](Silberling-Logo/Silberling-Logo-hell.png)

Silberling liest Musik-CDs auf dem Mac aus und speichert sie als FLAC, Apple Lossless, AAC, MP3, WAV oder AIFF. Beschädigte Stellen werden mehrfach gelesen und verglichen.

## Was die App kann

- **Sicheres Auslesen:** Jeder Titel wird zweimal gelesen und Sektor für Sektor verglichen. Abweichende Sektoren werden wiederholt gelesen, bis drei Lesungen übereinstimmen. Gelingt das nicht, stehen sie im Protokoll.
- **AccurateRip:** Prüfsummen werden mit den Auslesungen anderer Nutzer verglichen. Den Lese-Offset des Laufwerks holt die App aus der AccurateRip-Liste oder ermittelt ihn mit einer eingelegten CD.
- **Titeldaten und Cover:** von MusicBrainz, Apple Music und Deezer, dazu CD-Text. Alles lässt sich von Hand ändern.
- **Ausgabe:** einzelne Titel oder eine Datei mit Cuesheet, mehrere Formate gleichzeitig, eigene Muster für Dateinamen.

## Voraussetzungen

- Mac mit macOS 15 oder neuer
- CD-Laufwerk mit „Accurate Stream“ (praktisch alle Laufwerke seit etwa 2000)

## Selbst bauen

1. `Silberling.xcodeproj` in Xcode öffnen.
2. Auf „Run“ klicken.
3. Fragt macOS nach dem Zugriff auf ein Wechselmedium, auf „Erlauben“ klicken.

Ohne CD-Laufwerk lässt sich die Debug-Version über das Menü *CD › Test-CD laden* ausprobieren.

## Internet und Datenschutz

| Dienst | Was gesendet wird | Wann |
|---|---|---|
| MusicBrainz | Kennung und Titellängen der CD, Suchtext, freiwillig eine Kontaktadresse | beim Einlegen (abschaltbar) und bei der Suche |
| Cover Art Archive | Kennung des Albums | nach einem Treffer bei MusicBrainz |
| Apple Music, Deezer | Suchtext oder Interpret und Album | bei der Suche und wenn ein Cover fehlt |
| AccurateRip | Kennung der CD | beim Auslesen (abschaltbar) |

Musik verlässt den Mac nicht.

## Aufbau

- `Silberling/Kern` – C-Code: Laufwerkszugriff, Prüfsummen, FLAC-Encoder, Anbindung von LAME
- `Silberling/Lame` – MP3-Encoder LAME 3.100
- `Silberling/Logik` – Inhaltsverzeichnis, sicheres Lesen, AccurateRip, Titelsuche, Dateiformate, Cuesheet, Protokoll
- `Silberling/Mac` – Laufwerkserkennung, Apple-Encoder, App-Zustand
- `Silberling/Oberflaeche` – SwiftUI

## Fremder Code und Dienste

- [LAME 3.100](https://lame.sourceforge.io) steht unter der LGPL, der Text liegt in `Silberling/Lame/LAME-Lizenz.txt`. Der Quelltext ist unverändert, nur `config.h` stammt aus diesem Projekt.
- AccurateRip ist ein Dienst von Illustrate. Wer eine kommerzielle Fassung anbieten will, sollte dort vorher eine Genehmigung einholen.

Silberling ist ein eigenständiges Programm und steht in keiner Verbindung zu XLD oder den genannten Diensten.

Bitte nur CDs auslesen, bei denen du das darfst.

## Rechte

© 2026 C.Cordes. Alle Rechte vorbehalten.

Für den eigenen Code von Silberling gibt es keine Lizenz. Der Quelltext ist einsehbar. Wer ihn weitergeben, verändern oder in eigenen Projekten verwenden möchte, braucht vorher eine Erlaubnis.

Für den eigenen Gebrauch darf Silberling verändert und zur Fehlersuche bei solchen Änderungen untersucht werden, soweit die LGPL das für LAME verlangt.

Ausgenommen ist LAME unter `Silberling/Lame`. Dafür gilt die LGPL, und die Rechte, die sie einräumt, bleiben unberührt.
