#!/bin/sh
# Runs the tests in a temporary copy where Int conversions stop at the 32-bit limits.
# Int arithmetic stays 64-bit, so this does not replace a run on a 32-bit platform.
set -eu
cd "$(dirname "$0")/.."
copy=$(mktemp -d)
trap 'rm -rf "$copy"' EXIT
cp -R Package.swift Sources Tests "$copy"
cat > "$copy/Sources/WMA/Int32Limits.swift" <<'SWIFT'
extension Int {
    static var max: Int { Int(Int32.max) }
    init(clamping value: UInt32) { self = Int(Int32(clamping: value)) }
    init(clamping value: UInt64) { self = Int(Int32(clamping: value)) }
}
SWIFT
cat > "$copy/Tests/WMATests/Int32LimitsTests.swift" <<'SWIFT'
import Testing
@testable import WMA

@Test func limitsAreActive() throws {
    var reader = BoundedReader(bytes: [0xFF, 0xFF, 0xFF, 0xFF], position: 0, end: 4)
    #expect(try reader.field(3) == Int(Int32.max))
}
SWIFT
swift test --package-path "$copy"
