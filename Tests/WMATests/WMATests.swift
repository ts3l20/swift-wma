// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation
import Testing

#if canImport(AVFAudio)
import AVFAudio
#endif

@testable import WMA

func fixture(_ name: String) throws -> Data {
    let folder = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    return try Data(contentsOf: folder.appendingPathComponent(name))
}

func decode(_ data: Data) throws -> PCMAudio {
    try WMAFile(data: data).decode()
}

func sine(_ frequency: Double, amplitude: Double, at frame: Int) -> Double {
    amplitude * sin(2 * .pi * frequency * Double(frame) / 44100)
}

/// Signal-to-noise ratio in decibels.
func quality(of samples: some Collection<Double>, against source: some Collection<Double>) -> Double {
    let signal = source.reduce(0) { $0 + $1 * $1 }
    let noise = zip(samples, source).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
    return 10 * log10(signal / noise)
}

let filePropertiesGUID = Data([0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11,
                               0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])

/// Changes the play duration in the ASF header. Nil means unknown.
func settingDuration(_ seconds: Double?, in data: Data) throws -> Data {
    let start = try #require(data.range(of: filePropertiesGUID)).lowerBound
    let preroll = data[(start + 80)..<(start + 88)].reversed().reduce(0.0) { $0 * 256 + Double($1) }
    let ticks = seconds.map { UInt64((($0 + preroll / 1000) * 1e7).rounded()) } ?? 0
    var changed = data
    changed.replaceSubrange((start + 64)..<(start + 72), with: withUnsafeBytes(of: ticks.littleEndian, Array.init))
    return changed
}

@Suite struct DecodingTests {
    @Test func stereoMatchesSourceInBothChannels() throws {
        let file = try WMAFile(data: fixture("stereo.wma"))
        #expect(file.format == WMAFormat(sampleRate: 44100, channelCount: 2, bitRate: 128000))
        let audio = try file.decode()
        #expect(audio.samples.count == audio.frameCount * 2)
        #expect(audio.duration == Double(audio.frameCount) / 44100)

        try #require(audio.frameCount == 22528)
        // FFmpeg's encoder writes no block after the last one, so the last block is incomplete.
        let completeFrames = audio.frameCount - 2048
        for (channel, tone) in [(440.0, 0.2), (710.0, 0.3)].enumerated() {
            let decoded = (0..<audio.frameCount).map { Double(audio.samples[$0 * 2 + channel]) / 32768 }
            let source = (0..<completeFrames).map { sine(tone.0, amplitude: tone.1, at: $0) }
            #expect(quality(of: decoded.prefix(completeFrames), against: source) > 40)
            #expect(quality(of: decoded[(completeFrames - 1000)..<completeFrames], against: source.suffix(1000)) > 40)
            #expect(decoded.suffix(2048).contains { abs($0) > tone.1 / 2 })
        }
    }

    @Test func stereoMatchesFFmpeg() throws {
        let samples = try decode(fixture("stereo.wma")).samples
        let expected = try fixture("stereo.ffmpeg.s16le").withUnsafeBytes {
            $0.bindMemory(to: Int16.self).map(Int16.init(littleEndian:))
        }
        // FFmpeg 9.1 drops the first 2048 frames.
        let overlapping = samples.dropFirst(2048 * 2)
        #expect(overlapping.count == expected.count)
        #expect(zip(overlapping, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func pipedFFmpegOutput() throws {
        let data = try fixture("piped.wma")
        try #require(data.suffix(12).prefix(2) == Data("$E".utf8))
        let expected = try decode(fixture("stereo.wma")).samples
        #expect(try decode(data).samples == expected)
        #expect(try decode(data.dropLast(12)).samples == expected)

        let marker = data.suffix(12)
        let markerInPadding = data.dropLast(24) + marker
        #expect(try decode(markerInPadding).samples == expected)
        #expect(try decode(markerInPadding + marker).samples == expected)

        var otherTrailer = data
        otherTrailer[data.count - 11] = 0x46
        for damaged in [data.dropLast(1), data.dropLast(13), data + Data([0]), otherTrailer] {
            #expect(throws: WMAError.corruptData) { try decode(damaged) }
        }
        let packetWithMarkerOnly = data.dropLast(13) + data.suffix(12)
        #expect(throws: WMAError.corruptData) { try decode(packetWithMarkerOnly) }
    }

