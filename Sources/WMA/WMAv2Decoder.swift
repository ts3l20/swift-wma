// Ported to Swift from FFmpeg (libavcodec/wma.c and libavcodec/wmadec.c).
// Copyright (c) 2002-2007 The FFmpeg Project
// Changed for swift-wma, 2026-12-28.
// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation

final class WMAv2Decoder {
    let maxSampleCount: Int
    let channels: Int
    let sampleRate: Int
    let bitRate: Int
    let encodeOpt: Int

    let useExpVLC: Bool
    let useBitReservoir: Bool
    let useVariableBlockLen: Bool

    let frameLenBits: Int
    let frameLen: Int
    let nbBlockSizes: Int
    let byteOffsetBits: Int

    var exponentSizes = [Int](repeating: 0, count: 5)
    var exponentBands = [[Int]](repeating: [Int](repeating: 0, count: 25), count: 5)
    var coefsStart: Int = 0
    var coefsEnd = [Int](repeating: 0, count: 5)
    var coefVLCTableIdx = [0, 0]

    let scaleVLC: VLCTable
    var coefVLC = [VLCTable]()
    var runTable = [[UInt16]]()
    var levelTable = [[UInt16]]()
    var imdctPlans = [IMDCTPlan]()

    var resetBlockLengths = true
    var blockLenBits: Int = 0
    var nextBlockLenBits: Int = 0
    var prevBlockLenBits: Int = 0
    var blockLen: Int = 0
    var blockPos: Int = 0
    var msStereo = false
    var channelCoded = [false, false]
    var exponentsInitialized = [false, false]
    var exponentsBsize = [0, 0]
    var exponents = [[Float]](repeating: [Float](repeating: 1.0, count: 2048), count: 2)
    var maxExponent = [Float](repeating: 1.0, count: 2)
    var coefs1 = [[Int]](repeating: [Int](repeating: 0, count: 2048), count: 2)
    var coefs = [[Float]](repeating: [Float](repeating: 0, count: 2048), count: 2)
    var frameOut = [[Float]](repeating: [Float](repeating: 0, count: 4096), count: 2)
    var mdctOut = [Float](repeating: 0, count: 4096)

    var hasDecodedFrame = false
    var superframeIndex: Int?

    var lastSuperframe = [UInt8]()
    var lastBitOffset: Int = 0

    init(info: ASFStreamInfo, maxSampleCount: Int) {
        self.maxSampleCount = maxSampleCount
        self.channels = info.channels
        self.sampleRate = info.sampleRate
        self.bitRate = info.avgBytesPerSec * 8
        self.encodeOpt = info.encodeOpt

        self.useExpVLC = (encodeOpt & 0x0001) != 0
        self.useBitReservoir = (encodeOpt & 0x0002) != 0
        self.useVariableBlockLen = (encodeOpt & 0x0004) != 0

        let flBits: Int
        if sampleRate <= 16000 { flBits = 9 }
        else if sampleRate <= 22050 { flBits = 10 }
        else { flBits = 11 }
        self.frameLenBits = flBits
        self.frameLen = 1 << flBits
        if useVariableBlockLen {
            let extraSizes = bitRate / channels >= 32000 ? 2 : 0
            self.nbBlockSizes = min(((encodeOpt >> 3) & 3) + 1 + extraSizes, flBits - 7) + 1
        } else {
            self.nbBlockSizes = 1
        }

        let bps = Double(bitRate) / Double(channels * sampleRate)
        var tmp = max(1, Int(bps * Double(frameLen) / 8.0 + 0.5))
        var bob = 0
        while tmp > 1 { tmp >>= 1; bob += 1 }
        self.byteOffsetBits = bob + 2

        var bps1 = bps
        if channels == 2 { bps1 *= 1.6 }
        self.coefsStart = 0

        let baseBand441 = WMATables.exponentBand44100
        for k in 0..<nbBlockSizes {
            let bLen = frameLen >> k
            let bLenBits = flBits - k
            if bLenBits <= 9 {
                let row = max(0, min(2, bLenBits - 7))
                let n = baseBand441[row * 25]
                for i in 0..<n {
                    exponentBands[k][i] = baseBand441[row * 25 + 1 + i]
                }
                exponentSizes[k] = n
            } else {
                var pos = 0
                var n = 0
                for f in WMATables.criticalFreqs {
                    let v0 = (((bLen * f + sampleRate) * 2) / (sampleRate * 4)) * 4
                    let v = min(v0, bLen)
                    if v > pos {
                        exponentBands[k][n] = v - pos
                        n += 1
                        pos = v
                    }
                    if v0 >= bLen || n >= 25 { break }
                }
                exponentSizes[k] = n
            }
            coefsEnd[k] = (frameLen - (frameLen * 9) / 100) >> k
        }

        let tablePair: Int
        if bps1 < 0.72 { tablePair = 0 }
        else if bps1 < 1.16 { tablePair = 1 }
        else { tablePair = 2 }
        coefVLCTableIdx = [tablePair * 2, tablePair * 2 + 1]

        self.scaleVLC = VLCTable(codes: WMATables.scaleCodes, bits: WMATables.scaleBits)
        for idx in coefVLCTableIdx {
            let t = WMATables.coefTables[idx]
            coefVLC.append(VLCTable(codes: t.codes, bits: t.bits))
            var runs = [UInt16](repeating: 0, count: t.codes.count)
            var lvls = [UInt16](repeating: 0, count: t.codes.count)
            var pos = 2
            for (lIdx, maxRun) in t.levels.enumerated() {
                let level = UInt16(lIdx + 1)
                for r in 0..<Int(maxRun) where pos < t.codes.count {
                    runs[pos] = UInt16(r)
                    lvls[pos] = level
                    pos += 1
                }
            }
            runTable.append(runs)
            levelTable.append(lvls)
        }

        for k in 0..<nbBlockSizes {
            imdctPlans.append(IMDCTPlan(blockLen: frameLen >> k))
        }
    }

