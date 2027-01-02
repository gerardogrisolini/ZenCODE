import FeatureKit
import Foundation

/// The feature has no tool for the model, so `--list-tools` answers with an
/// empty list. Its `live.call` service exists only on the persistent channel,
/// because a call lives as long as the process.
@main
enum GPTLiveToolsMain {
    static func main() async {
        guard FeatureProcessProtocol.isPersistentService(arguments: Array(CommandLine.arguments.dropFirst())) else {
            await FeatureRunner.run([])
            return
        }
        await serve()
    }

    private static func serve() async {
        let service = LiveCallService()
        await FeaturePersistentService.run(
            handler: { try await service.respond(to: $0) },
            shutdown: { await service.close() }
        )
    }
}