    @Test func videoStreamIsSkipped() throws {
        let data = try fixture("with-video.wmv")
        #expect(try ASFStreamInfo(header: Array(data)).streamNumbers.count == 2)
        #expect(try decode(data).samples == decode(fixture("stereo.wma")).samples)
    }

    @Test func leadingSilenceKeepsItsLength() throws {
        let immediate = try decode(fixture("immediate.wma"))
        let delayed = try decode(fixture("delayed.wma"))
        #expect(immediate.frameCount == delayed.frameCount)
        let firstLoudFrame = try #require(delayed.samples.firstIndex { abs(Int($0)) > 4000 })
        #expect(abs(firstLoudFrame - 8820) < 100)
    }

    @Test func declaredDurationRemovesEncoderDelay() throws {
        let data = try fixture("one-block-delay.wma")
        let whole = try decode(settingDuration(nil, in: data))
        let blockCount = whole.frameCount / 2048
        func decoded(declaringBlocks count: Int) throws -> [Int16] {
            try decode(settingDuration(Double(count * 2048) / 44100, in: data)).samples
        }

        let trimmed = try decoded(declaringBlocks: blockCount - 1)
        #expect(trimmed == Array(whole.samples.dropFirst(2048)))
        let completeFrames = trimmed.count - 2048
        let source = (0..<completeFrames).map { sine(440, amplitude: 0.3, at: $0) }
        let signal = trimmed.prefix(completeFrames).map { Double($0) / 32768 }
        #expect(quality(of: signal.dropFirst(2048), against: source.dropFirst(2048)) > 40)
        #expect(quality(of: signal.suffix(1000), against: source.suffix(1000)) > 40)

        #expect(try decoded(declaringBlocks: blockCount - 2) == trimmed)
        for count in [blockCount, blockCount - 3, 1] {
            #expect(try decoded(declaringBlocks: count) == whole.samples)
        }
    }

    @Test func shortSilenceDecodes() throws {
        let audio = try decode(fixture("silent.wma"))
        #expect(audio.frameCount >= 1323)
        #expect(audio.samples.allSatisfy { $0 == 0 })
    }

    @Test func outputLimit() throws {
        let file = try WMAFile(data: fixture("stereo.wma"))
        let byteCount = try file.decode().samples.count * 2
        #expect(try file.decode(maxPCMBytes: byteCount).samples.count * 2 == byteCount)
        for limit in [byteCount - 1, 0, -1, .min] {
            #expect(throws: WMAError.outputTooLarge) { try file.decode(maxPCMBytes: limit) }
        }
    }
}

