// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "StoryBloom", platforms: [.macOS(.v13)], products: [.executable(name: "StoryBloom", targets: ["StoryBloom"])], targets: [.executableTarget(name: "StoryBloom")])
