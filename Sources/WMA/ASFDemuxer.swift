// SPDX-License-Identifier: LGPL-2.1-or-later

struct ASFStreamInfo: Sendable {
    let channels: Int
    let sampleRate: Int
    let avgBytesPerSec: Int
    let blockAlign: Int
    let encodeOpt: Int
    let packetSize: Int
    let audioStreamNumber: Int
    let streamNumbers: Set<Int>
    let dataOffset: Int
    let packetCount: Int
    let hasConsistentPacketCount: Bool
    /// Seconds, or nil if the header does not give a duration.
    let declaredDuration: Double?
}

private let guidHeader: [UInt8] = [0x30,0x26,0xB2,0x75,0x8E,0x66,0xCF,0x11,0xA6,0xD9,0x00,0xAA,0x00,0x62,0xCE,0x6C]
private let guidFileProps: [UInt8] = [0xA1,0xDC,0xAB,0x8C,0x47,0xA9,0xCF,0x11,0x8E,0xE4,0x00,0xC0,0x0C,0x20,0x53,0x65]
private let guidStreamProps: [UInt8] = [0x91,0x07,0xDC,0xB7,0xB7,0xA9,0xCF,0x11,0x8E,0xE6,0x00,0xC0,0x0C,0x20,0x53,0x65]
private let guidHeaderExtension: [UInt8] = [0xB5,0x03,0xBF,0x5F,0x2E,0xA9,0xCF,0x11,0x8E,0xE3,0x00,0xC0,0x0C,0x20,0x53,0x65]
private let guidExtendedStreamProps: [UInt8] = [0xCB,0xA5,0xE6,0x14,0x72,0xC6,0x32,0x43,0x83,0x99,0xA9,0x69,0x52,0x06,0x5B,0x5A]
private let guidAudioMedia: [UInt8] = [0x40,0x9E,0x69,0xF8,0x4D,0x5B,0xCF,0x11,0xA8,0xFD,0x00,0x80,0x5F,0x5C,0x44,0x2B]
private let guidData: [UInt8] = [0x36,0x26,0xB2,0x75,0x8E,0x66,0xCF,0x11,0xA6,0xD9,0x00,0xAA,0x00,0x62,0xCE,0x6C]

private func matchGUID(_ bytes: [UInt8], at offset: Int, _ guid: [UInt8]) -> Bool {
    offset + 16 <= bytes.count && bytes[offset..<(offset + 16)].elementsEqual(guid)
}

private func u16(_ b: [UInt8], _ o: Int) -> Int {
    Int(b[o]) | (Int(b[o + 1]) << 8)
}

private func u32(_ b: [UInt8], _ o: Int) -> Int {
    Int(clamping: littleEndian(b[o..<(o + 4)]))
}

private func u64(_ b: [UInt8], _ o: Int) -> Int {
    Int(clamping: littleEndian(b[o..<(o + 8)]))
}

private func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
    bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
}

private let streamEndMarkerSize = 12

/// FFmpeg ends a broadcast with this marker: `$E`, a size of 8, a sequence number,
/// two zero bytes, and the size again.
private func hasStreamEndMarker(_ bytes: [UInt8]) -> Bool {
    let marker = bytes.suffix(streamEndMarkerSize)
    return marker.prefix(4).elementsEqual([0x24, 0x45, 0x08, 0x00])
        && marker.suffix(4).elementsEqual([0x00, 0x00, 0x08, 0x00])
}

/// The streams that Stream Properties objects define, in the header or its extension.
private struct StreamDefinitions {
    let bytes: [UInt8]
    var numbers = Set<Int>()
    var audioStreams = [(flags: Int, waveFormat: Int, end: Int)]()

