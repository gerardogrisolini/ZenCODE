//
//  ZenCODESetupRunner+Menu.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/06/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    static func promptSetupSection(
        currentManifest manifest: AgentSettingsManifest?,
        stagedAgentProfiles: [AgentProfile]? = nil,
        zenCRON: ZenCRONSetupStatus = .fileCheck()
    ) throws -> SetupSection {
        let modelsConfigured = manifest?.models.isEmpty == false
        while true {
            let options = setupSectionOptions(
                currentManifest: manifest,
                stagedAgentProfiles: stagedAgentProfiles,
                zenCRON: zenCRON
            )
            // The menu opens on the first entry so the top of the list is
            // highlighted instead of the finish action at the bottom.
            let defaultIndex = 0

            let items = setupSectionMenuItems(
                options: options,
                currentManifest: manifest,
                stagedAgentProfiles: stagedAgentProfiles,
                zenCRON: zenCRON
            )
            guard let selectedIndex = TerminalCheckboxMenu.selectOne(
                title: "ZenCODE setup",
                items: items,
                selected: defaultIndex
            ) else {
                return .cancel
            }
            let selectedSection = options[selectedIndex].section

            if selectedSection.requiresConfiguredModels, !modelsConfigured {
                AgentOutput.standardError.writeString(
                    "Configure providers and models before modifying that section.\n\n"
                )
                continue
            }
            return selectedSection
        }
    }

    /// Builds the single-select menu items for the main setup menu, grouping
    /// them by category and prefixing each detail with a readiness marker so
    /// the progress overview is visible inline.
    static func setupSectionMenuItems(
        options: [SetupSectionOption],
        currentManifest manifest: AgentSettingsManifest?,
        stagedAgentProfiles: [AgentProfile]? = nil,
        zenCRON: ZenCRONSetupStatus = .fileCheck()
    ) -> [TerminalCheckboxMenuItem<Int>] {
        options.enumerated().map { index, option in
            TerminalCheckboxMenuItem(
                value: index,
                title: option.section.title,
                detail: menuItemDetail(
                    for: option,
                    currentManifest: manifest,
                    stagedAgentProfiles: stagedAgentProfiles,
                    zenCRON: zenCRON
                ),
                groupTitle: setupSectionGroupTitle(option.section.category)
            )
        }
    }

    static func setupSectionGroupTitle(_ category: SetupSectionCategory) -> String {
        switch category {
        case .required:
            return "Required"
        case .recommended:
            return "Recommended"
        case .optional:
            return "Optional"
        case .finish:
            return "Finish"
        }
    }

    static func menuItemDetail(
        for option: SetupSectionOption,
        currentManifest manifest: AgentSettingsManifest?,
        stagedAgentProfiles: [AgentProfile]? = nil,
        zenCRON: ZenCRONSetupStatus = .fileCheck()
    ) -> String? {
        guard let marker = setupSectionReadinessMarker(
            for: option.section,
            currentManifest: manifest,
            stagedAgentProfiles: stagedAgentProfiles,
            zenCRON: zenCRON
        ) else {
            return option.detail
        }
        guard let detail = option.detail else {
            return marker
        }
        return "\(marker) \(detail)"
    }

    static func setupSectionReadinessMarker(
        for section: SetupSection,
        currentManifest manifest: AgentSettingsManifest?,
        stagedAgentProfiles: [AgentProfile]? = nil,
        zenCRON: ZenCRONSetupStatus = .fileCheck()
    ) -> String? {
        switch section {
        case .providersAndModels:
            let ready = manifest?.providers.isEmpty == false && manifest?.models.isEmpty == false
            return setupStatusMarker(ready)
        case .agents:
            return setupStatusMarker(agentsMenuStatus(stagedAgentProfiles: stagedAgentProfiles).isReady)
        case .agentModels:
            return setupStatusMarker(agentModelsSetupDetail() != "not configured", optional: true)
        case .telegram:
            return setupStatusMarker(manifest?.telegram?.isEnabled == true, optional: true)
        case .features:
            return setupStatusMarker(featuresAreEnabled(), optional: true)
        case .memoryEmbedding:
            return setupStatusMarker(manifest?.memoryEmbedding != nil, optional: true)
        case .ds4Runtime:
            return setupStatusMarker(ds4RuntimeSetupDetail(manifest) != "not configured", optional: true)
        case .scheduledPrompts:
            return setupStatusMarker(zenCRON.isReady, optional: true)
        case .usageStatistics:
            return setupStatusMarker(manifest?.usageStatisticsEnabled == true, optional: true)
        case .diagnosticLogging:
            return setupStatusMarker(manifest?.diagnosticLogLevel != nil, optional: true)
        case .dataManagement, .finish, .cancel, .responseLanguage:
            return nil
        }
    }

    static func setupSectionOptions(
        currentManifest manifest: AgentSettingsManifest?,
        stagedAgentProfiles: [AgentProfile]? = nil,
        zenCRON: ZenCRONSetupStatus = .fileCheck()
    ) -> [SetupSectionOption] {
        let options: [SetupSectionOption] = [
            SetupSectionOption(
                section: .providersAndModels,
                detail: providersAndModelsSetupDetail(manifest)
            ),
            SetupSectionOption(
                section: .agents,
                detail: agentsMenuStatus(stagedAgentProfiles: stagedAgentProfiles).detail
            ),
            SetupSectionOption(
                section: .agentModels,
                detail: agentModelsSetupDetail()
            ),
            SetupSectionOption(
                section: .responseLanguage,
                detail: responseLanguageSetupDetail(manifest)
            ),
            SetupSectionOption(
                section: .features,
                detail: featuresSetupDetail()
            ),
            SetupSectionOption(
                section: .memoryEmbedding,
                detail: memoryEmbeddingSetupDetail(manifest)
            ),
            SetupSectionOption(
                section: .ds4Runtime,
                detail: ds4RuntimeSetupDetail(manifest)
            ),
            SetupSectionOption(
                section: .telegram,
                detail: telegramSetupDetail(manifest: manifest)
            ),
            SetupSectionOption(
                section: .scheduledPrompts,
                detail: zenCRON.detail
            ),
            SetupSectionOption(section: .usageStatistics, detail: usageStatisticsSetupDetail(manifest)),
            SetupSectionOption(section: .diagnosticLogging, detail: diagnosticLoggingSetupDetail(manifest)),
            SetupSectionOption(
                section: .dataManagement,
                detail: "export, import, clean memory and usage statistics, and reset ZenCODE data"
            ),
            SetupSectionOption(section: .finish, detail: "save and exit"),
            SetupSectionOption(section: .cancel, detail: "discard changes")
        ]
        return groupedByCategory(options)
    }

    /// Lays the options out in category order while preserving the authored
    /// order inside each category. The menu renderer starts a new heading on
    /// every category change, so an option listed out of category order would
    /// print its group heading a second time.
    static func groupedByCategory(
        _ options: [SetupSectionOption]
    ) -> [SetupSectionOption] {
        options.enumerated()
            .sorted { lhs, rhs in
                let lhsOrder = lhs.element.section.category.displayOrder
                let rhsOrder = rhs.element.section.category.displayOrder
                if lhsOrder != rhsOrder {
                    return lhsOrder < rhsOrder
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func setupStatusMarker(_ isReady: Bool, optional: Bool = false) -> String {
        if isReady {
            return "[✓]"
        }
        return optional ? "[-]" : "[!]"
    }

    static func agentsSetupDetail() -> String {
        let url = AgentProfileStore.agentsManifestURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "not configured"
        }
        guard let agents = try? AgentProfileStore.loadRequired() else {
            return "configured"
        }
        return "\(agents.count) agents"
    }

    /// The Agents row of the main menu: the agents staged in this run when
    /// there are some, otherwise what agents.json holds. A file that exists but
    /// cannot be loaded is `invalid` and not ready, so the menu does not mark
    /// as configured the file that keeps zen from starting.
    static func agentsMenuStatus(
        stagedAgentProfiles: [AgentProfile]?
    ) -> (isReady: Bool, detail: String) {
        if let stagedAgentProfiles {
            return (true, "\(stagedAgentProfiles.count) agents")
        }
        let url = AgentProfileStore.agentsManifestURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (false, "not configured")
        }
        guard let agents = try? AgentProfileStore.loadRequired() else {
            return (false, "invalid")
        }
        return (true, "\(agents.count) agents")
    }

    static func agentModelsSetupDetail() -> String {
        guard let agents = try? AgentProfileStore.loadRequired() else {
            return "not configured"
        }
        let withBindings = agents.filter { !$0.modelBindings.isEmpty }
        guard !withBindings.isEmpty else {
            return "no model bindings assigned"
        }
        let bindingCount = agents.reduce(0) { $0 + $1.modelBindings.count }
        return "\(withBindings.count)/\(agents.count) agents · \(bindingCount) bindings"
    }

    static func providersAndModelsSetupDetail(
        _ manifest: AgentSettingsManifest?
    ) -> String {
        let providerCount = manifest?.providers.count ?? 0
        let modelCount = manifest?.models.count ?? 0
        if providerCount == 0 && modelCount == 0 {
            return "not configured"
        }
        return "\(providerCount) providers, \(modelCount) models"
    }

}
