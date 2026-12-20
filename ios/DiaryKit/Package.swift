// swift-tools-version: 6.2
import PackageDescription

// What the iPhone app knows without a screen: the server's answers, the API client, the entry form's
// state, the entries kept offline and the Rust core they are calculated with. No dose or factor rule is
// written here; DiabetesCore.xcframework is core/, built by `python3 core/build_ios.py`.
let package = Package(
    name: "DiaryKit",
    defaultLocalization: "de",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "DiaryKit", targets: ["DiaryKit"])],
    targets: [
        .binaryTarget(name: "DiabetesCore", path: "DiabetesCore.xcframework"),
        .target(name: "DiaryKit", dependencies: ["DiabetesCore"]),
        .testTarget(name: "DiaryKitTests", dependencies: ["DiaryKit"]),
    ]
)
