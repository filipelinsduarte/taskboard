// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TaskBoard",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "TaskBoard", targets: ["TaskBoardV2"]),
        .executable(name: "taskos", targets: ["TaskOSCLI"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CProc", publicHeadersPath: "include"),
        .target(
            name: "Shared",
            dependencies: ["CSQLite", "CProc"],
            resources: [.process("Resources")]
        ),
        .executableTarget(name: "TaskOSCLI", dependencies: ["Shared"]),
        .executableTarget(name: "TaskBoardV2", dependencies: ["Shared"]),
        .testTarget(
            name: "SharedTests",
            dependencies: ["Shared"],
            resources: [.process("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
