// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "punk_macos",
  platforms: [.macOS(.v12)],
  products: [.library(name: "punk-macos", targets: ["punk_macos"])],
  dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
  targets: [
    .target(
      name: "punk_macos",
      dependencies: [
        "PunkVirtualDisplay",
        .product(name: "FlutterFramework", package: "FlutterFramework"),
      ]
    ),
    .target(
      name: "PunkVirtualDisplay",
      linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]
    ),
  ]
)