    mutating func addStream(at start: Int, end: Int) throws(WMAError) {
        guard end - start >= 78 else { throw .corruptData }
        let formatLength = u32(bytes, start + 64)
        let errorCorrectionLength = u32(bytes, start + 68)
        let availableLength = end - start - 78
        guard formatLength <= availableLength,
              errorCorrectionLength <= availableLength - formatLength
        else { throw .corruptData }
        let flags = u16(bytes, start + 72)
        let number = flags & 0x7f
        guard number > 0 else { throw .corruptData }
        numbers.insert(number)
        if matchGUID(bytes, at: start + 24, guidAudioMedia) {
            guard formatLength >= 16 else { throw .corruptData }
            audioStreams.append((flags, start + 78, start + 78 + formatLength))
        }
    }

    mutating func addExtension(at start: Int, end: Int) throws(WMAError) {
        guard end - start >= 46, u32(bytes, start + 42) == end - start - 46 else {
            throw .corruptData
        }
        var pos = start + 46
        while pos < end {
            guard end - pos >= 24 else { throw .corruptData }
            let objectSize = u64(bytes, pos + 16)
            guard objectSize >= 24, objectSize <= end - pos else { throw .corruptData }
            if matchGUID(bytes, at: pos, guidExtendedStreamProps) {
                try addEmbeddedStream(at: pos, end: pos + objectSize)
            }
            pos += objectSize
        }
    }

    /// Extended Stream Properties can end with a complete Stream Properties object.
    private mutating func addEmbeddedStream(at start: Int, end: Int) throws(WMAError) {
        var reader = BoundedReader(bytes: bytes, position: start, end: end)
        try reader.skip(72)
        let number = try reader.field(2)
        guard (1...127).contains(number) else { throw .corruptData }
        try reader.skip(10)
        let nameCount = try reader.field(2)
        let payloadExtensionCount = try reader.field(2)
        for _ in 0..<nameCount {
            try reader.skip(2)
            let nameLength = try reader.field(2)
            try reader.skip(nameLength)
        }
        for _ in 0..<payloadExtensionCount {
            try reader.skip(18)
            let infoLength = try reader.field(3)
            try reader.skip(infoLength)
        }
        guard reader.position < end else { return }
        let object = reader.position
        try reader.skip(24)
        guard matchGUID(bytes, at: object, guidStreamProps), u64(bytes, object + 16) == end - object
        else { throw .corruptData }
        try addStream(at: object, end: end)
        guard u16(bytes, object + 72) & 0x7f == number else { throw .corruptData }
    }
}

