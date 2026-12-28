// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "swift-wma",
  platforms: [
    .macOS(.v13),
    .iOS(.v16),
    .watchOS(.v9),
  ],
  products: [
    .library(name: "WMA", targets: ["WMA"]),
    .executable(name: "wma2wav", targets: ["wma2wav"]),
  ],
  targets: [
    .target(name: "WMA"),
    .executableTarget(name: "wma2wav", dependencies: ["WMA"]),
    .testTarget(
      name: "WMATests",
      dependencies: ["WMA"],
      resources: [.copy("Fixtures")]
    ),
  ]
)
