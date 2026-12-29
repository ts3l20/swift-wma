# swift-wma

Decode WMA (Windows Media Audio) files in pure Swift.

macOS cannot play WMA files without extra software. This package turns a WMA file into 16-bit sound samples, a WAV file, or an `AVAudioPCMBuffer`. It has no dependencies. It started as part of a project to run an old Windows game natively on a Mac.

## Use the library

Add these two lines to your `Package.swift`:

```swift
// in the package dependencies
.package(url: "https://github.com/ts3l20/swift-wma", from: "0.1.0")

// in the dependencies of your target
.product(name: "WMA", package: "swift-wma")
```

```swift
import AVFAudio
import WMA

func makePlayer(for url: URL) throws -> AVAudioPlayer {
    let file = try WMAFile(data: Data(contentsOf: url))
    let audio = try file.decode()
    return try AVAudioPlayer(data: audio.wavData())
}
```

`decode()` works on the whole file at once and is slow for long files. In an app, load and decode away from the main actor:

```swift
func loadAudio(from url: URL) async throws -> PCMAudio {
    try await Task.detached {
        try WMAFile(data: Data(contentsOf: url)).decode()
    }.value
}
```

- `file.format` gives the sample rate, channel count, and bit rate before decoding.
- `audio.samples` holds the samples. Stereo order is left, right, left, right.
- `audio.makeBuffer()` gives a buffer for `AVAudioEngine`.
- `decode(maxPCMBytes:)` limits the size of the samples. The default is 1 GiB, about 101 minutes of 44.1 kHz stereo.

The package does not play audio. Volume, looping, and interruptions belong to your app.

## Use the command-line tool

```bash
swift run -c release wma2wav input.wma output.wav
```

## Supported files

| Input | Result |
|---|---|
| WMA v2, 44.1 kHz, mono from about 27 kbit/s or stereo from about 34 kbit/s | Decodes |
| WMA v2 at lower bit rates or other sample rates, or without VLC (variable-length code) exponents | `unsupportedFeature` |
| Encrypted files, or files with several audio streams | `unsupportedFeature` |
| WMA v1, WMA Pro, WMA Lossless, WMA Voice | `unsupportedCodec` |
| Missing or incomplete sound packets, or other detected damage | `corruptData` |

The file size in the header is not checked, because it does not affect the sound. A changed byte inside the sound data can go undetected and decode as wrong sound.

Microsoft's encoder adds a short delay at the start, and the decoder uses the duration in the header to remove it. If that duration is slightly too short, the first 46 ms of real sound is removed too.

If a file plays in another program but fails here, please open an issue. Name the program that made the file, and do not attach music that you may not share.

## Requirements

Swift 6. The tests run on macOS 13 or later and on Linux. The package also builds for iOS 16 and watchOS 9 or later, but the tests do not run there. Windows and WebAssembly are not tested.

`makeBuffer()` is available only on Apple platforms.

## Tests

```bash
swift test
```

On a 64-bit computer, `Tests/test-32-bit-limits.sh` runs the same tests with the number limits of a 32-bit platform.

The tests use generated sounds and do not need FFmpeg. `Tests/WMATests/Fixtures/make-fixtures.sh` rebuilds the sounds with FFmpeg. The test sounds do not cover variable block sizes or the bit reservoir (frames that continue across packets), because FFmpeg's encoder does not produce them. Both were checked by hand against FFmpeg 9.1 with music from a game, which cannot be included here.

## Source and license

This package is a Swift port of FFmpeg's WMA decoder, with changes. It is not part of FFmpeg, and the FFmpeg project does not endorse it.

| File in this package | Source in FFmpeg (`libavcodec`) |
|---|---|
| `WMAv2Decoder.swift` | `wma.c`, `wmadec.c` |
| `WMATables.swift` | `wmadata.h`, `wma_freqs.c`, `aactab.c` |

The tables are identical to those in FFmpeg 9.1 (commit `74e4393595cf`). Those FFmpeg files are licensed under the GNU Lesser General Public License, version 2.1 or later. This whole package uses the same license: see [LICENSE](LICENSE).

If you distribute an app that contains this package, read section 6 of the license first. Among other duties, people who receive the app must be able to use it with a changed version of this package.
