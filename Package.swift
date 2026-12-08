// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BackupVideo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "BackupVideo", targets: ["BackupVideo"])
    ],
    targets: [
        .executableTarget(
            name: "BackupVideo",
            path: ".",
            exclude: [
                "README.md", "AGENTS.md", "Resources", "Essai",
                "build_and_run.sh",
                "Tests", "Docs", "Scripts", "VERSION", "scratch", "AppIcon.icns", "Gemini_Generated_Image_.png", "release.sh", "generate_test_environment.sh"
            ],
            sources: [
                "Models",
                "Services",
                "ViewModels",
                "Views",
                "BackupVideoApp.swift"
            ]
        ),
        .testTarget(
            name: "BackupVideoTests", dependencies: ["BackupVideo"], path: "Tests",
            exclude: ["run_reliability.sh", "run_preferences_regression.sh", "swift_environment.sh", "PreferencesRegressionTests.swift"],
            sources: ["SuiteTests.swift", "ReliabilityHarness.swift", "ArchiveRegressionTests.swift", "EngineRegressionTests.swift", "UpdateRoutingTests.swift"]
        )
    ]
)
