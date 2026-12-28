// SPDX-License-Identifier: LGPL-2.1-or-later

import Foundation
import WMA

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("wma2wav: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("usage: wma2wav input.wma output.wav")
}
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
do {
    let audio = try WMAFile(data: Data(contentsOf: input)).decode()
    try audio.wavData().write(to: output, options: .atomic)
} catch let error as WMAError {
    fail("cannot decode \(input.lastPathComponent): \(error)")
} catch {
    fail(error.localizedDescription)
}