    private static func totalGainToBits(_ totalGain: Int) -> Int {
        if totalGain < 15 { return 13 }
        else if totalGain < 32 { return 12 }
        else if totalGain < 40 { return 11 }
        else if totalGain < 45 { return 10 }
        else { return 9 }
    }

    private func decodeExpVLC(ch: Int, br: inout BitReader) -> Bool {
        let bsize = frameLenBits - blockLenBits
        let bands = exponentBands[bsize]
        let nBands = exponentSizes[bsize]
        var lastExp = 36
        var maxScale: Float = 0.0
        var ptr = 0
        var bandIdx = 0
        while ptr < blockLen && bandIdx < nBands {
            let sym = scaleVLC.decode(&br)
            if sym < 0 { return false }
            lastExp += sym - 60
            let v = powf(10.0, Float(lastExp) * (1.0 / 16.0))
            if v > maxScale { maxScale = v }
            let count = min(blockLen - ptr, bands[bandIdx])
            for _ in 0..<count {
                exponents[ch][ptr] = v
                ptr += 1
            }
            bandIdx += 1
        }
        maxExponent[ch] = maxScale
        exponentsBsize[ch] = bsize
        exponentsInitialized[ch] = true
        return true
    }

    private func decodeRunLevel(ch: Int, tableSlot: Int, maxCount: Int, coefNbBits: Int, br: inout BitReader) -> Bool {
        let vlc = coefVLC[tableSlot]
        let runs = runTable[tableSlot]
        let lvls = levelTable[tableSlot]
        for i in 0..<maxCount { coefs1[ch][i] = 0 }
        var idx = 0
        while idx < maxCount {
            let sym = vlc.decode(&br)
            if sym < 0 { return false }
            if sym == 1 { break }
            let run: Int
            let level: Int
            if sym == 0 {
                level = br.readBits(coefNbBits)
                run = br.readBits(frameLenBits)
            } else {
                run = Int(runs[sym])
                level = Int(lvls[sym])
            }
            let signBit = br.readBit()
            idx += run
            if idx >= maxCount { return false }
            coefs1[ch][idx] = (signBit == 0) ? -level : level
            idx += 1
        }
        return true
    }

