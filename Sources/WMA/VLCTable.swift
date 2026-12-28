// SPDX-License-Identifier: LGPL-2.1-or-later

final class VLCTable {
    var left = [Int32]()
    var right = [Int32]()
    var lutSym = [Int32](repeating: -1, count: 512)
    var lutLen = [UInt8](repeating: 0, count: 512)

    init(codes: [UInt32], bits: [UInt8]) {
        left.append(0)
        right.append(0)
        for sym in 0..<codes.count {
            let len = Int(bits[sym])
            guard len > 0 else { continue }
            let code = codes[sym]
            if len <= 9 {
                let shift = 9 - len
                let base = Int(code) << shift
                let count = 1 << shift
                for i in 0..<count {
                    lutSym[base + i] = Int32(sym)
                    lutLen[base + i] = UInt8(len)
                }
            }
            var node = 0
            for b in stride(from: len - 1, through: 0, by: -1) {
                let bit = Int((code >> b) & 1)
                if b == 0 {
                    if bit == 0 { left[node] = -Int32(sym + 1) }
                    else { right[node] = -Int32(sym + 1) }
                } else {
                    let next = bit == 0 ? Int(left[node]) : Int(right[node])
                    if next > 0 {
                        node = next
                    } else {
                        let newNode = left.count
                        left.append(0)
                        right.append(0)
                        if bit == 0 { left[node] = Int32(newNode) }
                        else { right[node] = Int32(newNode) }
                        node = newNode
                    }
                }
            }
        }
    }

    @inline(__always)
    func decode(_ br: inout BitReader) -> Int {
        if br.bitsLeft >= 9 {
            let peek = Int(br.peekBits(9))
            let len = Int(lutLen[peek])
            if len > 0 {
                br.bitPos += len
                return Int(lutSym[peek])
            }
        }
        var node = 0
        while br.bitPos < br.totalBits {
            let bit = br.readBit()
            let next = bit == 0 ? left[node] : right[node]
            if next < 0 { return Int(-next - 1) }
            if next == 0 { return -1 }
            node = Int(next)
        }
        return -1
    }
}
