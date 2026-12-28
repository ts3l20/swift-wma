// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation

struct IMDCTPlan {
    let n: Int
    let n2: Int
    let cosPre: [Float]
    let sinPre: [Float]
    let bitRev: [Int]
    let twRe: [Float]
    let twIm: [Float]
    let window: [Float]

    init(blockLen: Int) {
        self.n = blockLen
        self.n2 = blockLen / 2
        var cPre = [Float](repeating: 0, count: n2)
        var sPre = [Float](repeating: 0, count: n2)
        let twoN = Double(2 * blockLen)
        for k in 0..<n2 {
            let ang = 2.0 * Double.pi * (Double(k) + 0.125) / twoN
            cPre[k] = Float(cos(ang))
            sPre[k] = Float(sin(ang))
        }
        self.cosPre = cPre
        self.sinPre = sPre

        let m = n2
        var logM = 0
        var tmp = m
        while tmp > 1 { tmp >>= 1; logM += 1 }
        var br = [Int](repeating: 0, count: m)
        for i in 0..<m {
            var x = i, rev = 0
            for _ in 0..<logM { rev = (rev << 1) | (x & 1); x >>= 1 }
            br[i] = rev
        }
        self.bitRev = br
        var tr = [Float](repeating: 0, count: m / 2)
        var ti = [Float](repeating: 0, count: m / 2)
        for k in 0..<(m / 2) {
            let ang = -2.0 * Double.pi * Double(k) / Double(m)
            tr[k] = Float(cos(ang))
            ti[k] = Float(sin(ang))
        }
        self.twRe = tr
        self.twIm = ti

        var win = [Float](repeating: 0, count: blockLen)
        for i in 0..<blockLen {
            win[i] = Float(sin((Double(i) + 0.5) * Double.pi / Double(2 * blockLen)))
        }
        self.window = win
    }

    func transform(_ input: [Float], into output: inout [Float]) {
        let m = n2
        var re = [Float](repeating: 0, count: m)
        var im = [Float](repeating: 0, count: m)

        for k in 0..<m {
            let p = input[2 * k]
            let q = input[n - 1 - 2 * k]
            let c = cosPre[k]
            let s = sinPre[k]
            let dst = bitRev[k]
            re[dst] = p * c + q * s
            im[dst] = q * c - p * s
        }

        var step = 1
        while step < m {
            let half = step
            step <<= 1
            let strideTw = m / step
            var base = 0
            while base < m {
                var twIdx = 0
                for j in 0..<half {
                    let wr = twRe[twIdx]
                    let wi = twIm[twIdx]
                    let u = base + j
                    let v = u + half
                    let tr = re[v] * wr - im[v] * wi
                    let ti = re[v] * wi + im[v] * wr
                    re[v] = re[u] - tr
                    im[v] = im[u] - ti
                    re[u] += tr
                    im[u] += ti
                    twIdx += strideTw
                }
                base += step
            }
        }

        for k in 0..<m {
            let c = cosPre[k]
            let s = sinPre[k]
            let r = re[k]
            let q = im[k]
            let zr = r * c + q * s
            let zi = q * c - r * s
            let idxA = n2 + 2 * k
            let idxB = n + n2 - 1 - 2 * k
            output[idxA] = -zi
            output[idxB] = zr
        }
        for i in 0..<n2 {
            output[n2 - 1 - i] = -output[n2 + i]
        }
        let threeN2 = n + n2
        for i in 0..<n2 {
            output[threeN2 + i] = output[threeN2 - 1 - i]
        }
    }
}
