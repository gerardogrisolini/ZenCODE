//
//  TerminalChat+Features.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat: FeatureCommandSurface {
    /// `/feature`, run by the ``FeatureCommandRunner`` the other channels share.
    func handleFeatureCommand(_ command: String) async -> ChannelCommandFollowUp {
        await FeatureCommandRunner(
            controller: chatSession,
            featureRuntime: featureRuntime,
            surface: self,
            writer: ChannelCommandWriter(terminal: renderCoordinator)
        ).run(command)
    }

    var isInteractive: Bool { stdinIsTerminal }
    var selectionMenuRefusal: String { "ZenCODE: /feature list requires an interactive terminal." }

    func confirm(_ label: String) async -> Bool? {
        while true {
            await closeDetailPanelForModalInput()
            guard let line = await Self.readLineOffActor(
                reader: interactiveReader,
                prompt: "\(label) [y/N]: "
            ) else {
                return nil
            }
            switch line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "y", "yes", "true", "1":
                return true
            case "", "n", "no", "false", "0":
                return false
            default:
                await writeFailureMessage("ZenCODE: answer yes or no.\n")
            }
        }
    }

    func chooseFeatures(_ statuses: [SwiftFeatureStatus], enabledIDs: Set<String>) async -> Set<String>? {
        await closeDetailPanelForModalInput()
        return await TerminalCheckboxMenu.selectOffActor(
            title: "Features",
            items: statuses.map(Self.featureCheckboxItem),
            selected: enabledIDs,
            reservedBottomRows: await statusBar.reservedRowsForOverlay()
        )
    }

    func toolOptionsDidChange() {
        didPrintActiveTools = false
    }
}