    private func applyWindow(ch: Int) {
        let bsize = frameLenBits - blockLenBits
        let plan = imdctPlans[bsize]
        let n = blockLen
        let outOffset = blockPos + (frameLen - n) / 2

        if blockLenBits <= prevBlockLenBits {
            let win = plan.window
            for i in 0..<n {
                let dst = outOffset + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] += mdctOut[i] * win[i]
                }
            }
        } else {
            let prevLen = 1 << prevBlockLenBits
            let bsizePrev = frameLenBits - prevBlockLenBits
            let winPrev = imdctPlans[bsizePrev].window
            let pad = (n - prevLen) / 2
            for i in 0..<prevLen {
                let dst = outOffset + pad + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] += mdctOut[pad + i] * winPrev[i]
                }
            }
            for i in (pad + prevLen)..<n {
                let dst = outOffset + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] = mdctOut[i]
                }
            }
        }

        if blockLenBits <= nextBlockLenBits {
            let win = plan.window
            for i in 0..<n {
                let dst = outOffset + n + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] = mdctOut[n + i] * win[n - 1 - i]
                }
            }
        } else {
            let nextLen = 1 << nextBlockLenBits
            let bsizeNext = frameLenBits - nextBlockLenBits
            let winNext = imdctPlans[bsizeNext].window
            let pad = (n - nextLen) / 2
            for i in 0..<pad {
                let dst = outOffset + n + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] = mdctOut[n + i]
                }
            }
            for i in 0..<nextLen {
                let dst = outOffset + n + pad + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] = mdctOut[n + pad + i] * winNext[nextLen - 1 - i]
                }
            }
            for i in (pad + nextLen)..<n {
                let dst = outOffset + n + i
                if dst >= 0 && dst < frameOut[ch].count {
                    frameOut[ch][dst] = 0
                }
            }
        }
    }

    private func decodeBlock(br: inout BitReader) -> Bool {
        if useVariableBlockLen {
            var n = 0
            var tmp = nbBlockSizes - 1
            while tmp > 0 { tmp >>= 1; n += 1 }
            if resetBlockLengths {
                resetBlockLengths = false
                var v = br.readBits(n)
                if v >= nbBlockSizes { return false }
                prevBlockLenBits = frameLenBits - v
                v = br.readBits(n)
                if v >= nbBlockSizes { return false }
                blockLenBits = frameLenBits - v
            } else {
                prevBlockLenBits = blockLenBits
                blockLenBits = nextBlockLenBits
            }
            let v = br.readBits(n)
            if v >= nbBlockSizes { return false }
            nextBlockLenBits = frameLenBits - v
        } else {
            prevBlockLenBits = frameLenBits
            blockLenBits = frameLenBits
            nextBlockLenBits = frameLenBits
        }

        blockLen = 1 << blockLenBits
        guard blockPos + blockLen <= frameLen else { return false }

        if channels == 2 {
            msStereo = br.readBit() != 0
        } else {
            msStereo = false
        }

        var anyCoded = false
        for ch in 0..<channels {
            let c = br.readBit() != 0
            channelCoded[ch] = c
            if c { anyCoded = true }
        }

        let bsize = frameLenBits - blockLenBits
        var totalGain = 1
        if anyCoded {
            while true {
                let a = br.readBits(7)
                totalGain += a
                if a != 127 { break }
                if br.bitsLeft <= 0 { return false }
            }
        }
        let coefNbBits = Self.totalGainToBits(totalGain)
        let nbCoefs = coefsEnd[bsize] - coefsStart

        if anyCoded, blockLenBits == frameLenBits || br.readBit() != 0 {
            for ch in 0..<channels where channelCoded[ch] {
                if useExpVLC {
                    if !decodeExpVLC(ch: ch, br: &br) { return false }
                }
            }
        }

        for ch in 0..<channels where channelCoded[ch] {
            guard exponentsInitialized[ch] else { return false }
            let tSlot = (ch == 1 && msStereo) ? 1 : 0
            if !decodeRunLevel(ch: ch, tableSlot: tSlot, maxCount: nbCoefs, coefNbBits: coefNbBits, br: &br) {
                return false
            }
        }

        let mdctNorm = 1.0 / (Float(blockLen) * 16384.0)
        for ch in 0..<channels {
            for i in 0..<blockLen { coefs[ch][i] = 0 }
            guard channelCoded[ch] else { continue }
            let mult = powf(10.0, Float(totalGain) * 0.05) / max(1e-12, maxExponent[ch]) * mdctNorm
            let expShift = bsize - exponentsBsize[ch]
            for i in 0..<nbCoefs {
                let bin = coefsStart + i
                let expIdx = expShift >= 0 ? (bin << expShift) : (bin >> (-expShift))
                let expVal = exponents[ch][min(expIdx, exponents[ch].count - 1)]
                coefs[ch][bin] = Float(coefs1[ch][i]) * expVal * mult
            }
        }

        if channels == 2 && msStereo {
            for i in 0..<blockLen {
                let a = coefs[0][i]
                let b = coefs[1][i]
                coefs[0][i] = a + b
                coefs[1][i] = a - b
            }
        }

        let plan = imdctPlans[bsize]
        for ch in 0..<channels {
            plan.transform(coefs[ch], into: &mdctOut)
            applyWindow(ch: ch)
        }

        blockPos += blockLen
        return !br.hasReadPastEnd
    }

    private func decodeFrame(br: inout BitReader, pcmOut: inout [Int16]) throws(WMAError) {
        blockPos = 0
        while blockPos < frameLen {
            guard decodeBlock(br: &br) else { throw .corruptData }
        }
        if hasDecodedFrame { try appendFrame(to: &pcmOut) }
        hasDecodedFrame = true
        for ch in 0..<channels {
            for i in 0..<frameLen {
                frameOut[ch][i] = frameOut[ch][frameLen + i]
                frameOut[ch][frameLen + i] = 0
            }
        }
    }

    private func appendFrame(to pcmOut: inout [Int16]) throws(WMAError) {
        guard pcmOut.count + frameLen * channels <= maxSampleCount else { throw .outputTooLarge }
        for i in 0..<frameLen {
            for ch in 0..<channels {
                let sample = (frameOut[ch][i] * 32768).rounded(.toNearestOrEven)
                pcmOut.append(Int16(max(-32768, min(32767, sample))))
            }
        }
    }

    func appendLastOverlap(to pcmOut: inout [Int16]) throws(WMAError) {
        if hasDecodedFrame { try appendFrame(to: &pcmOut) }
    }

    func decodeSuperframe(_ packet: [UInt8], pcmOut: inout [Int16]) throws(WMAError) {
        var br = BitReader(data: packet)
        guard useBitReservoir else {
            try decodeFrame(br: &br, pcmOut: &pcmOut)
            return
        }
        let index = br.readBits(4)
        guard superframeIndex.map({ index == ($0 + 1) & 15 }) ?? true else { throw .corruptData }
        superframeIndex = index
        let frameStarts = br.readBits(4)
        let bitOffset = br.readBits(byteOffsetBits + 3)
        guard bitOffset <= br.bitsLeft else { throw .corruptData }
        let afterHeaderBit = br.bitPos

        if !lastSuperframe.isEmpty {
            var stitched = [UInt8]()
            var acc: UInt8 = 0
            var accBits = 0
            var oldBr = BitReader(data: lastSuperframe, bitPos: lastBitOffset)
            while oldBr.bitsLeft >= 8 { stitched.append(UInt8(oldBr.readBits(8))) }
            let remOld = oldBr.bitsLeft
            if remOld > 0 {
                acc = UInt8(oldBr.readBits(remOld))
                accBits = remOld
            }
            var remNew = min(bitOffset, br.bitsLeft)
            while remNew > 0 {
                let b = br.readBit()
                acc = (acc << 1) | UInt8(b)
                accBits += 1
                remNew -= 1
                if accBits == 8 {
                    stitched.append(acc); acc = 0; accBits = 0
                }
            }
            if accBits > 0 { stitched.append(acc << (8 - accBits)) }
            var frameBr = BitReader(data: stitched)
            try decodeFrame(br: &frameBr, pcmOut: &pcmOut)
        }

        br.bitPos = afterHeaderBit + bitOffset
        resetBlockLengths = true

        for _ in 0..<max(0, frameStarts - 1) {
            try decodeFrame(br: &br, pcmOut: &pcmOut)
        }

        if frameStarts > 0, br.bitsLeft > 0 {
            lastSuperframe = packet
            lastBitOffset = br.bitPos
        } else {
            lastSuperframe.removeAll(keepingCapacity: true)
            lastBitOffset = 0
        }
    }
}
