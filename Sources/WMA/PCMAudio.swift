// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation

/// Decoded sound.
public struct PCMAudio: Sendable {
    public let sampleRate: Int
    public let channelCount: Int
    /// Stereo order: left, right, left, right.
    public let samples: [Int16]

    /// `samples.count == frameCount * channelCount`
    public var frameCount: Int { samples.count / channelCount }

    /// Seconds.
    public var duration: Double { Double(frameCount) / Double(sampleRate) }

    /// A complete WAV file in memory. This is a second copy of the samples.
    public func wavData() -> Data {
        let byteCount = samples.count * 2
        var wav = Data(capacity: 44 + byteCount)
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + byteCount))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(channelCount))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * channelCount * 2))
        append(UInt16(channelCount * 2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(byteCount))
        samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        return wav
    }
}
