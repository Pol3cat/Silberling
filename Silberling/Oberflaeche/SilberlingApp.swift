import SwiftUI

@main
struct SilberlingApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Silberling", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 940, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutButton()
            }
            CommandMenu("CD") {
                Button("CD auslesen") { model.rip() }
                    .keyboardShortcut("r").disabled(!model.canRip)
                Button("Nach Namen suchen …") { model.showsSearch = true }
                    .keyboardShortcut("f").disabled(model.toc == nil || model.isRipping)
                Button("Titeldaten erneut suchen") { model.searchMetadata() }
                    .disabled(model.toc == nil || model.isRipping)
                Divider()
                Button("CD neu einlesen") { model.loadDisc() }
                    .disabled(model.drive == nil || model.isRipping)
                Button("Auswerfen") { model.eject() }
                    .keyboardShortcut("e").disabled(model.drive == nil || model.isRipping)
                #if DEBUG
                Divider()
                Button("Test-CD laden") { model.loadDemo() }.disabled(model.isRipping)
                #endif
            }
        }

        Window("Über Silberling", id: "about") { AboutView() }
            .windowResizability(.contentSize)

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
