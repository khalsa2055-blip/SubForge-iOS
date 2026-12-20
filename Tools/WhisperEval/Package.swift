// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "WhisperEval",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "WhisperEval", targets: ["WhisperEval"])],
    dependencies: [.package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.2.0")],
    targets: [.executableTarget(name: "WhisperEval", dependencies: [.product(name: "WhisperKit", package: "argmax-oss-swift")])]
)
