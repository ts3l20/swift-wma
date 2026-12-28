// SPDX-License-Identifier: LGPL-2.1-or-later

#if canImport(AVFAudio)
import AVFAudio

extension PCMAudio {
    /// A 32-bit float buffer, one channel after the other, for `AVAudioEngine`.
    /// Keeps the sample rate and channel order. Each sample is divided by 32768.
    /// Returns nil if there are no samples or the buffer cannot be created.
    public func makeBuffer() -> AVAudioPCMBuffer? {
        guard frameCount > 0,
              let frameLength = AVAudioFrameCount(exactly: frameCount),
              let format = AVAudioFormat(
                standardFormatWithSampleRate: Double(sampleRate),
                channels: AVAudioChannelCount(channelCount)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength),
              let channels = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = frameLength
        for channel in 0..<channelCount {
            for frame in 0..<frameCount {
                channels[channel][frame] = Float(samples[frame * channelCount + channel]) / 32768
            }
        }
        return buffer
    }
}
#endif