extension ASFStreamInfo {
    init(header bytes: [UInt8]) throws(WMAError) {
        guard matchGUID(bytes, at: 0, guidHeader) else { throw .notASF }
        guard bytes.count >= 30 else { throw .corruptData }
        let headerSize = u64(bytes, 16)
        guard headerSize >= 30, headerSize <= bytes.count else { throw .corruptData }

        var packetSize = 0
        var filePacketCount = 0
        var streams = StreamDefinitions(bytes: bytes)
        var isBroadcast = false
        var declaredDuration: Double?
        var pos = 30
        while pos + 24 <= headerSize {
            let objectSize = u64(bytes, pos + 16)
            guard objectSize >= 24, objectSize <= headerSize - pos else { throw .corruptData }
            if matchGUID(bytes, at: pos, guidFileProps), objectSize >= 100 {
                packetSize = u32(bytes, pos + 92)
                filePacketCount = u64(bytes, pos + 56)
                isBroadcast = bytes[pos + 88] & 1 != 0
                let duration = Double(littleEndian(bytes[(pos + 64)..<(pos + 72)])) / 1e7
                    - Double(littleEndian(bytes[(pos + 80)..<(pos + 88)])) / 1e3
                if !isBroadcast, duration > 0 { declaredDuration = duration }
            } else if matchGUID(bytes, at: pos, guidStreamProps) {
                try streams.addStream(at: pos, end: pos + objectSize)
            } else if matchGUID(bytes, at: pos, guidHeaderExtension) {
                try streams.addExtension(at: pos, end: pos + objectSize)
            }
            pos += objectSize
        }
        guard let stream = streams.audioStreams.first else { throw .unsupportedFeature(.noAudioStream) }
        guard streams.audioStreams.count == 1 else { throw .unsupportedFeature(.multipleAudioStreams) }

        let wf = stream.waveFormat
        let formatTag = u16(bytes, wf)
        guard formatTag == 0x0161 else { throw .unsupportedCodec(UInt16(formatTag)) }
        guard stream.flags & 0x8000 == 0 else { throw .unsupportedFeature(.encrypted) }
        guard wf + 24 <= stream.end else { throw .corruptData }
        let extraLength = u16(bytes, wf + 16)
        guard extraLength >= 6, wf + 18 + extraLength <= stream.end else { throw .corruptData }

        var dataStart: Int?
        var dataEnd = bytes.count
        var dataPacketCount = 0
        pos = headerSize
        while pos + 24 <= bytes.count {
            let objectSize = u64(bytes, pos + 16)
            if matchGUID(bytes, at: pos, guidData) {
                guard pos + 50 <= bytes.count else { throw .corruptData }
                dataStart = pos + 50
                if !isBroadcast {
                    guard objectSize >= 50 else { throw .corruptData }
                    dataEnd = Int(clamping: UInt64(pos) + UInt64(objectSize))
                    dataPacketCount = u64(bytes, pos + 40)
                }
                break
            }
            guard objectSize >= 24, objectSize <= bytes.count - pos else { break }
            pos += objectSize
        }

        channels = u16(bytes, wf + 2)
        sampleRate = u32(bytes, wf + 4)
        avgBytesPerSec = u32(bytes, wf + 8)
        blockAlign = u16(bytes, wf + 12)
        encodeOpt = u16(bytes, wf + 22)
        self.packetSize = packetSize
        audioStreamNumber = stream.flags & 0x7f
        streamNumbers = streams.numbers
        self.declaredDuration = declaredDuration
        guard let dataStart, blockAlign > 0, packetSize > 0 else { throw .corruptData }
        guard avgBytesPerSec <= Int.max / 8 else { throw .corruptData }
        dataOffset = dataStart
        let (wholePackets, extraBytes) = (dataEnd - dataStart).quotientAndRemainder(dividingBy: packetSize)
        let endsAtPacket = extraBytes == 0
            || (isBroadcast && extraBytes == streamEndMarkerSize && hasStreamEndMarker(bytes))
        packetCount = wholePackets
        let declaredCounts = isBroadcast ? [] : [filePacketCount, dataPacketCount].filter { $0 > 0 }
        hasConsistentPacketCount = dataEnd <= bytes.count && endsAtPacket
            && declaredCounts.allSatisfy { $0 == wholePackets }
    }
}

/// Reads fields and stops at `end`.
private struct BoundedReader {
    let bytes: [UInt8]
    var position: Int
    var end: Int

    mutating func skip(_ count: Int) throws(WMAError) {
        guard count >= 0, count <= end - position else { throw .corruptData }
        position += count
    }

    mutating func byte() throws(WMAError) -> UInt8 {
        try skip(1)
        return bytes[position - 1]
    }

    /// `sizeCode` is the ASF length type: 0, 1, 2, or 3 for 0, 1, 2, or 4 bytes.
    mutating func rawField(_ sizeCode: UInt8) throws(WMAError) -> UInt32 {
        let size = [0, 1, 2, 4][Int(sizeCode & 3)]
        try skip(size)
        return UInt32(littleEndian(bytes[(position - size)..<position]))
    }

    /// A length or an offset. On 32-bit platforms, a value above `Int.max` becomes `Int.max`.
    mutating func field(_ sizeCode: UInt8) throws(WMAError) -> Int {
        Int(clamping: try rawField(sizeCode))
    }

    mutating func slice(_ count: Int) throws(WMAError) -> ArraySlice<UInt8> {
        try skip(count)
        return bytes[(position - count)..<position]
    }
}

/// Joins payloads into media objects and splits those into superframes.
private struct SuperframeAssembler {
    let blockAlign: Int
    var objectNumber: UInt32?
    var declaredSize: Int?
    var object = [UInt8]()

