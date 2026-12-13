import FeatureKit

@main
struct ConfluenceToolsFeatureMain {
    static func main() async {
        await FeatureRunner.run(ConfluenceToolCatalog.tools())
    }
}
