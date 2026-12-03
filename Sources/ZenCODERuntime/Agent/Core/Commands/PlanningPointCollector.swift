// Per-turn plan completion shared by terminal and ACP.

actor PlanningPointCollector {
    private var completedPlan: TerminalSessionPlan?

    func recordAutomaticCompletion(_ plan: TerminalSessionPlan) {
        completedPlan = plan
    }

    func automaticallyCompletedPlan() -> TerminalSessionPlan? {
        completedPlan
    }
}
