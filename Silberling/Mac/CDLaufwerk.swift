import Foundation
import DiskArbitration

struct Drive: Identifiable, Equatable {
    var bsdName: String                       // z. B. "disk4"
    var vendor = ""
    var model = ""
    var revision = ""
    var isDemo = false
    var id: String { bsdName }
    var label: String {
        let s = [vendor, model].filter { !$0.isEmpty }.joined(separator: " ")
        return s.isEmpty ? "CD-Laufwerk" : s
    }
    /// Schlüssel für gespeicherte Offsets
    var key: String { "\(vendor)|\(model)" }
}

/// Meldet eingelegte und ausgeworfene CDs.
final class DriveMonitor {
    private var session: DASession?
    var onChange: ([Drive]) -> Void = { _ in }
    private var drives: [Drive] = [] { didSet { onChange(drives) } }

    func start() {
        guard session == nil, let s = DASessionCreate(kCFAllocatorDefault) else { return }
        session = s
        let match = [kDADiskDescriptionMediaKindKey as String: "IOCDMedia",
                     kDADiskDescriptionMediaWholeKey as String: true] as CFDictionary
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(s, match, { disk, context in
            guard let context else { return }
            Unmanaged<DriveMonitor>.fromOpaque(context).takeUnretainedValue().appeared(disk)
        }, context)
        DARegisterDiskDisappearedCallback(s, match, { disk, context in
            guard let context else { return }
            Unmanaged<DriveMonitor>.fromOpaque(context).takeUnretainedValue().disappeared(disk)
        }, context)
        DASessionSetDispatchQueue(s, DispatchQueue.main)
    }

