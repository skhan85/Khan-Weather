// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WeatherCore",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .tvOS(.v17), // Khan Weather for Apple TV (TV/)
        .macOS(.v14), // lets `swift test` run on a Mac or CI runner
    ],
    products: [
        .library(name: "WeatherCore", targets: ["WeatherCore"]),
    ],
    targets: [
        .target(name: "WeatherCore"),
        // Hourly live-data check of "now" for Milton (see .github/workflows/now-check.yml).
        .executableTarget(name: "NowCheck", dependencies: ["WeatherCore"]),
        // What the app shows for a place, for the daily comparison with other apps (.github/workflows/app-forecast-log.yml).
        .executableTarget(name: "AppForecast", dependencies: ["WeatherCore"]),
        .testTarget(name: "WeatherCoreTests", dependencies: ["WeatherCore"]),
    ]
)