    mutating func append(
        _ payload: ArraySlice<UInt8>, objectNumber: UInt32, offset: Int, declaredSize: Int?,
        _ body: ([UInt8]) throws(WMAError) -> Void
    ) throws(WMAError) {
        if offset == 0 || objectNumber != self.objectNumber {
            try finish(body)
            self.objectNumber = objectNumber
            self.declaredSize = declaredSize
        }
        guard offset == object.count, declaredSize == self.declaredSize else {
            throw .corruptData
        }
        object += payload
        if object.count == declaredSize { try finish(body) }
    }

    mutating func finish(_ body: ([UInt8]) throws(WMAError) -> Void) throws(WMAError) {
        guard !object.isEmpty else { return }
        guard object.count == declaredSize ?? object.count,
              object.count.isMultiple(of: blockAlign)
        else { throw .corruptData }
        for start in stride(from: 0, to: object.count, by: blockAlign) {
            try body(Array(object[start..<(start + blockAlign)]))
        }
        object.removeAll(keepingCapacity: true)
        objectNumber = nil
    }
}

/// Calls `body` with each superframe in order, and stops at the first error.
func forEachSuperframe(
    in bytes: [UInt8], info: ASFStreamInfo, _ body: ([UInt8]) throws(WMAError) -> Void
) throws(WMAError) {
    guard info.hasConsistentPacketCount else { throw .corruptData }
    var assembler = SuperframeAssembler(blockAlign: info.blockAlign)
    for index in 0..<info.packetCount {
        let start = info.dataOffset + index * info.packetSize
        var packet = BoundedReader(bytes: bytes, position: start, end: start + info.packetSize)

        var flags = try packet.byte()
        if flags & 0x80 != 0 {
            guard flags & 0x60 == 0 else { throw .corruptData }
            try packet.skip(Int(flags & 0x0f))
            flags = try packet.byte()
        }
        let fieldSizes = try packet.byte()
        let packetLength = try packet.field(flags >> 5)
        _ = try packet.field(flags >> 1)
        let paddingLength = try packet.field(flags >> 3)
        try packet.skip(6)

        guard packetLength <= info.packetSize else { throw .corruptData }
        let usedLength = (packetLength > 0 ? packetLength : info.packetSize) - paddingLength
        packet.end = start + usedLength
        guard packet.position <= packet.end else { throw .corruptData }

        let hasMultiplePayloads = flags & 1 != 0
        let payloadFlags = hasMultiplePayloads ? try packet.byte() : 1
        let payloadCount = payloadFlags & 0x3f
        guard payloadCount > 0 else { throw .corruptData }
        for _ in 0..<payloadCount {
            let streamNumber = Int(try packet.byte() & 0x7f)
            guard info.streamNumbers.contains(streamNumber) else { throw .corruptData }
            let objectNumber = try packet.rawField(fieldSizes >> 4)
            let offset = try packet.field(fieldSizes >> 2)
            let replicatedLength = try packet.field(fieldSizes)
            let isCompressed = replicatedLength == 1
            guard replicatedLength == 0 || isCompressed || replicatedLength >= 8 else {
                throw .corruptData
            }
            let replicated = try packet.slice(replicatedLength)
            let payloadLength = hasMultiplePayloads
                ? try packet.field(payloadFlags >> 6)
                : packet.end - packet.position
            let payload = try packet.slice(payloadLength)
            guard streamNumber == info.audioStreamNumber else { continue }

            if isCompressed {
                var objects = BoundedReader(
                    bytes: bytes, position: payload.startIndex, end: payload.endIndex)
                while objects.position < objects.end {
                    let object = try objects.slice(Int(objects.byte()))
                    try assembler.append(
                        object, objectNumber: objectNumber, offset: 0,
                        declaredSize: object.count, body)
                }
            } else {
                try assembler.append(
                    payload, objectNumber: objectNumber, offset: offset,
                    declaredSize: replicated.isEmpty ? nil : u32(bytes, replicated.startIndex),
                    body)
            }
        }
        guard packet.position == packet.end else { throw .corruptData }
    }
    try assembler.finish(body)
}
