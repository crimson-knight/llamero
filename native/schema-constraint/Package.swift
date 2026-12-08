// swift-tools-version: 6.1
import PackageDescription

// Forced structured output: JSON Schema to allowed tokens. A package of its own
// with no dependencies, so `swift test` needs no model, no GPU and no MLX build.
let package = Package(
    name: "schema-constraint",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SchemaConstraint", targets: ["SchemaConstraint"])],
    targets: [
        .target(name: "SchemaConstraint", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SchemaConstraintTests", dependencies: ["SchemaConstraint"]),
    ]
)
