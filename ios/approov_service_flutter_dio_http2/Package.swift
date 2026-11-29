// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "approov_service_flutter_dio_http2",
    platforms: [
        .iOS("12.0")
    ],
    products: [
        .library(name: "approov-service-flutter-dio-http2", targets: ["approov_service_flutter_dio_http2"])
    ],
    dependencies: [
        .package(url: "https://github.com/approov/approov-ios-sdk.git", "3.7.0"..<"3.8.0")
    ],
    targets: [
        .target(
            name: "approov_service_flutter_dio_http2",
            dependencies: [
                .product(name: "Approov", package: "approov-ios-sdk")
            ],
            cSettings: [
                .headerSearchPath("include/approov_service_flutter_dio_http2")
            ]
        )
    ]
)
