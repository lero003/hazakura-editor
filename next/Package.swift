// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Build the runtime with scripts/build-core-ai-runtime.sh so the locked,
// patched checkout and its macOS 27.2 deployment target stay out of the editor graph.
let coreAIRuntimeBuild = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD"] == "1"
let assembleCoreAIService = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY"] == "1"
let serviceProducts: [Product] = assembleCoreAIService ? [
    .executable(name: "HazakuraNextCoreAIService", targets: ["HazakuraNextCoreAIService"]),
] : []
let serviceTargets: [Target] = assembleCoreAIService ? [
    .executableTarget(name: "HazakuraNextCoreAIService", dependencies: ["HazakuraNextCore"]),
] : []
// Test-only executable; never part of the runtime lane or the default editor graph.
let sandboxProbeName = "HazakuraNextCoreAISandboxProbe"
let enableSandboxProbe = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE"] == "1"
let sandboxProbeProducts: [Product] = enableSandboxProbe ? [
    .executable(name: sandboxProbeName, targets: [sandboxProbeName]),
] : []
let sandboxProbeTargets: [Target] = enableSandboxProbe ? [
    .executableTarget(name: sandboxProbeName, dependencies: ["HazakuraNextCore"]),
] : []
let directReleaseBuild = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_DIRECT_RELEASE_BUILD"] == "1"
let editorTargets: [Target] = [
    .target(name: "HazakuraNextCore", exclude: directReleaseBuild ? [
        "AssistCoreAIHostOperations.swift", "AssistCoreAIManagedPack.swift", "AssistCoreAIServiceExecution.swift",
        "AssistCoreAIXPCClient.swift", "AssistCoreAIXPCExecutionOwner.swift", "AssistCoreAIXPCServiceListener.swift",
        "AssistCoreAIXPCServiceSession.swift",
    ] : []),
    .target(name: "HazakuraNextEditor", dependencies: ["HazakuraNextCore"]),
    .executableTarget(
        name: "HazakuraNext",
        dependencies: ["HazakuraNextCore", "HazakuraNextEditor"],
        exclude: directReleaseBuild ? ["AssistSystemBackend.swift", "CoreAIHostConfiguration.swift"] : [],
        swiftSettings: directReleaseBuild ? [.define("HAZAKURA_DIRECT_RELEASE")] : []
    ),
]
let package = directReleaseBuild ? Package(
    name: "HazakuraNextDirectRelease",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "HazakuraNext", targets: ["HazakuraNext"])],
    targets: editorTargets
) : coreAIRuntimeBuild ? Package(
    name: "HazakuraNextCoreAIRuntime",
    platforms: [.macOS("27.2")],
    products: [
        .library(name: "HazakuraNextCoreAIRuntime", targets: ["HazakuraNextCoreAIRuntime"]),
        .executable(name: "HazakuraNextCoreAIWorker", targets: ["HazakuraNextCoreAIWorker"]),
    ] + serviceProducts,
    dependencies: [
        .package(
            url: "https://github.com/john-rocky/coreai-kit",
            revision: "bebe09a050c144034c169af2074fda47fb7ba326"
        ),
    ],
    targets: [
        .target(name: "HazakuraNextCore"),
        .target(
            name: "HazakuraNextCoreAIRuntime",
            dependencies: ["HazakuraNextCore", .product(name: "CoreAIKit", package: "coreai-kit")]
        ),
        .executableTarget(name: "HazakuraNextCoreAIWorker", dependencies: ["HazakuraNextCore", "HazakuraNextCoreAIRuntime"]),
        .testTarget(
            name: "HazakuraNextCoreAIRuntimeTests",
            dependencies: [
                "HazakuraNextCoreAIRuntime",
                "HazakuraNextCore",
                .product(name: "CoreAIKit", package: "coreai-kit"),
            ]
        ),
    ] + serviceTargets
) : Package(
    name: "HazakuraNext",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "HazakuraNext", targets: ["HazakuraNext"]),
        .executable(name: "HazakuraNextModelProbe", targets: ["HazakuraNextModelProbe"]),
        .executable(name: "HazakuraNextLayoutProbe", targets: ["HazakuraNextLayoutProbe"]),
        .executable(name: "HazakuraNextCoreAIProbeHost", targets: ["HazakuraNextCoreAIProbeHost"]),
        .executable(name: "HazakuraNextCoreAIProbeService", targets: ["HazakuraNextCoreAIProbeService"]),
    ] + sandboxProbeProducts,
    targets: editorTargets + [
        .executableTarget(name: "HazakuraNextModelProbe"),
        .executableTarget(name: "HazakuraNextLayoutProbe", dependencies: ["HazakuraNextCore", "HazakuraNextEditor"]),
        .executableTarget(name: "HazakuraNextCoreAIProbeHost", dependencies: ["HazakuraNextCore"]),
        .executableTarget(name: "HazakuraNextCoreAIProbeService", dependencies: ["HazakuraNextCore"]),
        .testTarget(name: "HazakuraNextLayoutProbeTests", dependencies: ["HazakuraNextLayoutProbe"]),
        .testTarget(name: "HazakuraNextModelProbeTests", dependencies: ["HazakuraNextModelProbe"]),
        .testTarget(
            name: "HazakuraNextCoreTests", dependencies: ["HazakuraNextCore"],
            resources: [.copy("Fixtures/Gemma4E4BV2Descriptor.json")]
        ),
        .testTarget(name: "HazakuraNextEditorTests", dependencies: ["HazakuraNextEditor"]),
        .testTarget(name: "HazakuraNextTests", dependencies: ["HazakuraNext", "HazakuraNextCore"]),
    ] + sandboxProbeTargets
)
