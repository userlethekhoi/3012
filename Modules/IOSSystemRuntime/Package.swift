// swift-tools-version: 5.10
import PackageDescription

let v306Base = "https://github.com/holzschu/ios_system/releases/download/v3.0.6"

let package = Package(
    name: "IOSSystemRuntime",
    platforms: [.iOS(.v15)],
    products: [
        .library(
            name: "IOSSystemRuntime",
            targets: ["ios_system", "awk", "curl_ios", "libssh2", "openssl", "files", "shell", "tar", "text"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "libssh2",
            url: "https://github.com/holzschu/libssh2-apple/releases/download/v1.11.0/libssh2-dynamic.xcframework.zip",
            checksum: "cacfe1789b197b727119f7e32f561eaf9acc27bf38cd19975b74fce107f868a6"
        ),
        .binaryTarget(
            name: "openssl",
            url: "https://github.com/holzschu/openssl-apple/releases/download/v1.1.1w/openssl-dynamic.xcframework.zip",
            checksum: "329e8317cf9bee8e138da5d032330a7a1bd2473cf44c9c083cb2f0636abb8b80"
        ),
        .binaryTarget(
            name: "ios_system",
            url: "\(v306Base)/ios_system.xcframework.zip",
            checksum: "c9c6dc4cde45cc271ccc8bd0553ce4d3149eced1f0ee3d9e0ce01885d93526e6"
        ),
        .binaryTarget(
            name: "awk",
            url: "\(v306Base)/awk.xcframework.zip",
            checksum: "675d3b2e3b5ba60ae1a727528b2cf5e11eda262d404c1e9708dc7e061898df86"
        ),
        .binaryTarget(
            name: "curl_ios",
            url: "\(v306Base)/curl_ios.xcframework.zip",
            checksum: "f9a74e005115aad3b51dd8daa2fb4727eb8425018805d7dd2973e598af65f968"
        ),
        .binaryTarget(
            name: "files",
            url: "\(v306Base)/files.xcframework.zip",
            checksum: "5db63958f686cc79f107bafd0d50feff32fb2b64d0dd976478c5dd405f7600b0"
        ),
        .binaryTarget(
            name: "shell",
            url: "\(v306Base)/shell.xcframework.zip",
            checksum: "89da3b8bd7f83e42a2311aeac54c38acc7a2f9c2fc0d0d27f75897b393cdfec2"
        ),
        .binaryTarget(
            name: "tar",
            url: "\(v306Base)/tar.xcframework.zip",
            checksum: "74146ae19720d3d885d181bce4be2b6b92f11d306a47aa07486bf0dd35fc8f68"
        ),
        .binaryTarget(
            name: "text",
            url: "\(v306Base)/text.xcframework.zip",
            checksum: "9eef16c23ddaa03d5f28ce2183737b1dbdcfb06e6dc46035a404d9e0f3828604"
        )
    ]
)
