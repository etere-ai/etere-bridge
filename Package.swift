// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-2.0-or-later
import PackageDescription

let package = Package(
    name: "EtereBridge",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "EtereBridge", targets: ["EtereBridge"]), .executable(name: "RigKeeper", targets: ["RigKeeper"])],
    targets: [
        .target(
            name: "CLibUSB",
            path: "ThirdParty/libusb",
            exclude: ["COPYING", "AUTHORS", "libusb/module.modulemap"],
            sources: ["libusb"],
            publicHeadersPath: "libusb",
            // Upstream code, built as it came: its warnings are not ours to fix.
            cSettings: [.headerSearchPath("Xcode"), .headerSearchPath("libusb"), .unsafeFlags(["-w"])],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation"), .linkedFramework("Security")]
        ),
        .target(
            name: "CRTLSDR",
            dependencies: ["CLibUSB"],
            path: "ThirdParty",
            exclude: ["libusb", "airspyhf", "SOURCES", "librtlsdr/COPYING", "librtlsdr/AUTHORS"],
            sources: ["librtlsdr/src", "no-fc2580"],
            publicHeadersPath: "librtlsdr/include",
            cSettings: [.headerSearchPath("no-fc2580"), .unsafeFlags(["-w"])]
        ),
        .target(
            name: "CAirspyHF",
            dependencies: ["CLibUSB"],
            path: "ThirdParty/airspyhf",
            exclude: ["LICENSE.BSD"],
            sources: ["src"],
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-w"])]
        ),
        .target(name: "BridgeCore", dependencies: ["CRTLSDR", "CAirspyHF", "CLibUSB"]),
        // Keeps rigctld on a leash; see the file.
        .executableTarget(name: "RigKeeper"),
        .target(name: "BridgeUI", dependencies: ["BridgeCore"]),
        .executableTarget(name: "EtereBridge", dependencies: ["BridgeCore", "BridgeUI"]),
        // Never linked into the app: only the tests and the snapshot tool use it.
        .target(name: "SimulatedReceiver", dependencies: ["BridgeCore"], path: "Tests/SimulatedReceiver"),
        .executableTarget(name: "Snapshots", dependencies: ["BridgeUI", "SimulatedReceiver", "RigKeeper"], path: "Tools/Snapshots"),
        .testTarget(name: "BridgeCoreTests", dependencies: ["BridgeCore", "BridgeUI", "SimulatedReceiver", "RigKeeper"]),
    ],
    swiftLanguageModes: [.v6]
)
