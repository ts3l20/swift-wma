// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation

/// A WMA file whose header has been read and checked.
public struct WMAFile: Sendable {
    /// 1 GiB: about 101 minutes of 44.1 kHz stereo.
    public static let defaultMaxPCMBytes = 1 << 30

    private static let maxWAVPCMBytes = Int(clamping: UInt32.max) - 36

    public let format: WMAFormat
    private let bytes: [UInt8]
    private let info: ASFStreamInfo

    /// Reads the header and checks the declared audio format.
    /// Keeps `data` for decoding. `decode()` can still fail if a packet is damaged.
    public init(data: Data) throws(WMAError) {
        bytes = Array(data)
        info = try ASFStreamInfo(header: bytes)
        format = WMAFormat(
            sampleRate: info.sampleRate,
            channelCount: info.channels,
            bitRate: info.avgBytesPerSec * 8
        )
        guard (1...2).contains(info.channels) else {
            throw .unsupportedFeature(.channelCount(info.channels))
        }
        guard info.sampleRate == 44100 else {
            throw .unsupportedFeature(.sampleRate(info.sampleRate))
        }
        guard info.encodeOpt & 1 != 0 else { throw .unsupportedFeature(.nonVLCExponents) }
        guard !format.usesNoiseCoding else { throw .unsupportedFeature(.noiseCoding) }
    }

    /// Decodes the whole file. This is slow work: call it off the main thread.
    /// Throws `outputTooLarge` if the samples need more than `maxPCMBytes`,
    /// or more than a WAV file can hold. A negative limit counts as 0.
    ///
    /// Microsoft's encoder adds a block of delay (2048 frames) at the start. If the sound is
    /// one or two blocks longer than the header declares, the first block is removed.
    /// A larger difference means that the declared duration is wrong, and nothing is removed.
    /// The header alone cannot prove that the delay is there: if its duration is one or two
    /// blocks too short, the first block of real sound is removed (46 ms).
    public func decode(maxPCMBytes: Int = WMAFile.defaultMaxPCMBytes) throws(WMAError) -> PCMAudio {
        let maxDelaySampleCount = 2048 * info.channels
        let maxSampleCount = max(0, min(maxPCMBytes, Self.maxWAVPCMBytes)) / 2
        let decoder = WMAv2Decoder(
            info: info, maxSampleCount: maxSampleCount + maxDelaySampleCount)
        var samples = [Int16]()
        try forEachSuperframe(in: bytes, info: info) { superframe throws(WMAError) in
            try decoder.decodeSuperframe(superframe, pcmOut: &samples)
        }
        try decoder.appendLastOverlap(to: &samples)
        guard !samples.isEmpty else { throw .corruptData }
        if let duration = info.declaredDuration {
            let samplesPerFrame = decoder.frameLen * info.channels
            let declaredFrames = (duration * Double(info.sampleRate) / Double(decoder.frameLen)).rounded()
            let extraFrames = Double(samples.count / samplesPerFrame) - declaredFrames
            if declaredFrames > 0, (1...2).contains(extraFrames) {
                samples.removeFirst(samplesPerFrame)
            }
        }
        guard samples.count <= maxSampleCount else { throw .outputTooLarge }
        return PCMAudio(
            sampleRate: format.sampleRate, channelCount: format.channelCount, samples: samples)
    }
}

public struct WMAFormat: Hashable, Sendable {
    /// Samples per second, such as 44100.
    public let sampleRate: Int
    /// 1 or 2.
    public let channelCount: Int
    /// Bits per second.
    public let bitRate: Int

    var usesNoiseCoding: Bool {
        let bitsPerSample = Double(bitRate) / Double(channelCount * sampleRate)
        return bitsPerSample * (channelCount == 2 ? 1.6 : 1) < 0.61
    }
}
