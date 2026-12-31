import AppKit
import SwiftUI

/// Version, Kontakt und das Fenster "Über Silberling".
@MainActor
enum AppInfo {
    /// Bei jeder neuen Version von Hand anpassen.
    static let releaseDate = "31.12.2026"
    static let author = "C.Cordes"
    static let mail = "info@pol3cat.de"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static func writeMail() {
        var link = URLComponents()
        link.scheme = "mailto"
        link.path = mail
        link.queryItems = [URLQueryItem(name: "subject", value: "Silberling \(version)")]
        if let url = link.url { NSWorkspace.shared.open(url) }
    }
}

/// App-Symbol mit zweifarbigem Schriftzug
struct AppLogo: View {
    let iconSize: CGFloat
    let font: Font

    var body: some View {
        HStack(spacing: iconSize * 0.12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Text("Silber")
                Text("ling").foregroundStyle(Color.accentColor)
            }
            .font(font)
            .fontWeight(.bold)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Zeile unten rechts im Hauptfenster
struct VersionLine: View {
    var body: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("Version \(AppInfo.version) · \(AppInfo.releaseDate) ·").foregroundStyle(.secondary)
            Button("© by \(AppInfo.author)") { AppInfo.writeMail() }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .help("Mail an \(AppInfo.mail) schreiben")
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

struct AboutButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Button("Über Silberling") { openWindow(id: "about") } }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            AppLogo(iconSize: 84, font: .system(size: 36))
            Text("Version \(AppInfo.version) vom \(AppInfo.releaseDate)").foregroundStyle(.secondary)
            Text("Liest Musik-CDs sicher aus.")
            Button("© by \(AppInfo.author)") { AppInfo.writeMail() }
                .buttonStyle(.link)
                .help("Mail an \(AppInfo.mail) schreiben")
            Text("Titeldaten: MusicBrainz, Apple Music, Deezer\nPrüfung: AccurateRip · MP3-Encoder: LAME 3.100 (LGPL)")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(width: 420)
    }
}
