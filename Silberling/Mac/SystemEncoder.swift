import AudioToolbox
import Foundation

/// ALAC und AAC über die Encoder von macOS
enum SystemEncoder {
    static func encode(_ format: OutputFormat, pcm: Data, tags: TagSet, url: URL, settings: RipSettings) throws {
        switch format {
        case .alac:
            try writeM4A(pcm: pcm, url: url, aacBitrate: nil)
            try MP4Tagger.write(tags, to: url)
        case .aac:
            try writeM4A(pcm: pcm, url: url, aacBitrate: settings.aacBitrate * 1000)
            try MP4Tagger.write(tags, to: url)
        case .flac, .mp3, .wav, .aiff:
            throw RipError.encoder("Falscher Encoder für \(format.name).")
        }
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw RipError.encoder("\(what) fehlgeschlagen (Fehler \(status)).") }
    }

    private static func writeM4A(pcm: Data, url: URL, aacBitrate: Int?) throws {
        var target = AudioStreamBasicDescription()
        target.mSampleRate = 44100
        target.mChannelsPerFrame = 2
        if aacBitrate != nil {
            target.mFormatID = kAudioFormatMPEG4AAC
        } else {
            target.mFormatID = kAudioFormatAppleLossless
            target.mFormatFlags = kAppleLosslessFormatFlag_16BitSourceData
            target.mFramesPerPacket = 4096
        }
        var source = AudioStreamBasicDescription(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)

        var created: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &target, nil,
                                            AudioFileFlags.eraseFile.rawValue, &created), "Anlegen der M4A-Datei")
        guard let file = created else { throw RipError.encoder("Die M4A-Datei wurde nicht angelegt.") }
        var open = true
        defer { if open { ExtAudioFileDispose(file) } }

        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &source), "Einrichten des Encoders")
        if let aacBitrate {
            var converter: AudioConverterRef?
            var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
            try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter), "Zugriff auf den AAC-Encoder")
            if let converter {
                var rate = UInt32(aacBitrate)
                try check(AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, 4, &rate), "Einstellen der Bitrate")
                var quality = UInt32(kAudioConverterQuality_Max)
                _ = AudioConverterSetProperty(converter, kAudioConverterCodecQuality, 4, &quality)
                var config: UnsafeRawPointer?
                try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig,
                                                  UInt32(MemoryLayout<UnsafeRawPointer?>.size), &config), "Übernehmen der Bitrate")
            }
        }

        let frames = pcm.count / 4
        try pcm.withUnsafeBytes { raw in
            var position = 0
            while position < frames {
                let n = min(65536, frames - position)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(n * 4),
                    mData: UnsafeMutableRawPointer(mutating: raw.baseAddress! + position * 4)))
                try check(ExtAudioFileWrite(file, UInt32(n), &list), "Codieren")
                position += n
            }
        }
        open = false
        try check(ExtAudioFileDispose(file), "Abschließen der M4A-Datei")
    }
}
