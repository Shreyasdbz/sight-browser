// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
import PackageDescription

let package = Package(
  name: "SightCore",
  platforms: [.macOS("15.4")],
  products: [.library(name: "SightCore", targets: ["SightCore"])],
  targets: [
    .target(name: "SightCore"),
    .testTarget(name: "SightCoreTests", dependencies: ["SightCore"]),
  ]
)
