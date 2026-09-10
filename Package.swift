// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "NVMeMonitor",
    platforms: [.macOS(.v15)],
    targets: [
        .target(
            name: "CNVMeSMART",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "NVMeCore",
            dependencies: ["CNVMeSMART"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(name: "NVMeMonitor", dependencies: ["NVMeCore"]),
        .executableTarget(name: "NVMeProbe", dependencies: ["NVMeCore"]),
    ]
)
