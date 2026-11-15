// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Typstability",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/CodeEditApp/CodeEditSourceEditor.git", exact: "0.15.2"),
        .package(url: "https://github.com/CodeEditApp/CodeEditTextView.git", exact: "0.12.1"),
        .package(url: "https://github.com/CodeEditApp/CodeEditLanguages.git", exact: "0.1.20")
    ],
    targets: [
        .systemLibrary(name: "TypstabilityEngine", path: "include"),
        .executableTarget(
            name: "Typstability",
            dependencies: [
                "TypstabilityEngine",
                .product(name: "CodeEditSourceEditor", package: "CodeEditSourceEditor"),
                .product(name: "CodeEditTextView", package: "CodeEditTextView"),
                .product(name: "CodeEditLanguages", package: "CodeEditLanguages")
            ],
            path: "macos/Sources/Typstability",
            linkerSettings: [.linkedLibrary("typstability_engine"), .linkedLibrary("iconv")]
        )
    ]
)
