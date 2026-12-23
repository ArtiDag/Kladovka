// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotchHub",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "NotchHub", targets: ["NotchHub"]),
        .library(name: "MediaRemoteBridge", type: .dynamic, targets: ["MediaRemoteBridge"])
    ],
    targets: [
        .executableTarget(
            name: "NotchHub",
            path: "Sources/NotchHub"
        ),
        // Небольшая dylib, которую загружает /usr/bin/perl, чтобы читать «Сейчас играет»
        // на macOS 15.4+ (там Apple закрыла MediaRemote для сторонних приложений).
        .target(
            name: "MediaRemoteBridge",
            path: "Sources/MediaRemoteBridge",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("Foundation")]
        )
    ]
)
