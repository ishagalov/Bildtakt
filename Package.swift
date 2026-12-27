// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "Bildtakt", platforms: [.macOS(.v14)], targets: [
 .executableTarget(name: "Bildtakt"),
 .testTarget(name: "BildtaktTests", dependencies: ["Bildtakt"])
])
