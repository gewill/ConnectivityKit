// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ConnectivityKit",
  platforms: [.iOS(.v16), .macOS(.v13)],
  products: [.library(name: "ConnectivityCore", targets: ["ConnectivityCore"])],
  targets: [
    .target(name: "ConnectivityCore"),
    .testTarget(name: "ConnectivityCoreTests", dependencies: ["ConnectivityCore"])
  ]
)
