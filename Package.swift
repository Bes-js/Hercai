// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Hercai",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Hercai", targets: ["HercaiApp"]),
        .library(name: "HercaiCore", targets: ["HercaiCore"]),
        .library(name: "HercaiModels", targets: ["HercaiModels"]),
        .library(name: "HercaiCapture", targets: ["HercaiCapture"]),
        .library(name: "HercaiActions", targets: ["HercaiActions"]),
        .library(name: "HercaiOverlay", targets: ["HercaiOverlay"])
    ],
    targets: [
        .target(
            name: "HercaiCore",
            path: "Sources/HercaiCore"
        ),
        .target(
            name: "HercaiModels",
            dependencies: ["HercaiCore"],
            path: "Sources/HercaiModels",
            resources: [
                .copy("Resources/models-catalog.json")
            ]
        ),
        .target(
            name: "HercaiCapture",
            dependencies: ["HercaiCore"],
            path: "Sources/HercaiCapture"
        ),
        .target(
            name: "HercaiActions",
            dependencies: ["HercaiCore"],
            path: "Sources/HercaiActions"
        ),
        .target(
            name: "HercaiOverlay",
            dependencies: ["HercaiCore"],
            path: "Sources/HercaiOverlay"
        ),
        .executableTarget(
            name: "HercaiApp",
            dependencies: [
                "HercaiCore",
                "HercaiModels",
                "HercaiCapture",
                "HercaiActions",
                "HercaiOverlay"
            ],
            path: "Sources/HercaiApp",
            resources: [
                .copy("Resources/hercai-mark.png"),
                .copy("Resources/hercai-mascot.svg"),
                .copy("Resources/hercai-tray-mark.png"),
                .copy("Resources/hercai-wordmark.png"),
                .copy("Resources/provider-antigravity.png"),
                .copy("Resources/provider-cerebras.png"),
                .copy("Resources/provider-claude.png"),
                .copy("Resources/provider-claudecode.png"),
                .copy("Resources/provider-codex.png"),
                .copy("Resources/provider-gemini.png"),
                .copy("Resources/provider-groq.png"),
                .copy("Resources/provider-nvidia.png"),
                .copy("Resources/provider-ollama.png"),
                .copy("Resources/provider-openai.png"),
                .copy("Resources/provider-openrouter.png"),
                .copy("Resources/model-qwen.png"),
                .copy("Resources/model-meta.png"),
                .copy("Resources/model-deepseek.png"),
                .copy("Resources/model-mistral.png"),
                .copy("Resources/model-grok.png"),
                .copy("Resources/model-minimax.png"),
                .copy("Resources/model-kimi.png"),
                .copy("Resources/model-glm.png")
            ]
        ),
        .testTarget(
            name: "HercaiTests",
            dependencies: [
                "HercaiCore",
                "HercaiModels",
                "HercaiActions",
                "HercaiCapture",
                "HercaiOverlay"
            ],
            path: "Tests/HercaiTests"
        )
    ]
)
