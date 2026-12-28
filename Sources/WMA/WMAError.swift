// SPDX-License-Identifier: LGPL-2.1-or-later

public enum WMAError: Error, Hashable, Sendable {
    /// The data is not an ASF (WMA container) file.
    case notASF
    /// The format number, such as 0x0162 for WMA Pro.
    case unsupportedCodec(UInt16)
    case unsupportedFeature(WMAUnsupportedFeature)
    /// The file is damaged or incomplete.
    case corruptData
    /// The samples exceed the limit given to `WMAFile.decode(maxPCMBytes:)`.
    case outputTooLarge
}

/// Cases can be added until version 1.0.
public enum WMAUnsupportedFeature: Hashable, Sendable {
    case sampleRate(Int)
    case channelCount(Int)
    case noiseCoding
    case nonVLCExponents
    case encrypted
    case noAudioStream
    case multipleAudioStreams
}