@Suite struct RejectionTests {
    @Test func unsupportedFiles() throws {
        #expect(throws: WMAError.notASF) { try WMAFile(data: Data()) }
        #expect(throws: WMAError.notASF) { try WMAFile(data: Data("not a WMA file".utf8)) }
        #expect(throws: WMAError.unsupportedCodec(0x160)) {
            try WMAFile(data: fixture("version1.wma"))
        }
        #expect(throws: WMAError.unsupportedFeature(.sampleRate(22050))) {
            try WMAFile(data: fixture("rate22050.wma"))
        }
    }

    @Test func truncatedHeader() throws {
        #expect(throws: WMAError.corruptData) { try WMAFile(data: fixture("stereo.wma").prefix(200)) }
    }

    @Test func missingBytes() throws {
        let data = try fixture("stereo.wma")
        let packetSize = try ASFStreamInfo(header: Array(data)).packetSize
        for missing in [1, packetSize] {
            let file = try WMAFile(data: data.dropLast(missing))
            #expect(throws: WMAError.corruptData) { try file.decode() }
        }
    }

    @Test func audioFormatOutsideItsRegion() throws {
        let original = try fixture("stereo.wma")
        let audioMediaGUID = Data([0x40, 0x9E, 0x69, 0xF8, 0x4D, 0x5B, 0xCF, 0x11,
                                   0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B])
        let lengthOffset = try #require(original.range(of: audioMediaGUID)).lowerBound + 40
        try #require(original[lengthOffset] == 28)
        for length: UInt8 in [0, 17, 23, 27, 200] {
            var data = original
            data[lengthOffset] = length
            #expect(throws: WMAError.corruptData) { try WMAFile(data: data) }
        }
    }

    @Test func streamNumberBounds() throws {
        let original = try fixture("stereo.wma")
        let offsets = [252, 457, 1217, 1977, 2737, 3657, 4417, 5177, 5937, 6858, 7618, 8378]
        try #require(offsets.allSatisfy { original[$0] == 1 })
        func renumbered(_ number: UInt8) -> Data {
            var data = original
            for offset in offsets { data[offset] = number }
            return data
        }
        #expect(throws: WMAError.corruptData) { try WMAFile(data: renumbered(0)) }
        #expect(try decode(renumbered(127)).samples == decode(original).samples)
    }

    @Test(arguments: [(0x8000_0000, true), (0x8000_0001, false), (0x0000_0001, false)] as [(UInt32, Bool)])
    func fragmentsJoinOnlyWithTheSameObjectNumber(secondNumber: UInt32, joins: Bool) throws {
        func packet(objectNumber: UInt32, offset: UInt8, payload: UInt8) -> [UInt8] {
            var bytes: [UInt8] = [0x00, 0x35, 0, 0, 0, 0, 0, 0, 0x01]
            withUnsafeBytes(of: objectNumber.littleEndian) { bytes += $0 }
            bytes += [offset, 8, 2, 0, 0, 0, 0, 0, 0, 0, payload]
            return bytes
        }
        let bytes = packet(objectNumber: 0x8000_0000, offset: 0, payload: 1)
            + packet(objectNumber: secondNumber, offset: 1, payload: 2)
        let info = ASFStreamInfo(
            channels: 1, sampleRate: 44100, avgBytesPerSec: 8000, blockAlign: 2, encodeOpt: 1,
            packetSize: 24, audioStreamNumber: 1, streamNumbers: [1], dataOffset: 0,
            packetCount: 2, hasConsistentPacketCount: true, declaredDuration: nil)

        var superframes = [[UInt8]]()
        func read() throws {
            try forEachSuperframe(in: bytes, info: info) { superframes.append($0) }
        }
        if joins {
            try read()
            #expect(superframes == [[1, 2]])
        } else {
            #expect(throws: WMAError.corruptData) { try read() }
            #expect(superframes.isEmpty)
        }
    }

    @Test func damagedMiddlePacket() throws {
        var data = try fixture("stereo.wma")
        let info = try ASFStreamInfo(header: Array(data))
        try #require(info.packetCount >= 3)
        data[info.dataOffset + info.packetSize] = 0xff
        let file = try WMAFile(data: data)
        #expect(throws: WMAError.corruptData) { try file.decode() }
    }

    @Test func inconsistentCounts() throws {
        let original = try fixture("stereo.wma")
        let edits: [(offset: Int, before: UInt8, after: UInt8)] = [
            (434, 0x03, 0x02),
            (434, 0x03, 0x04),
            (3656, 0x84, 0x83),
            (3656, 0x84, 0x85),
            (3656, 0x84, 0x80),
        ]
        for edit in edits {
            var data = original
            try #require(data[edit.offset] == edit.before)
            data[edit.offset] = edit.after
            let file = try WMAFile(data: data)
            #expect(throws: WMAError.corruptData) { try file.decode() }
        }
    }

    @Test func contradictoryStreamAndDataObjects() throws {
        let original = try fixture("stereo.wma")
        try #require(original[3657] == 1 && original[434] == 3)
        try #require(Array(original[410...411]) == [0xB2, 0x25])
        let edits: [[Int: UInt8]] = [
            [3657: 2],
            [410: 0x32, 411: 0x19, 434: 2],
            [410: 0x31, 411: 0x00, 434: 2],
        ]
        for changes in edits {
            var data = original
            for (offset, byte) in changes { data[offset] = byte }
            #expect(throws: WMAError.corruptData) { try decode(data) }
        }
    }

    @Test(arguments: 1...10) func randomDamageNeverCrashes(seed: Int) throws {
        let original = Array(try fixture("stereo.wma"))
        var state = UInt64(seed)
        func random(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        for _ in 0..<15 {
            var damaged = original
            for _ in 0...random(4) { damaged[random(damaged.count)] = UInt8(random(256)) }
            _ = try? decode(Data(damaged.prefix(random(8) == 0 ? random(damaged.count) : damaged.count)))
        }
    }
}

