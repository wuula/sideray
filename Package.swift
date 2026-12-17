// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SideRay",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "SideRay",
            path: "Sources/SideRay",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(
            name: "SideRayTests",
            dependencies: ["SideRay"],
            path: "Tests/SideRayTests"
        ),
    ]
)
