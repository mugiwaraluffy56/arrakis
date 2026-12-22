// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arrakis",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ArrakisCore", targets: ["ArrakisCore"]),
        .library(name: "ArrakisProtocol", targets: ["ArrakisProtocol"]),
        .library(name: "ArrakisTransport", targets: ["ArrakisTransport"]),
        .library(name: "ArrakisHost", targets: ["ArrakisHost"]),
        .library(name: "ArrakisClient", targets: ["ArrakisClient"]),
        .library(name: "ArrakisMCP", targets: ["ArrakisMCP"]),
        .executable(name: "arrakis-mcp", targets: ["arrakis-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
    ],
    targets: [
        .target(name: "ArrakisCore"),
        .target(name: "ArrakisProtocol", dependencies: ["ArrakisCore"]),
        .target(name: "ArrakisTransport", dependencies: ["ArrakisProtocol"]),
        .target(name: "ArrakisHost", dependencies: ["ArrakisCore", "ArrakisProtocol", "ArrakisTransport"]),
        .target(name: "ArrakisClient", dependencies: ["ArrakisCore", "ArrakisProtocol", "ArrakisTransport"]),
        .target(name: "ArrakisMCP", dependencies: ["ArrakisCore", .product(name: "MCP", package: "swift-sdk")]),
        .executableTarget(name: "arrakis-mcp", dependencies: ["ArrakisMCP"], path: "mcp/arrakis-mcp"),
        .testTarget(name: "ArrakisCoreTests", dependencies: ["ArrakisCore"]),
        .testTarget(name: "ArrakisProtocolTests", dependencies: ["ArrakisProtocol"]),
        .testTarget(name: "ArrakisIntegrationTests", dependencies: ["ArrakisHost", "ArrakisClient"]),
        .testTarget(name: "ArrakisMCPTests", dependencies: ["ArrakisMCP", .product(name: "MCP", package: "swift-sdk")]),
    ]
)
