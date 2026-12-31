import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.toc == nil {
                EmptyDiscView().frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    AlbumHeader()
                    Divider()
                    SelectionBar()
                    TrackTable()
                    Divider()
                    BottomBar()
                }
            }
            Divider()
            VersionLine()
        }
        .toolbar {
            if model.drives.count > 1 {
                ToolbarItem(placement: .navigation) {
                    Picker("Laufwerk", selection: $model.selectedDrive) {
                        ForEach(model.drives) { Text($0.label).tag(Optional($0.id)) }
                    }
                    .disabled(model.isRipping)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if model.isSearching { ProgressView().controlSize(.small) }
                Button { model.showsSearch = true } label: { Label("Nach Namen suchen", systemImage: "magnifyingglass") }
                    .help("Album nach Namen suchen")
                    .disabled(model.toc == nil || model.isRipping)
                Button { model.eject() } label: { Label("Auswerfen", systemImage: "eject") }
                    .help("CD auswerfen")
                    .disabled(model.drive == nil || model.isRipping)
                SettingsLink { Label("Einstellungen", systemImage: "gearshape") }
                    .help("Einstellungen")
            }
        }
        .sheet(isPresented: $model.showsSearch) { SearchSheet() }
        .alert("Das hat nicht geklappt", isPresented: Binding(
            get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorText ?? "")
        }
    }
}

struct EmptyDiscView: View {
    @EnvironmentObject var model: AppModel
    @State private var isSlow = false

    var body: some View {
        if model.isLoading {
            VStack(spacing: 14) {
                ProgressView("CD wird eingelesen …")
                if isSlow {
                    Text("Fragt macOS gerade, ob Silberling auf ein Wechselmedium zugreifen darf? Dann bitte auf „Erlauben“ klicken.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                isSlow = false
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !Task.isCancelled { isSlow = true }
            }
        } else {
            ContentUnavailableView {
                VStack(spacing: 18) {
                    AppLogo(iconSize: 104, font: .system(size: 46))
                    Text("Keine Audio-CD")
                }
            } description: {
                Text(model.drive == nil ? "Lege eine Musik-CD in dein Laufwerk ein."
                                        : "Die CD in „\(model.drive!.label)“ konnte nicht gelesen werden.")
            } actions: {
                if model.drive != nil { Button("Erneut versuchen") { model.loadDisc() } }
            }
        }
    }
}

struct AlbumHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 6) {
                CoverView()
                if model.cover == nil {
                    Button("Cover suchen") { model.searchCover() }
                        .controlSize(.small)
                        .disabled(model.album.title.isEmpty || model.isRipping || model.isSearching)
                        .help("Sucht bei Apple Music und Deezer nach den eingetragenen Namen")
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                if model.releases.count > 1 {
                    Picker("Ausgabe", selection: Binding(
                        get: { model.chosenRelease ?? "" },
                        set: { id in if let r = model.releases.first(where: { $0.id == id }) { model.apply(r) } })) {
                        ForEach(model.releases) { r in
                            Text("\(r.album.title) (\(r.detail))").tag(r.id)
                        }
                    }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Album").gridColumnAlignment(.trailing)
                        TextField("Albumtitel", text: $model.album.title)
                    }
                    GridRow {
                        Text("Interpret")
                        TextField("Interpret", text: $model.album.artist)
                    }
                    GridRow {
                        Text("Jahr")
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            TextField("Jahr", text: $model.album.year).frame(width: 70)
                            Text("Genre").padding(.leading, 8)
                            TextField("Genre", text: $model.album.genre)
                            Text("CD").padding(.leading, 8)
                            TextField("Nr.", value: $model.album.discNumber, format: .number).frame(width: 40)
                            Text("von")
                            TextField("Anzahl", value: $model.album.discCount, format: .number).frame(width: 40)
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                Toggle("Sampler mit verschiedenen Interpreten", isOn: $model.album.isCompilation)
            }
            .disabled(model.isRipping)
        }
        .padding(18)
    }
}

struct CoverView: View {
    @EnvironmentObject var model: AppModel
    @State private var isTargeted = false

    var body: some View {
        Button { model.chooseCover() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                if let d = model.cover, let image = NSImage(data: d) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.title)
                        Text("Cover hierher ziehen\noder klicken").font(.caption).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: isTargeted ? 3 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cover auswählen")
        .contextMenu {
            Button("Cover suchen") { model.searchCover() }.disabled(model.album.title.isEmpty)
            Button("Bilddatei wählen …") { model.chooseCover() }
            if model.cover != nil { Button("Cover entfernen") { model.cover = nil } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first, u.isFileURL else { return false }
            model.setCover(from: u)
            return true
        } isTargeted: { isTargeted = $0 }
        .disabled(model.isRipping)
    }
}

/// Kästchen zum An- und Abwählen aller Titel
struct SelectionBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack {
            Toggle(sources: $model.tracks, isOn: \.selected) { Text("Alle Titel") }
                .toggleStyle(.checkbox)
                .help("Alle Titel an- oder abwählen")
                .disabled(model.isRipping || model.settings.singleImage)
            Spacer()
            Text(model.settings.singleImage ? "Die ganze CD wird ausgelesen"
                 : "\(model.tracks.filter(\.selected).count) von \(model.tracks.count) Titeln ausgewählt")
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

struct TrackTable: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Table($model.tracks) {
            TableColumn("") { $t in
                Toggle("Titel \(t.number) auslesen", isOn: $t.selected)
                    .labelsHidden()
                    .disabled(model.isRipping || model.settings.singleImage)
            }
            .width(24)
            TableColumn("Nr.") { $t in Text("\(t.number)").monospacedDigit() }
                .width(30)
            TableColumn("Titel") { $t in
                TextField("Titel \(t.number)", text: $t.title).disabled(model.isRipping)
            }
            TableColumn("Interpret") { $t in
                TextField(model.album.artist.isEmpty ? "Interpret" : model.album.artist, text: $t.artist)
                    .disabled(model.isRipping)
            }
            TableColumn("Länge") { $t in
                Text(timeString(sectors: t.sectors)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(50)
            TableColumn("Status") { $t in StateView(state: model.states[t.number] ?? .idle) }
                .width(min: 200, ideal: 240)
        }
    }
}

struct StateView: View {
    var state: TrackState

