import Foundation

/// Lists the standalone feature packages the CI has to check on one platform.
///
/// The Linux matrix is the JSON consumed by `fromJSON` in `.github/workflows/ci.yml`.
/// The macOS features run in a single job, one after the other, so they use the
/// TSV format. See the comment on `standalone-features-macos` in that workflow.
@main
enum FeatureCIMatrix {
    struct Entry: Codable {
        let feature: String
        let product: String
        let packagePath: String
        let os: String
        let platform: String
        let container: String
    }

    struct Matrix: Codable {
        let include: [Entry]
    }

    enum Platform: String {
        case linux
        case macos
    }

    enum Format: String {
        case json
        case tsv
    }

    static let usage = """
        Usage: feature-ci-matrix --platform linux|macos [--format json|tsv]

          --platform  linux: the features installed on Linux; macos: every feature.
          --format    json (default): {"include":[...]} for a GitHub Actions matrix.
                      tsv: one "feature<TAB>product<TAB>packagePath" line per entry.
        """

    static func main() throws {
        let (platform, format) = parseArguments(Array(CommandLine.arguments.dropFirst()))
        let entries = entries(for: platform)
        switch format {
        case .json:
            let data = try JSONEncoder().encode(Matrix(include: entries))
            print(String(decoding: data, as: UTF8.self))
        case .tsv:
            for entry in entries {
                print("\(entry.feature)\t\(entry.product)\t\(entry.packagePath)")
            }
        }
    }

    static func entries(for platform: Platform) -> [Entry] {
        var entries: [Entry] = []
        for feature in ZenBundledFeatureCatalog.all {
            switch platform {
            case .macos:
                entries.append(
                    Entry(
                        feature: feature.id,
                        product: feature.productName,
                        packagePath: feature.sourceRelativePath,
                        // The xcode-27 arm64 preview is explicitly accepted; see Docs/release.md.
                        os: "xcode-27",
                        platform: "macos",
                        container: ""
                    )
                )
            case .linux:
                guard feature.isInstalledOnLinux else { continue }
                entries.append(
                    Entry(
                        feature: feature.id,
                        product: feature.productName,
                        packagePath: feature.sourceRelativePath,
                        os: "ubuntu-24.04",
                        platform: "linux",
                        container: "swift:6.4-noble"
                    )
                )
            }
        }
        return entries
    }

    static func parseArguments(_ arguments: [String]) -> (Platform, Format) {
        var platform: Platform?
        var format: Format?
        var index = 0
        while index < arguments.count {
            let option = arguments[index]
            guard option == "--platform" || option == "--format" else {
                fail("Unknown argument: \(option)")
            }
            guard index + 1 < arguments.count else {
                fail("Missing value for \(option)")
            }
            let value = arguments[index + 1]
            if option == "--platform" {
                guard platform == nil else { fail("Repeated argument: \(option)") }
                guard let parsed = Platform(rawValue: value) else {
                    fail("Unknown platform: \(value)")
                }
                platform = parsed
            } else {
                guard format == nil else { fail("Repeated argument: \(option)") }
                guard let parsed = Format(rawValue: value) else {
                    fail("Unknown format: \(value)")
                }
                format = parsed
            }
            index += 2
        }
        guard let platform else {
            fail("Missing required argument: --platform")
        }
        return (platform, format ?? .json)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n\(usage)\n".utf8))
        exit(2)
    }
}
