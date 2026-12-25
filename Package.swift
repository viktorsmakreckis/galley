// swift-tools-version: 6.0

import PackageDescription

/// The app and GalleyCore are tested as they ship, with -O. The code of the tests doesn't ship, and optimizing it took
/// more than half of the time of a test build.
let testSettings: [SwiftSetting] = [.unsafeFlags(["-Onone"])]

let package = Package(
    name: "Galley",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "GalleyCore",
            targets: ["GalleyCore"]
        ),
        .executable(
            name: "GalleyApp",
            targets: ["GalleyApp"]
        )
    ],
    targets: [
        .target(
            name: "CTreeSitter",
            exclude: [
                "LICENSE",
                "src/unicode/LICENSE",
                "src/alloc.c",
                "src/get_changed_ranges.c",
                "src/language.c",
                "src/lexer.c",
                "src/node.c",
                "src/parser.c",
                "src/point.c",
                "src/query.c",
                "src/stack.c",
                "src/subtree.c",
                "src/tree.c",
                "src/tree_cursor.c",
                "src/wasm_store.c"
            ],
            sources: ["src/lib.c"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .unsafeFlags(["-O3", "-Wno-shorten-64-to-32"])
            ]
        ),
        .target(
            name: "CTreeSitterMarkdown",
            dependencies: ["CTreeSitter"],
            exclude: ["LICENSE"],
            sources: [
                "src/parser.c",
                "src/scanner.c"
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .unsafeFlags(["-O3"])
            ]
        ),
        .target(
            name: "CTreeSitterMarkdownInline",
            dependencies: ["CTreeSitter"],
            exclude: ["LICENSE"],
            sources: [
                "src/parser.c",
                "src/scanner.c"
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .unsafeFlags(["-O3"])
            ]
        ),
        .target(
            name: "GalleyCore",
            dependencies: [
                "CTreeSitter",
                "CTreeSitterMarkdown",
                "CTreeSitterMarkdownInline"
            ]
        ),
        .executableTarget(
            name: "GalleyApp",
            dependencies: [
                "GalleyCore"
            ]
        ),
        .testTarget(
            name: "GalleyCoreTests",
            dependencies: [
                "GalleyCore",
                "CTreeSitter",
                "CTreeSitterMarkdown",
                "CTreeSitterMarkdownInline"
            ],
            swiftSettings: testSettings
        ),
        .testTarget(
            name: "GalleyAppTests",
            dependencies: [
                "GalleyApp",
                "GalleyCore",
                "CTreeSitter",
                "CTreeSitterMarkdown",
                "CTreeSitterMarkdownInline"
            ],
            swiftSettings: testSettings
        )
    ],
    swiftLanguageModes: [.v6],
    cLanguageStandard: .c11
)