    private func appeared(_ disk: DADisk) {
        guard let c = DADiskGetBSDName(disk) else { return }
        let info = DADiskCopyDescription(disk) as? [String: Any] ?? [:]
        func text(_ k: CFString) -> String {
            (info[k as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
        }
        let d = Drive(bsdName: String(cString: c), vendor: text(kDADiskDescriptionDeviceVendorKey),
                      model: text(kDADiskDescriptionDeviceModelKey), revision: text(kDADiskDescriptionDeviceRevisionKey))
        drives = drives.filter { $0.id != d.id } + [d]
    }

    private func disappeared(_ disk: DADisk) {
        guard let c = DADiskGetBSDName(disk) else { return }
        let name = String(cString: c)
        drives = drives.filter { $0.id != name }
    }
}

enum Tool {
    @discardableResult
    static func run(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Das echte Laufwerk.
final class CDDevice: SectorReader {
    private let fd: Int32
    private let audioBytes = 2352
    private let c2Bytes = 294
    private(set) var supportsC2 = false

    init(drive: Drive, useC2: Bool = false, speed: Int = 0) throws {
        let path = "/dev/r" + drive.bsdName
        var f = sb_cd_open(path)
        if f == -EBUSY {
            // macOS hat die CD als Volume aktiviert und gibt sie nicht frei.
            _ = try? Tool.run("/usr/sbin/diskutil", ["unmountDisk", drive.bsdName])
            f = sb_cd_open(path)
        }
        guard f >= 0 else {
            if f == -EACCES || f == -EPERM {
                throw RipError.drive("macOS verweigert den Zugriff auf das Laufwerk. Bitte die CD auswerfen und erneut einlegen.")
            }
            throw RipError.drive("Das Laufwerk lässt sich nicht öffnen: \(String(cString: strerror(-f)))")
        }
        fd = f
        _ = sb_cd_set_speed(fd, speed == 0 ? 0xFFFF : UInt16(speed * 176))
        if useC2 {
            var probe = [UInt8](repeating: 0, count: audioBytes + c2Bytes)
            supportsC2 = sb_cd_read_audio_c2(fd, 0, 1, &probe) == Int32(probe.count)
        }
    }

    deinit { sb_cd_close(fd) }

    func read(lba: Int, count: Int, into buffer: UnsafeMutablePointer<UInt8>, c2: inout [Bool]) throws {
        guard lba >= 0 else { throw RipError.drive("Ungültige Position") }
        if supportsC2 {
            let step = audioBytes + c2Bytes
            var raw = [UInt8](repeating: 0, count: count * step)
            try expect(sb_cd_read_audio_c2(fd, UInt32(lba), UInt32(count), &raw), raw.count)
            raw.withUnsafeBufferPointer { p in
                for k in 0..<count {
                    memcpy(buffer + k * audioBytes, p.baseAddress! + k * step, audioBytes)
                    c2[k] = p[(k * step + audioBytes)..<((k + 1) * step)].contains { $0 != 0 }
                }
            }
        } else {
            try expect(sb_cd_read_audio(fd, UInt32(lba), UInt32(count), buffer), count * audioBytes)
        }
    }

    func readSubQ(lba: Int, count: Int) throws -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: count * 16)
        try expect(sb_cd_read_subq(fd, UInt32(lba), UInt32(count), &raw), raw.count)
        return raw
    }

    private func expect(_ result: Int32, _ bytes: Int) throws {
        if result < 0 { throw RipError.drive("Lesefehler: \(String(cString: strerror(-result)))") }
        if Int(result) != bytes { throw RipError.drive("Das Laufwerk hat zu wenige Daten geliefert.") }
    }

    private func tocData(format: UInt8) -> [UInt8]? {
        var raw = [UInt8](repeating: 0, count: 8192)
        let n = sb_cd_read_toc(fd, format, &raw, UInt16(raw.count))
        return n >= 4 ? raw : nil
    }

    func readTOC() throws -> DiscTOC {
        guard let raw = tocData(format: 2), let toc = DiscTOC(fullTOC: raw) else {
            throw RipError.drive("Das Inhaltsverzeichnis der CD ist nicht lesbar.")
        }
        return toc
    }

    func readCDText() -> CDText { tocData(format: 5).map { CDText(raw: $0) } ?? CDText() }

    func readMCN() -> String {
        var out = [CChar](repeating: 0, count: 14)
        guard sb_cd_read_mcn(fd, &out) > 0 else { return "" }
        let s = String(cString: out)
        return s.count == 13 && s.allSatisfy(\.isNumber) && s.contains { $0 != "0" } ? s : ""
    }

    func readISRC(track: Int) -> String {
        var out = [CChar](repeating: 0, count: 13)
        guard sb_cd_read_isrc(fd, UInt8(track), &out) > 0 else { return "" }
        let s = String(cString: out).uppercased()
        return s.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil ? s : ""
    }
}

#if DEBUG
/// Simulierte CD zum Ausprobieren ohne Laufwerk (Menü "CD" → "Test-CD laden").
final class DemoCD: SectorReader {
    let supportsC2 = false
    static let toc = DiscTOC(tracks: [0, 900, 1950].enumerated().map {
        TOCTrack(number: $0.offset + 1, lba: $0.element, control: 0, session: 1)
    }, leadOuts: [1: 3000])
    private var damagedReads = 0

    func read(lba: Int, count: Int, into buffer: UnsafeMutablePointer<UInt8>, c2: inout [Bool]) throws {
        usleep(4000)
        buffer.withMemoryRebound(to: Int16.self, capacity: count * 1176) { p in
            for i in 0..<count * samplesPerSector {
                let n = lba * samplesPerSector + i
                let t = Double(n) / 44100
                let note = [262.0, 330, 392, 523][(n / 11025) % 4]
                let v = sin(t * note * 2 * .pi) * 6000 * exp(-Double(n % 11025) / 5000)
                p[2 * i] = Int16(v)
                p[2 * i + 1] = Int16(v * 0.8)
            }
            // Ein "Kratzer" in Titel 2, der sich nach einigen Versuchen lesen lässt
            if (lba..<(lba + count)).contains(1200) {
                damagedReads += 1
                if damagedReads % 2 == 1 { p[(1200 - lba) * 1176 + 7] = Int16(damagedReads) }
            }
        }
    }

    func readSubQ(lba: Int, count: Int) throws -> [UInt8] {
        (lba..<(lba + count)).flatMap { s -> [UInt8] in
            let gap = s >= 1800 && s < 1950
            let track: UInt8 = s >= 1800 ? 3 : s >= 900 ? 2 : 1
            return [1, track, gap ? 0 : 1] + [UInt8](repeating: 0, count: 13)
        }
    }
}
#endif
