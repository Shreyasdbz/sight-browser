// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
import PackageDescription

let package = Package(
  name: "SightCore",
  platforms: [.macOS("15.4")],
  products: [.library(name: "SightCore", targets: ["SightCore"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1"),
    .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
  ],
  targets: [
    .target(
      name: "SightCore",
      dependencies: [
        // CryptoKit supplies this API on macOS. A second explicit Crypto product
        // alongside _CryptoExtras makes Xcode link a missing framework.
        .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        .product(name: "_CryptoExtras", package: "swift-crypto"),
        .product(name: "ZIPFoundation", package: "ZIPFoundation"),
      ]),
    .testTarget(name: "SightCoreTests", dependencies: ["SightCore"]),
  ]
)
