import Foundation

/// Subset of `cargo metadata --format-version 1 --no-deps`.
struct CargoMetadata: Decodable {
    struct Target: Decodable, Hashable {
        var name: String
        var kind: [String]
        var src_path: String
        var crate_types: [String]?
        var test: Bool?
        var doctest: Bool?
        var edition: String?

        var isBin: Bool { kind.contains("bin") }
        var isLib: Bool { kind.contains { ["lib", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"].contains($0) } }
        var isExample: Bool { kind.contains("example") }
        var isTest: Bool { kind.contains("test") }
        var isBench: Bool { kind.contains("bench") }
        var isBuildScript: Bool { kind.contains("custom-build") }

        var kindLabel: String {
            if isBin { return "Executable" }
            if isLib { return "Library" }
            if isExample { return "Example" }
            if isTest { return "Integration Tests" }
            if isBench { return "Benchmark" }
            if isBuildScript { return "Build Script" }
            return kind.joined(separator: ", ")
        }
    }

    struct Dependency: Decodable, Hashable {
        var name: String
        var req: String
        var kind: String?
        var optional: Bool
        var features: [String]
        var rename: String?
        var target: String?
        var path: String?
    }

    struct Package: Decodable, Hashable {
        var name: String
        var version: String
        var id: String
        var manifest_path: String
        var edition: String?
        var description: String?
        var license: String?
        var authors: [String]?
        var repository: String?
        var rust_version: String?
        var targets: [Target]
        var dependencies: [Dependency]
        var features: [String: [String]]

        var directory: URL { URL(fileURLWithPath: manifest_path).deletingLastPathComponent() }
    }

    var packages: [Package]
    var workspace_members: [String]
    var workspace_root: String
    var target_directory: String

    var members: [Package] {
        let ids = Set(workspace_members)
        return packages.filter { ids.contains($0.id) }
    }
}

enum BuildConfiguration: String, Codable, CaseIterable, Identifiable {
    case debug = "Debug", release = "Release"
    var id: String { rawValue }
    var profileDirectory: String { self == .debug ? "debug" : "release" }
}

struct SchemeArgument: Codable, Hashable, Identifiable {
    var id = UUID()
    var enabled = true
    var value: String
}

struct SchemeEnvironmentVariable: Codable, Hashable, Identifiable {
    var id = UUID()
    var enabled = true
    var name: String
    var value: String
}

/// Xcode-like scheme: what to build/run and how.
struct Scheme: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case bin, example, library }

    var package: String
    var target: String
    var kind: Kind
    var runConfiguration: BuildConfiguration = .debug
    var testConfiguration: BuildConfiguration = .debug
    var arguments: [SchemeArgument] = []
    var environment: [SchemeEnvironmentVariable] = [SchemeEnvironmentVariable(enabled: false, name: "RUST_BACKTRACE", value: "1")]
    var useCustomWorkingDirectory = false
    var workingDirectory = ""
    var features = ""
    var allFeatures = false
    var noDefaultFeatures = false
    var debugExecutable = true
    var testArguments: [SchemeArgument] = []
    var testThreads = 0
    var clippyArguments = ""
    /// Test > Options > Code Coverage (optional so older saved schemes still decode).
    var codeCoverage: Bool?

    var gatherCoverage: Bool {
        get { codeCoverage ?? false }
        set { codeCoverage = newValue }
    }

    var id: String { "\(package)::\(kind.rawValue)::\(target)" }

    var displayName: String {
        switch kind {
        case .bin: return target
        case .example: return "\(target) (example)"
        case .library: return package
        }
    }

    var isRunnable: Bool { kind != .library }

    func cargoSelectionArgs() -> [String] {
        var args = ["-p", package]
        switch kind {
        case .bin: args += ["--bin", target]
        case .example: args += ["--example", target]
        case .library: break
        }
        return args
    }

    func featureArgs() -> [String] {
        var args: [String] = []
        if allFeatures { args.append("--all-features") }
        if noDefaultFeatures { args.append("--no-default-features") }
        let f = features.trimmingCharacters(in: .whitespaces)
        if !f.isEmpty { args += ["--features", f] }
        return args
    }
}

struct Destination: Hashable, Identifiable, Codable {
    var triple: String?     // nil = host
    var id: String { triple ?? "host" }
    var name: String {
        guard let triple else { return "My Mac" }
        return triple
    }
    var isHost: Bool { triple == nil }
    static let host = Destination(triple: nil)
}

/// Persists schemes and breakpoints per project (outside the project folder).
enum ProjectStateStore {
    private static func key(_ root: URL, _ name: String) -> String {
        "project.\(name).\(root.canonical.path)"
    }

    static func load<T: Decodable>(_ type: T.Type, root: URL, name: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key(root, name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, root: URL, name: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key(root, name))
        }
    }
}