@Suite struct BitReaderTests {
    @Test func readingPastTheEnd() {
        var reader = BitReader(data: [0b1010_0101])
        #expect(reader.readBits(8) == 0b1010_0101)
        #expect(!reader.hasReadPastEnd)
        _ = reader.readBit()
        #expect(reader.hasReadPastEnd)

        var crossing = BitReader(data: [0xff])
        _ = crossing.readBits(5)
        _ = crossing.readBits(4)
        #expect(crossing.hasReadPastEnd)
    }
}

@Suite struct PCMAudioTests {
    let audio = PCMAudio(sampleRate: 44100, channelCount: 2, samples: [.min, .max, 0, 16384])

    @Test func wavDataLayout() {
        var expected = [UInt8]()
        expected += Array("RIFF".utf8)
        expected += [44, 0, 0, 0]
        expected += Array("WAVEfmt ".utf8)
        expected += [16, 0, 0, 0, 1, 0, 2, 0, 0x44, 0xAC, 0, 0, 0x10, 0xB1, 2, 0, 4, 0, 16, 0]
        expected += Array("data".utf8)
        expected += [8, 0, 0, 0]
        expected += [0x00, 0x80, 0xFF, 0x7F, 0, 0, 0, 0x40]
        #expect(Array(audio.wavData()) == expected)
    }

    #if canImport(AVFAudio)
    @Test func wavDataOpensInAppleReader() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).wav")
        try audio.wavData().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(file.length == 2)
        #expect(file.fileFormat.sampleRate == 44100)
        #expect(file.fileFormat.channelCount == 2)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2))
        try file.read(into: buffer)
        let samples = try #require(buffer.int16ChannelData)[0]
        #expect((0..<4).map { samples[$0] } == audio.samples)
    }

    @Test func bufferKeepsChannelOrderAndExtremes() throws {
        let buffer = try #require(audio.makeBuffer())
        let channels = try #require(buffer.floatChannelData)
        #expect(buffer.frameLength == 2)
        #expect(buffer.format.sampleRate == 44100)
        #expect([channels[0][0], channels[0][1]] == [-1, 0])
        #expect([channels[1][0], channels[1][1]] == [32767.0 / 32768, 0.5])
        #expect(PCMAudio(sampleRate: 44100, channelCount: 2, samples: []).makeBuffer() == nil)
    }
    #endif
}