    var body: some View {
        switch state {
        case .idle: Text("")
        case .waiting: Text("Wartet").foregroundStyle(.secondary)
        case .working(let f, let text):
            HStack(spacing: 8) {
                ProgressView(value: min(max(f, 0), 1)).frame(width: 70)
                Text(text).lineLimit(1).foregroundStyle(.secondary)
            }
            .help(text)
        case .done(let text, let verdict):
            Label(text, systemImage: verdict == .perfect ? "checkmark.seal.fill"
                  : verdict == .good ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(verdict == .warning ? Color.orange : Color.green)
                .lineLimit(1)
                .help(text)
        }
    }
}

struct BottomBar: View {
    @EnvironmentObject var model: AppModel

    private var formatText: String {
        let names = OutputFormat.allCases.filter(model.settings.formats.contains).map(\.name)
        return names.isEmpty ? "Kein Format" : names.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Menu(formatText) {
                    ForEach(OutputFormat.allCases) { f in
                        Toggle(f.name, isOn: Binding(
                            get: { model.settings.formats.contains(f) },
                            set: { on in
                                if on { model.settings.formats.insert(f) } else { model.settings.formats.remove(f) }
                            }))
                    }
                }
                .fixedSize()
                .help("Ausgabeformate – mehrere sind möglich")
                Picker("Ausgabe", selection: $model.settings.singleImage) {
                    Text("Einzelne Titel").tag(false)
                    Text("Eine Datei mit Cuesheet").tag(true)
                }
                .labelsHidden()
                .fixedSize()
                Button { model.chooseFolder() } label: {
                    Label(model.settings.outputFolder.isEmpty ? "Zielordner wählen …"
                          : (model.settings.outputFolder as NSString).lastPathComponent, systemImage: "folder")
                        .lineLimit(1)
                }
                .help(model.settings.outputFolder.isEmpty ? "Zielordner wählen" : model.settings.outputFolder)
                Spacer()
            }
            .disabled(model.isRipping)

            if let d = model.drive, model.settings.useAccurateRip, model.offset(for: d) == nil {
                Label("Der Lese-Offset von „\(d.label)“ ist unbekannt. AccurateRip kann die Titel erst bestätigen, wenn er eingestellt ist (Einstellungen › Laufwerk).",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                if model.isRipping {
                    ProgressView(value: model.overallProgress).frame(maxWidth: 260)
                    Text(model.overallProgress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Text(model.message).foregroundStyle(.secondary).lineLimit(2)
                if model.chosenRelease == nil, !model.isRipping, !model.isSearching, model.resultFolder == nil {
                    Button("Nach Namen suchen …") { model.showsSearch = true }
                }
                Spacer()
                if let u = model.logFile { Button("Protokoll") { NSWorkspace.shared.open(u) } }
                if let u = model.resultFolder {
                    Button("Im Finder zeigen") { NSWorkspace.shared.open(u) }
                }
                if model.isRipping {
                    Button("Abbrechen", role: .cancel) { model.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("CD auslesen") { model.rip() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canRip)
                }
            }
        }
        .padding(16)
    }
}

struct SearchSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?

    private var selected: ReleaseCandidate? {
        model.searchResults.first { $0.id == selection } ?? model.searchResults.first(where: \.fitsLengths)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Album suchen").font(.headline)
            HStack {
                TextField("Name des Albums oder Hörspiels", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.searchByName() }
                Button("Suchen") { model.searchByName() }
                    .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty || model.isNameSearching)
            }
            List(model.searchResults, selection: $selection) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.album.title).lineLimit(1)
                        Text([r.album.artist, r.detail, r.source].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    let text = "\(r.fittingTracks) von \(r.tracks.count) Längen passen"
                    if r.fitsLengths {
                        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Text(text).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
                .tag(r.id)
            }
            .overlay {
                if model.isNameSearching && model.searchResults.isEmpty { ProgressView("Suche läuft …") }
            }
            HStack {
                Text(model.searchNote).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Abbrechen", role: .cancel) { model.showsSearch = false }.keyboardShortcut(.cancelAction)
                Button("Übernehmen") { if let selected { model.choose(selected) } }
                    .disabled(selected == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 420)
        .onChange(of: model.searchResults) { _, list in
            let best = list.first(where: \.fitsLengths)?.id
            DispatchQueue.main.async { selection = best }        // erst nach dem Aufbau der Liste
        }
    }
}
