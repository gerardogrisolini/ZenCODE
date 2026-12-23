//
//  TerminalChat+Plan.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/07/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    func abandonPlanBrainstorming() async {
        await chatSession.abandonPlanBrainstorming(
            closeAllPlanAuthors: false,
            expectedCollectionID: nil
        )
    }

    nonisolated static func planStatusTable(for plan: TerminalSessionPlan) -> String {
        PlanningCommandKernel.planStatusTable(for: plan, graph: nil)
    }
}
