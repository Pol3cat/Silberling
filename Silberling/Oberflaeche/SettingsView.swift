import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            OutputSettings().tabItem { Label("Ausgabe", systemImage: "music.note") }
            NameSettings().tabItem { Label("Dateinamen", systemImage: "textformat") }
            DriveSettings().tabItem { Label("Laufwerk", systemImage: "opticaldisc") }
            DataSettings().tabItem { Label("Titeldaten", systemImage: "tag") }
        }
        .frame(width: 560, height: 480)
    }
}

private struct OutputSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Formate") {
                ForEach(OutputFormat.allCases) { f in
                    Toggle(isOn: Binding(
                        get: { model.settings.formats.contains(f) },
                        set: { on in if on { model.settings.formats.insert(f) } else { model.settings.formats.remove(f) } })) {
                        Text(f.name)
                        Text(f == .mp3 ? "Verlustbehaftet, läuft auf praktisch jedem Player"
                             : f.isLossless ? "Verlustfrei" : "Verlustbehaftet, kleinere Dateien")
                    }
                }
                Picker("AAC-Qualität", selection: $model.settings.aacBitrate) {
                    ForEach([128, 192, 256, 320], id: \.self) { Text("\($0) kBit/s").tag($0) }
                }
                Picker("MP3-Qualität", selection: $model.settings.mp3Bitrate) {
                    Text("Variabel (V0)").tag(0)
                    ForEach([192, 256, 320], id: \.self) { Text("\($0) kBit/s").tag($0) }
                }
            }
            Section("Zusätzliche Dateien") {
                Toggle("Cuesheet schreiben", isOn: $model.settings.writeCue)
                Toggle("Pausen zwischen den Titeln ermitteln", isOn: $model.settings.detectGaps)
                    .disabled(!model.settings.writeCue)
                Toggle("Protokoll schreiben", isOn: $model.settings.writeLog)
                Toggle("Wiedergabeliste (M3U8) schreiben", isOn: $model.settings.writePlaylist)
            }
            Section {
                Toggle("CD nach dem Auslesen auswerfen", isOn: $model.settings.ejectWhenDone)
            }
        }
        .formStyle(.grouped)
    }
}

private struct NameSettings: View {
    @EnvironmentObject var model: AppModel

    private func example(_ template: String, compilation: Bool) -> String {
        var a = AlbumInfo()
        a.title = "Beispielalbum"
        a.artist = compilation ? "Verschiedene Interpreten" : "Beispielband"
        a.year = "1998"
        a.genre = "Rock"
        let t = TrackInfo(number: 3, start: 0, end: 1, title: "Beispieltitel", artist: "Beispielband")
        return FileNamer(album: a, trackCount: 12).path(template: template, track: t) + ".flac"
    }

    var body: some View {
        Form {
            Section("Alben") {
                TextField("Muster", text: $model.settings.template)
                Text(example(model.settings.template, compilation: false)).foregroundStyle(.secondary)
            }
            Section("Sampler") {
                TextField("Muster", text: $model.settings.compilationTemplate)
                Text(example(model.settings.compilationTemplate, compilation: true)).foregroundStyle(.secondary)
            }
            Section("Platzhalter") {
                Text("""
                %n  Titelnummer        %t  Titel
                %a  Interpret          %A  Albuminterpret
                %T  Album              %y  Jahr
                %g  Genre              %D  CD-Nummer
                """)
                .font(.system(.body, design: .monospaced))
                Text("Ein Schrägstrich legt einen Unterordner an. Bei mehreren Formaten bekommt jedes seinen eigenen Ordner.")
                    .foregroundStyle(.secondary)
                Button("Standard wiederherstellen") {
                    model.settings.template = RipSettings().template
                    model.settings.compilationTemplate = RipSettings().compilationTemplate
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DriveSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Lesen") {
                Picker("Modus", selection: $model.settings.mode) {
                    ForEach(RipMode.allCases) { Text($0.name).tag($0) }
                }
                Stepper("Höchstens \(model.settings.maxRetries) Wiederholungen", value: $model.settings.maxRetries, in: 5...200, step: 5)
                    .disabled(model.settings.mode == .fast)
                Toggle(isOn: $model.settings.useC2) {
                    Text("C2-Fehlermeldungen des Laufwerks nutzen")
                    Text("Ausschalten, falls ein Laufwerk auch bei sauberen CDs ständig Fehler meldet.")
                }
                Picker("Geschwindigkeit", selection: $model.settings.speed) {
                    Text("Maximal").tag(0)
                    ForEach([4, 8, 16, 24, 32], id: \.self) { Text("\($0)x").tag($0) }
                }
            }
            Section("AccurateRip") {
                Toggle(isOn: $model.settings.useAccurateRip) {
                    Text("Ergebnis mit AccurateRip vergleichen")
                    Text("Vergleicht Prüfsummen mit den Auslesungen anderer Nutzer.")
                }
                Toggle("Zweiten Durchgang überspringen, wenn bestätigt", isOn: $model.settings.skipSecondPass)
                    .disabled(!model.settings.useAccurateRip || model.settings.mode == .fast)
            }
            Section("Lese-Offset") {
                if let d = model.drive, !d.isDemo {
                    LabeledContent("Laufwerk", value: d.label)
                    LabeledContent("Laut AccurateRip-Liste", value: model.listedOffset(for: d).map { "\($0) Samples" } ?? "nicht gefunden")
                    Toggle("Wert aus der Liste verwenden", isOn: $model.settings.automaticOffset)
                    TextField("Eigener Wert (Samples)", value: Binding(
                        get: { model.settings.manualOffsets[d.key] },
                        set: { v in model.settings.manualOffsets[d.key] = v.map { min(max($0, -2940), 2940) } }), format: .number)
                    HStack {
                        Button("Mit eingelegter CD ermitteln") { model.calibrate() }
                            .disabled(model.toc == nil || model.isRipping || model.isCalibrating)
                        if model.isCalibrating { ProgressView().controlSize(.small) }
                    }
                    if !model.message.isEmpty { Text(model.message).foregroundStyle(.secondary) }
                } else {
                    Text("Lege eine CD ein, um den Offset deines Laufwerks zu sehen.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DataSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.settings.useMusicBrainz) {
                    Text("Titeldaten automatisch bei MusicBrainz suchen")
                    Text("Übertragen werden Kennung und Titellängen der CD. Ohne genauen Treffer gilt CD-Text, falls vorhanden.")
                }
            }
            Section {
                TextField("Kontaktadresse", text: $model.settings.musicBrainzContact, prompt: Text("E-Mail- oder Webadresse"))
            } header: {
                Text("Kontakt für MusicBrainz")
            } footer: {
                Text("Freiwillig. MusicBrainz bittet Programme um eine Kontaktadresse. Sie wird bei jeder Abfrage mitgesendet, aber nur an MusicBrainz.")
                    .foregroundStyle(.secondary)
            }
            Section("Cover") {
                Toggle("In die Musikdateien einbetten", isOn: $model.settings.embedCover)
                Toggle("Zusätzlich als Bilddatei im Albumordner speichern", isOn: $model.settings.saveCoverFile)
            }
        }
        .formStyle(.grouped)
    }
}