@Suite struct HeaderExtensionTests {
    /// Adds an Extended Stream Properties entry for `number`.
    /// With `movingStream`, the last Stream Properties object moves into that entry.
    func extendingHeader(
        of data: Data, number: UInt8, movingStream: Bool = false, extraFields: Bool = false,
        embeddedSizeError: Int = 0
    ) throws -> Data {
        let extensionGUID = Data([0xB5, 0x03, 0xBF, 0x5F, 0x2E, 0xA9, 0xCF, 0x11,
                                  0x8E, 0xE3, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        let entryGUID = Data([0xCB, 0xA5, 0xE6, 0x14, 0x72, 0xC6, 0x32, 0x43,
                              0x83, 0x99, 0xA9, 0x69, 0x52, 0x06, 0x5B, 0x5A])
        let streamGUID = Data([0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11,
                               0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
        var file = data
        func size(at offset: Int) -> Int {
            file[(offset + 16)..<(offset + 24)].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        func write(_ value: some FixedWidthInteger, at offset: Int) {
            let bytes = withUnsafeBytes(of: value.littleEndian, Array.init)
            file.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        func setSize(_ size: Int, at offset: Int) {
            write(UInt64(size), at: offset + 16)
        }

        var stream = Data()
        if movingStream {
            let start = try #require(file.range(of: streamGUID, options: .backwards)).lowerBound
            let range = start..<(start + size(at: start))
            stream = Data(file[range])
            stream[16] = UInt8(Int(stream[16]) + embeddedSizeError)
            file.removeSubrange(range)
            setSize(size(at: 0) - range.count, at: 0)
            file[24] -= 1
        }

        var entry = entryGUID + Data(count: 72)
        entry[72] = number
        if extraFields {
            entry[84] = 1
            entry[86] = 1
            entry += Data([0, 0, 4, 0]) + Data("a\0b\0".utf8)
            entry += Data(count: 18) + Data([3, 0, 0, 0, 1, 2, 3])
        }
        entry += stream
        entry.replaceSubrange(16..<24, with: withUnsafeBytes(of: UInt64(entry.count).littleEndian, Array.init))

        let start = try #require(file.range(of: extensionGUID)).lowerBound
        try #require(size(at: start) == 46)
        file.insert(contentsOf: entry, at: start + 46)
        setSize(46 + entry.count, at: start)
        write(UInt32(entry.count), at: start + 42)
        setSize(size(at: 0) + entry.count, at: 0)
        let fileProperties = try #require(file.range(of: filePropertiesGUID)).lowerBound
        write(UInt64(file.count), at: fileProperties + 40)
        return file
    }

    @Test func entryForDefinedStream() throws {
        let data = try fixture("stereo.wma")
        #expect(try decode(extendingHeader(of: data, number: 1)).samples == decode(data).samples)
    }

    @Test(arguments: [0, 128, 129, 257, 65535] as [UInt16])
    func entryNumberOutOfRange(number: UInt16) throws {
        var data = try extendingHeader(of: fixture("stereo.wma"), number: 1)
        try #require(Array(data[252...253]) == [1, 0])
        data[252] = UInt8(number & 0xff)
        data[253] = UInt8(number >> 8)
        #expect(throws: WMAError.corruptData) { try WMAFile(data: data) }
    }

    @Test func entryWithoutDefinitionDoesNotAllowPayloads() throws {
        var data = try fixture("stereo.wma")
        try #require(data[3657] == 1)
        data[3657] = 2
        let file = try WMAFile(data: extendingHeader(of: data, number: 2))
        #expect(throws: WMAError.corruptData) { try file.decode() }
    }

    @Test(arguments: [false, true]) func embeddedDefinition(extraFields: Bool) throws {
        let data = try fixture("stereo.wma")
        let changed = try extendingHeader(
            of: data, number: 1, movingStream: true, extraFields: extraFields)
        #expect(try decode(changed).samples == decode(data).samples)
    }

    @Test func secondAudioStream() throws {
        let data = try fixture("two-streams.wma")
        for changed in [data, try extendingHeader(of: data, number: 2, movingStream: true)] {
            #expect(throws: WMAError.unsupportedFeature(.multipleAudioStreams)) {
                try WMAFile(data: changed)
            }
        }
    }

    @Test func contradictoryLengths() throws {
        let original = try extendingHeader(of: fixture("stereo.wma"), number: 1, movingStream: true)
        try #require(original[24] == 3)
        let edits: [(offset: Int, before: UInt8, after: [UInt8])] = [
            (176, 202, [0, 201, 203]),
            (252, 1, [2]),
            (253, 0, [1]),
            (332, 28, [0, 17, 23, 27, 200]),
        ]
        for edit in edits {
            try #require(original[edit.offset] == edit.before)
            for value in edit.after {
                var data = original
                data[edit.offset] = value
                #expect(throws: WMAError.corruptData) { try WMAFile(data: data) }
            }
        }
    }

    @Test(arguments: [-1, 1]) func embeddedDefinitionWithWrongSize(error: Int) throws {
        let data = try extendingHeader(
            of: fixture("stereo.wma"), number: 1, movingStream: true, embeddedSizeError: error)
        #expect(throws: WMAError.corruptData) { try WMAFile(data: data) }
    }
}
