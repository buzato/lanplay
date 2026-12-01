// swift-tools-version:6.0
import PackageDescription

// libchiaki is built by scripts/build-lib.sh into build/chiaki.
let root = Context.packageDirectory
let chiakiBuild = "\(root)/build/chiaki"
let brew = "/opt/homebrew"

let package = Package(
    name: "LANPlay",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CChiaki",
            path: "Sources/CChiaki",
            cSettings: [
                .unsafeFlags([
                    "-I\(root)/vendor/chiaki-ng/lib/include",
                    "-I\(chiakiBuild)/lib/include",
                    "-I\(brew)/opt/openssl@3/include",
                    "-I\(brew)/include",
                ]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "\(chiakiBuild)/lib/libchiaki.a",
                    "\(chiakiBuild)/third-party/libjerasure.a",
                    "\(chiakiBuild)/third-party/libgf_complete.a",
                    "\(chiakiBuild)/third-party/nanopb/libprotobuf-nanopb.a",
                    "\(chiakiBuild)/third-party/curl/lib/libcurl.a",
                    "\(brew)/opt/openssl@3/lib/libssl.a",
                    "\(brew)/opt/openssl@3/lib/libcrypto.a",
                    "-L\(brew)/lib",
                    "-lopus", "-ljson-c", "-lminiupnpc", "-levent",
                ]),
                .linkedLibrary("z"),
                .linkedFramework("CoreServices"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "LANPlay",
            dependencies: ["CChiaki"],
            path: "Sources/LANPlay",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LANPlayTests",
            dependencies: ["LANPlay"],
            path: "Tests/LANPlayTests"
        ),
    ]
)
