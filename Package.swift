// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BitwardenSSHHelper",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentCore", targets: ["AgentCore"]),
        .executable(name: "BitwardenSSHHelper", targets: ["BitwardenSSHHelper"]),
    ],
    targets: [
        .target(name: "AgentCore"),
        .executableTarget(name: "BitwardenSSHHelper", dependencies: ["AgentCore"]),
        .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore"]),
    ]
)
