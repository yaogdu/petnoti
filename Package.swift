// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PetNoti",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PetNotiCore", targets: ["PetNotiCore"]),
        .executable(name: "PetNoti", targets: ["PetNoti"])
    ],
    targets: [
        .target(
            name: "PetNotiCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "PetNoti",
            dependencies: ["PetNotiCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "PetNotiCoreTests",
            dependencies: ["PetNotiCore"]
        )
    ]
)
