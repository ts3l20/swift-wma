// SPDX-License-Identifier: LGPL-2.1-or-later

struct BitReader {
    let data: [UInt8]
    var bitPos: Int = 0
    private(set) var hasReadPastEnd = false
    var totalBits: Int { data.count * 8 }
    var bitsLeft: Int { totalBits - bitPos }

    @inline(__always)
    mutating func readBit() -> Int {
        guard bitPos < totalBits else { hasReadPastEnd = true; return 0 }
        let b = (Int(data[bitPos >> 3]) >> (7 - (bitPos & 7))) & 1
        bitPos += 1
        return b
    }

    @inline(__always)
    mutating func readBits(_ n: Int) -> Int {
        guard n > 0 else { return 0 }
        var v = 0
        var rem = n
        while rem > 0 {
            guard bitPos < totalBits else { hasReadPastEnd = true; return v << rem }
            let byteIdx = bitPos >> 3
            let bitOff = bitPos & 7
            let avail = 8 - bitOff
            let take = min(rem, avail)
            let shift = avail - take
            let mask = (1 << take) - 1
            v = (v << take) | ((Int(data[byteIdx]) >> shift) & mask)
            bitPos += take
            rem -= take
        }
        return v
    }

    @inline(__always)
    func peekBits(_ n: Int) -> UInt32 {
        var copy = self
        return UInt32(copy.readBits(n))
    }
}
