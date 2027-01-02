import FeatureKit
import ToolCore

// What the git tools declare to their host: they only read, so none of them
// changes anything or needs consent.

extension GitArgumentTool {
    static var hostContract: ToolHostContract? { ToolHostContract(effect: .observation) }
}
