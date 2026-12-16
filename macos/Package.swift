// swift-tools-version:5.10
// Charon — app macOS native. Le noyau (format, moteur FM) ignore l'interface,
// comme dans la version Python, qui lui sert de référence.
import PackageDescription

let package = Package(
    name: "Charon",
    platforms: [.macOS("12.3")],
    targets: [
        .target(name: "CharonCore", path: "Sources/CharonCore"),
        .target(name: "CharonIO", dependencies: ["CharonCore"], path: "Sources/CharonIO"),
        .executableTarget(name: "Charon", dependencies: ["CharonCore", "CharonIO"],
                          path: "Sources/Charon"),
        .executableTarget(name: "CharonCheck", dependencies: ["CharonCore", "CharonIO"],
                          path: "Sources/CharonCheck"),
    ]
)
