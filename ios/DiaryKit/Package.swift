// swift-tools-version: 6.2
import PackageDescription

// What the iPhone app knows without a screen: the server's answers, the API client, the entry form's
// state and the entries kept offline. It holds no dose or factor rule; those stay in core/.
let package = Package(
    name: "DiaryKit",
    defaultLocalization: "de",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "DiaryKit", targets: ["DiaryKit"])],
    targets: [
        .target(name: "DiaryKit"),
        .testTarget(name: "DiaryKitTests", dependencies: ["DiaryKit"]),
    ]
)
