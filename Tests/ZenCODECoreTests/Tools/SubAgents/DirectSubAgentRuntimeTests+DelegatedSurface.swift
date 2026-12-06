import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// The coordination tool surface a session sees. The root executor offers every
// `agent.*` and `tasks.*` tool. A delegated executor, the one of a child with
// or without a task, never offers or runs the root-only tools, whatever its
// grant or the name it is called by, and offers the task-reporting tools only
// when its session is bound to a task. The system prompt of a child carries the
// task workflow policy under no condition.
extension DirectSubAgentRuntimeTests {
    @Test
    func rootExecutorOffersAllAgentAndTaskToolsWithoutAToolGrant() async throws {
        try await withDelegatedSurfaceSupportDirectory { _ in
            let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
                throw DirectSubAgentBackendFactoryError.unavailable
            }
            let rootExecutor = DirectToolExecutor(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                subAgentContextualBackendFactory: unavailableFactory
            )
            await rootExecutor.installTaskOrchestrator(SessionTaskOrchestrator())

            let descriptors = await rootExecutor.descriptors(
                allowedToolNames: nil,
                sessionID: "root",
                discoversFeatureTools: false
            )
            let names = descriptors.map(\.name)

            for name in delegatedSurfaceCoordinationToolNames {
                #expect(names.contains(name), "\(name) is missing from the root descriptors")
            }
            #expect(Set(names).count == names.count)

            await rootExecutor.shutdown()
        }
    }

    @Test
    func rootExecutorOffersAllAgentAndTaskToolsWithAnExplicitGrantOfExactlyThose() async throws {
        try await withDelegatedSurfaceSupportDirectory { _ in
            let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
                throw DirectSubAgentBackendFactoryError.unavailable
            }
            let rootExecutor = DirectToolExecutor(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                subAgentContextualBackendFactory: unavailableFactory
            )
            await rootExecutor.installTaskOrchestrator(SessionTaskOrchestrator())
            let grant = Set(delegatedSurfaceCoordinationToolNames)
            #expect(grant.count == 12)

            let descriptors = await rootExecutor.descriptors(
                allowedToolNames: grant,
                sessionID: "root",
                discoversFeatureTools: false
            )
            let names = descriptors.map(\.name)

            for name in grant {
                #expect(names.contains(name), "\(name) is missing from the granted root descriptors")
            }
            #expect(Set(names).count == names.count)

            await rootExecutor.shutdown()
        }
    }

    @Test
    func taskBoundChildExecutorOffersAndRunsItsTaskTodoAndAgentTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let child = try await makeDelegatedSurfaceChild(
                taskBound: true,
                workingDirectory: workingDirectory
            )
            let reportingGrant: Set<String> = [
                "agent.list", "agent.get", "agent.message",
                "tasks.list", "tasks.get", "tasks.update",
                "todo.read", "todo.write",
            ]

            // Offered under a grant of exactly the tools it works with.
            let grantedNames = await child.offeredNames(allowedToolNames: reportingGrant)
            for name in reportingGrant {
                #expect(grantedNames.contains(name), "\(name) is missing from the child descriptors")
            }
            #expect(Set(grantedNames).count == grantedNames.count)

            // Offered under no grant, where the root-only tools stay hidden
            // and are refused.
            let names = await child.offeredNames(allowedToolNames: nil)
            for name in delegatedSurfaceTaskReportingToolNames
                + delegatedSurfaceCollaborationToolNames
                + ["todo.read", "todo.write"] {
                #expect(names.contains(name), "\(name) is missing from the task-bound child")
            }
            for name in delegatedSurfaceRootOnlyToolNames {
                #expect(!names.contains(name), "\(name) is offered to a task-bound child")
            }
            #expect(Set(names).count == names.count)
            for name in delegatedSurfaceRootOnlyToolNames {
                await child.expectRefused(name, allowedToolNames: nil)
            }

            // The task and todo runtimes stay local to the child, while the
            // agent tools are borrowed from the parent.
            let taskList = try await child.run("tasks.list", allowedToolNames: reportingGrant)
            let taskDetails = try await child.run(
                "tasks.get",
                ["id": "report"],
                allowedToolNames: reportingGrant
            )
            let taskUpdate = try await child.run(
                "tasks.update",
                ["id": "report", "progress": "reported from child"],
                allowedToolNames: reportingGrant
            )
            let todoWrite = try await child.run(
                "todo.write",
                ["todos": [["id": "handoff", "content": "Review the report"]]],
                allowedToolNames: reportingGrant
            )
            let todoRead = try await child.run("todo.read", allowedToolNames: reportingGrant)
            let agentList = try await child.run("agent.list", allowedToolNames: reportingGrant)
            let agentDetails = try await child.run(
                "agent.get",
                ["id": child.agentID],
                allowedToolNames: reportingGrant
            )
            _ = try await child.run(
                "agent.message",
                ["to": "coordinator", "message": "Surface check"],
                allowedToolNames: reportingGrant
            )
            let taskListWithoutAGrant = try await child.run("tasks.list", allowedToolNames: nil)

            #expect(taskList.contains("report"))
            #expect(taskDetails.contains("Report findings"))
            #expect(taskUpdate.contains("reported from child"))
            #expect(todoWrite.contains("Review the report"))
            #expect(todoRead.contains("Review the report"))
            #expect(agentList.contains("worker"))
            #expect(agentDetails.contains("worker"))
            #expect(taskListWithoutAGrant.contains("report"))
            let coordinatorMessages = await child.parentRuntime.drainCoordinatorSharedChatMessages(
                rootSessionID: "root"
            )
            #expect(coordinatorMessages.map(\.sender.id) == [child.agentID])
            #expect(coordinatorMessages.map(\.text) == ["Surface check"])

            await child.shutdown()
        }
    }

    @Test
    func taskLessChildExecutorWithoutAToolGrantHidesAndRefusesTheRootOnlyAndTaskTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let child = try await makeDelegatedSurfaceChild(
                taskBound: false,
                workingDirectory: workingDirectory
            )

            let names = await expectTaskLessDelegatedSurface(
                of: child,
                allowedToolNames: nil
            )
            #expect(names.contains("todo.read"))
            #expect(names.contains("todo.write"))

            // The root-only names are refused under their compatibility
            // aliases too, and the intrinsic tools keep running.
            for alias in ["agent.spawn", "agent_create", "tasks_create"] {
                await child.expectRefused(alias, allowedToolNames: nil)
            }
            let agentList = try await child.run("agent.list", allowedToolNames: nil)
            let todoWrite = try await child.run(
                "todo.write",
                ["todos": [["id": "note", "content": "Taskless note"]]],
                allowedToolNames: nil
            )
            #expect(agentList.contains("worker"))
            #expect(todoWrite.contains("Taskless note"))

            await child.shutdown()
        }
    }

    @Test
    func taskLessChildExecutorWithTheDeveloperProfileGrantHidesAndRefusesTheRootOnlyAndTaskTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            // The coordinator's own profile is inherited, so the grant is
            // resolved from the profile without reading any feature status.
            let developer = try #require(
                AgentProfileStore.defaultProfiles().first { $0.role == .developer }
            )
            let profileGrant = developer.allowedToolNames(featureStatuses: [])
            let grant = try #require(
                SubAgentToolGrant.resolve(
                    parentAllowedToolNames: profileGrant,
                    parentProfileID: developer.id,
                    parentProfileName: developer.name,
                    profile: developer,
                    isTaskBound: false
                )
            )
            // The grant still names the tools the executor must hide.
            for name in delegatedSurfaceRootOnlyToolNames {
                #expect(grant.contains(name), "\(name) is missing from the Developer grant")
            }
            #expect(grant.isSuperset(of: delegatedSurfaceCollaborationToolNames))

            let child = try await makeDelegatedSurfaceChild(
                taskBound: false,
                workingDirectory: workingDirectory
            )
            _ = await expectTaskLessDelegatedSurface(of: child, allowedToolNames: grant)

            await child.shutdown()
        }
    }

    @Test
    func taskLessChildExecutorWithPatternGrantsHidesAndRefusesTheRootOnlyAndTaskTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let child = try await makeDelegatedSurfaceChild(
                taskBound: false,
                workingDirectory: workingDirectory
            )
            let grant: Set<String> = ["agent.", "tasks."]

            let names = await expectTaskLessDelegatedSurface(
                of: child,
                allowedToolNames: grant
            )
            #expect(Set(names) == Set(delegatedSurfaceCollaborationToolNames))

            await child.shutdown()
        }
    }

    @Test
    func subAgentContextExecutorWithoutABorrowedExecutorHidesAndRefusesTheSameTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
                throw DirectSubAgentBackendFactoryError.unavailable
            }
            let executor = DirectToolExecutor(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                toolExecutionContext: ToolExecutionContext(isSubAgent: true),
                subAgentContextualBackendFactory: unavailableFactory
            )
            await executor.installTaskOrchestrator(SessionTaskOrchestrator())
            #expect(await executor.borrowedSubAgentToolExecutor == nil)
            let sessionID = "context-worker_session"

            let grants: [Set<String>?] = [nil, ["agent.", "tasks."]]
            for allowedToolNames in grants {
                let names = await executor.descriptors(
                    allowedToolNames: allowedToolNames,
                    sessionID: sessionID,
                    discoversFeatureTools: false
                ).map(\.name)
                for name in delegatedSurfaceDeniedToolNames {
                    #expect(!names.contains(name), "\(name) is offered to a sub-agent context")
                }
                for name in delegatedSurfaceCollaborationToolNames {
                    #expect(names.contains(name), "\(name) is missing from a sub-agent context")
                }
                for name in delegatedSurfaceDeniedToolNames {
                    await expectToolNotAllowed(
                        name,
                        on: executor,
                        sessionID: sessionID,
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                }
            }

            await executor.shutdown()
        }
    }

    @Test
    func executorWithoutSubAgentContextOrBorrowedExecutorIsNotDelegatedAndKeepsEveryTool() async throws {
        try await withDelegatedSurfaceSupportDirectory { _ in
            let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
                throw DirectSubAgentBackendFactoryError.unavailable
            }
            let executor = DirectToolExecutor(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                toolExecutionContext: ToolExecutionContext(isSubAgent: false),
                subAgentContextualBackendFactory: unavailableFactory
            )
            #expect(await executor.isDelegatedExecutor == false)
            for name in delegatedSurfaceDeniedToolNames {
                #expect(await executor.delegatedSurfaceDenies(name, sessionID: "root") == false)
            }

            let names = await executor.descriptors(
                allowedToolNames: nil,
                sessionID: "root",
                discoversFeatureTools: false
            ).map(\.name)
            for name in delegatedSurfaceDeniedToolNames {
                #expect(names.contains(name), "\(name) is missing from the root descriptors")
            }

            await executor.shutdown()
        }
    }

    // MARK: - Delegated coordinator

    @Test
    func delegatedCoordinatorExecutorWithoutABorrowedExecutorRefusesTheDelegationToolsAndKeepsTheOtherAgentAndTasksTools() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true
            )
            let ordinary = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: false
            )
            let sessionID = "lead_session"
            let delegationNames = delegatedSurfaceDelegationToolNames
            let keptNames = delegatedSurfaceCoordinationToolNames.filter {
                !delegationNames.contains($0)
            }
            // It is still a delegated executor: what changes is what it is
            // denied, which without a borrowed executor is only the tools it
            // would have to run in a runtime of its own.
            #expect(await coordinator.isDelegatedExecutor)
            #expect(await coordinator.borrowedSubAgentToolExecutor == nil)
            #expect(
                await coordinator.delegatedSurfaceDeniedToolNames(isTaskBound: false)
                    == Set(delegationNames)
            )
            #expect(
                await coordinator.delegatedSurfaceDeniedToolNames(isTaskBound: true)
                    == Set(delegationNames)
            )

            let grants: [Set<String>?] = [
                nil,
                Set(delegatedSurfaceCoordinationToolNames),
                ["agent.", "tasks."],
            ]
            for allowedToolNames in grants {
                let names = await coordinator.descriptors(
                    allowedToolNames: allowedToolNames,
                    sessionID: sessionID,
                    discoversFeatureTools: false
                ).map(\.name)
                for name in delegationNames {
                    #expect(!names.contains(name), "\(name) is offered without a borrowed executor")
                }
                for name in keptNames {
                    #expect(names.contains(name), "\(name) is missing from the coordinator descriptors")
                }
                #expect(Set(names).count == names.count)
                #expect(
                    Set(names).intersection(delegatedSurfaceCoordinationToolNames).count
                        == keptNames.count
                )
                // The refusal is the one of an ordinary sub-agent, under the
                // compatibility aliases too.
                for name in delegationNames + delegatedSurfaceDelegationAliases {
                    await expectToolNotAllowed(
                        name,
                        on: coordinator,
                        sessionID: sessionID,
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                    await expectToolNotAllowed(
                        name,
                        on: ordinary,
                        sessionID: sessionID,
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                }
                // The tasks tools and the other agent tools stay available:
                // the tasks tools go through the orchestrator.
                for name in keptNames {
                    #expect(
                        await coordinator.delegatedSurfaceDenies(name, sessionID: sessionID) == false,
                        "\(name) is denied to the coordinator"
                    )
                    await expectNotRefusedAsToolNotAllowed(
                        name,
                        on: coordinator,
                        sessionID: sessionID,
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                }
            }

            // The graph mutation runs, and the task is readable back.
            let created = try await coordinator.executeThrowingResult(
                sessionID: sessionID,
                toolCall: directToolCall(
                    name: "tasks.create",
                    arguments: [
                        "graphID": "graph",
                        "tasks": [["id": "report", "title": "Report findings"]],
                    ]
                ),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            ).output
            let listed = try await coordinator.executeThrowingResult(
                sessionID: sessionID,
                toolCall: directToolCall(name: "tasks.list", arguments: [:]),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            ).output
            #expect(created.contains("report"))
            #expect(listed.contains("report"))

            await coordinator.shutdown()
            await ordinary.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorExecutorDelegationToolsFollowTheBorrowedExecutorItHoldsAtCallTime() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true
            )
            let sessionID = "lead_session"
            let delegationNames = delegatedSurfaceDelegationToolNames

            // Installed, the borrowed executor hands the delegation tools over.
            await coordinator.updateBorrowedSubAgentToolExecutor { toolCall in
                "borrowed:\(toolCall.name)"
            }
            #expect(await coordinator.delegatedSurfaceDeniedToolNames(isTaskBound: false).isEmpty)
            let withExecutor = await coordinator.descriptors(
                allowedToolNames: nil,
                sessionID: sessionID,
                discoversFeatureTools: false
            ).map(\.name)
            for name in delegationNames {
                #expect(withExecutor.contains(name), "\(name) is missing with a borrowed executor")
                let output = try await coordinator.executeThrowingResult(
                    sessionID: sessionID,
                    toolCall: directToolCall(name: name, arguments: [:]),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                ).output
                #expect(output == "borrowed:\(name)")
            }

            // Cleared, as the parent does when the coordinator goes idle or
            // closes, they are refused again.
            await coordinator.updateBorrowedSubAgentToolExecutor(nil)
            #expect(
                await coordinator.delegatedSurfaceDeniedToolNames(isTaskBound: false)
                    == Set(delegationNames)
            )
            let withoutExecutor = await coordinator.descriptors(
                allowedToolNames: nil,
                sessionID: sessionID,
                discoversFeatureTools: false
            ).map(\.name)
            for name in delegationNames {
                #expect(!withoutExecutor.contains(name), "\(name) is offered once the executor is cleared")
                await expectToolNotAllowed(
                    name,
                    on: coordinator,
                    sessionID: sessionID,
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }

            await coordinator.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorExecutorOffersAndRunsOnlyWhatItsGrantNames() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true,
                borrowedSubAgentToolExecutor: { toolCall in "borrowed:\(toolCall.name)" }
            )
            let sessionID = "lead_session"
            let grant: Set<String> = ["agent.create", "agent.list", "tasks.create", "tasks.list"]

            let names = await coordinator.descriptors(
                allowedToolNames: grant,
                sessionID: sessionID,
                discoversFeatureTools: false
            ).map(\.name)
            let offered = Set(names).intersection(delegatedSurfaceCoordinationToolNames)

            // The grant still decides: the executor stops hiding the tools, it
            // does not hand out the ones the grant leaves out.
            #expect(offered == grant)
            for name in ["agent.wait", "agent.close", "tasks.retry", "tasks.cancel"] {
                await expectToolNotAllowed(
                    name,
                    on: coordinator,
                    sessionID: sessionID,
                    workingDirectory: workingDirectory,
                    allowedToolNames: grant
                )
            }

            await coordinator.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorExecutorWithoutTheFlagStaysFilteredAndRefused() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let ordinary = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: false
            )
            let sessionID = "worker_session"

            #expect(await ordinary.isDelegatedExecutor)
            #expect(
                await ordinary.delegatedSurfaceDeniedToolNames(isTaskBound: false)
                    == Set(delegatedSurfaceRootOnlyToolNames + delegatedSurfaceTaskReportingToolNames)
            )
            let names = await ordinary.descriptors(
                allowedToolNames: nil,
                sessionID: sessionID,
                discoversFeatureTools: false
            ).map(\.name)
            for name in delegatedSurfaceRootOnlyToolNames + delegatedSurfaceTaskReportingToolNames {
                #expect(!names.contains(name), "\(name) is offered to an ordinary sub-agent")
                await expectToolNotAllowed(
                    name,
                    on: ordinary,
                    sessionID: sessionID,
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }
            for name in delegatedSurfaceCollaborationToolNames {
                #expect(names.contains(name), "\(name) is missing from an ordinary sub-agent")
            }

            await ordinary.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorExecutorWithABorrowedExecutorForwardsItsAgentToolsToTheBorrowedOne() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let borrowed: AgentBorrowedToolExecutor = { toolCall in "borrowed:\(toolCall.name)" }
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true,
                borrowedSubAgentToolExecutor: borrowed
            )
            let ordinary = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: false,
                borrowedSubAgentToolExecutor: borrowed
            )
            let sessionID = "lead_session"

            for name in delegatedSurfaceAgentToolNames.sorted() {
                let output = try await coordinator.executeThrowingResult(
                    sessionID: sessionID,
                    toolCall: directToolCall(name: name, arguments: [:]),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                ).output
                #expect(output == "borrowed:\(name)")
            }
            let coordinatorNames = await coordinator.descriptors(
                allowedToolNames: nil,
                sessionID: sessionID,
                discoversFeatureTools: false
            ).map(\.name)
            for name in delegatedSurfaceCoordinationToolNames {
                #expect(coordinatorNames.contains(name), "\(name) is missing from the coordinator")
            }
            // Whatever the grant, every one of the names the grant names is
            // offered and none is refused, the delegation tools included.
            let grants: [Set<String>?] = [
                Set(delegatedSurfaceCoordinationToolNames),
                ["agent.", "tasks."],
            ]
            for allowedToolNames in grants {
                let names = await coordinator.descriptors(
                    allowedToolNames: allowedToolNames,
                    sessionID: sessionID,
                    discoversFeatureTools: false
                ).map(\.name)
                #expect(Set(names).count == names.count)
                #expect(
                    Set(names).intersection(delegatedSurfaceCoordinationToolNames).count
                        == delegatedSurfaceCoordinationToolNames.count
                )
                for name in delegatedSurfaceCoordinationToolNames {
                    #expect(
                        await coordinator.delegatedSurfaceDenies(name, sessionID: sessionID) == false,
                        "\(name) is denied to the coordinator"
                    )
                    await expectNotRefusedAsToolNotAllowed(
                        name,
                        on: coordinator,
                        sessionID: sessionID,
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                }
            }

            // The same borrowed surface without the flag still refuses the
            // root-only tools before the borrowed executor can answer.
            for name in delegatedSurfaceRootOnlyToolNames {
                await expectToolNotAllowed(
                    name,
                    on: ordinary,
                    sessionID: sessionID,
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }

            await coordinator.shutdown()
            await ordinary.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorCancelSucceedsEvenWhenTheBorrowedAgentCloseThrows() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let borrowedCalls = DelegatedSurfaceBorrowedCalls()
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true,
                borrowedSubAgentToolExecutor: { toolCall in
                    await borrowedCalls.record(toolCall)
                    throw DelegatedSurfaceBorrowedFailure()
                }
            )
            let sessionID = "lead_session"
            try await createDelegatedSurfaceReportTask(
                on: coordinator,
                sessionID: sessionID,
                workingDirectory: workingDirectory
            )

            let output = try await coordinator.executeThrowingResult(
                sessionID: sessionID,
                toolCall: directToolCall(name: "tasks.cancel", arguments: ["id": "report"]),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            ).output

            // The cancellation went through although the close it triggers
            // failed, and the close asked for the task and nothing else.
            #expect(output.contains("cancelled"))
            let calls = await borrowedCalls.calls
            #expect(calls.map(\.name) == ["agent.close"])
            let closeCall = try #require(calls.first)
            let arguments = try JSONSerialization.jsonObject(
                with: Data(closeCall.argumentsJSON.utf8)
            ) as? [String: String]
            #expect(arguments == ["taskID": "report"])

            await coordinator.shutdown()
        }
    }

    @Test
    func delegatedCoordinatorFailedCancelSendsNoAgentClose() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let borrowedCalls = DelegatedSurfaceBorrowedCalls()
            let coordinator = await makeDelegatedSurfaceCoordinatorExecutor(
                isDelegatedCoordinator: true,
                borrowedSubAgentToolExecutor: { toolCall in
                    await borrowedCalls.record(toolCall)
                    return "borrowed:\(toolCall.name)"
                }
            )
            let sessionID = "lead_session"
            try await createDelegatedSurfaceReportTask(
                on: coordinator,
                sessionID: sessionID,
                workingDirectory: workingDirectory
            )
            func cancel(_ taskID: String) async throws -> String {
                try await coordinator.executeThrowingResult(
                    sessionID: sessionID,
                    toolCall: directToolCall(name: "tasks.cancel", arguments: ["id": taskID]),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                ).output
            }

            // A task the graph does not have.
            await #expect(throws: SessionTaskOrchestratorError.self) {
                try await cancel("missing")
            }
            #expect(await borrowedCalls.calls.isEmpty)

            // The cancellation that succeeds closes the agent assigned to the
            // task; the same one repeated fails, and closes nothing more.
            #expect(try await cancel("report").contains("cancelled"))
            #expect(await borrowedCalls.calls.map(\.name) == ["agent.close"])
            await #expect(throws: SessionTaskOrchestratorError.self) {
                try await cancel("report")
            }
            #expect(await borrowedCalls.calls.map(\.name) == ["agent.close"])

            await coordinator.shutdown()
        }
    }

    @Test
    func subAgentSystemPromptWithoutATaskCarriesNoTaskWorkflowPolicy() async throws {
        try await withDelegatedSurfaceSupportDirectory { _ in
            let taskWorkflowSection = try #require(
                SystemPromptBuilder.taskOrchestrationSection(allowedToolNames: nil)
            )
            let developer = try #require(
                AgentProfileStore.defaultProfiles().first { $0.role == .developer }
            )
            let developerGrant = developer.allowedToolNames(featureStatuses: [])
            let taskWorkflowSectionOfTheGrant = try #require(
                SystemPromptBuilder.taskOrchestrationSection(allowedToolNames: developerGrant)
            )

            let taskLessPrompts = [
                DirectSubAgentRuntime.systemPrompt(name: "worker", allowedToolNames: nil),
                DirectSubAgentRuntime.systemPrompt(
                    name: "worker",
                    allowedToolNames: developerGrant,
                    selectedProfile: developer
                ),
            ]
            for prompt in taskLessPrompts {
                #expect(!prompt.contains(taskWorkflowSection))
                #expect(!prompt.contains(taskWorkflowSectionOfTheGrant))
                #expect(!prompt.contains("Task workflow policy"))
                #expect(!prompt.contains("Assigned task"))
                #expect(prompt.contains("Shared chat:"))
            }

            let taskBoundPrompt = DirectSubAgentRuntime.systemPrompt(
                name: "worker",
                taskID: "report",
                taskAttemptID: "attempt_1",
                allowedToolNames: nil
            )
            #expect(taskBoundPrompt.contains("Assigned task: report"))
            #expect(taskBoundPrompt.contains("Execution attempt: attempt_1"))
            #expect(!taskBoundPrompt.contains("Task workflow policy"))
        }
    }

    @Test
    func taskLessChildExecutorRefusesTheTaskReportingToolsUnderTheirCompatibilityAliases() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let child = try await makeDelegatedSurfaceChild(
                taskBound: false,
                workingDirectory: workingDirectory
            )

            for (alias, canonicalName) in delegatedSurfaceTaskReportingAliases {
                #expect(
                    SubAgentToolRequestCompatibility.canonicalToolName(for: alias) == canonicalName,
                    "\(alias) is not an alias of \(canonicalName)"
                )
                await child.expectRefused(alias, allowedToolNames: nil)
            }

            await child.shutdown()
        }
    }

    @Test
    func taskBoundChildExecutorRefusesTheRootOnlyToolsUnderTheirAliasesAndRunsTheReportingAliases() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let child = try await makeDelegatedSurfaceChild(
                taskBound: true,
                workingDirectory: workingDirectory
            )

            for (alias, canonicalName) in delegatedSurfaceRootOnlyAliases {
                #expect(
                    SubAgentToolRequestCompatibility.canonicalToolName(for: alias) == canonicalName,
                    "\(alias) is not an alias of \(canonicalName)"
                )
                await child.expectRefused(alias, allowedToolNames: nil)
            }

            // The task-reporting tools keep running under their aliases.
            #expect(SubAgentToolRequestCompatibility.canonicalToolName(for: "list_tasks") == "tasks.list")
            #expect(SubAgentToolRequestCompatibility.canonicalToolName(for: "tasks_get") == "tasks.get")
            let taskList = try await child.run("list_tasks", allowedToolNames: nil)
            let taskDetails = try await child.run(
                "tasks_get",
                ["id": "report"],
                allowedToolNames: nil
            )
            #expect(taskList.contains("report"))
            #expect(taskDetails.contains("Report findings"))

            await child.shutdown()
        }
    }
}

/// The root-only tools and the task-reporting tools: the nine names a child
/// without a task neither sees nor runs.
private let delegatedSurfaceDeniedToolNames: [String] =
    delegatedSurfaceRootOnlyToolNames + delegatedSurfaceTaskReportingToolNames

/// Every `agent.*` and `tasks.*` tool: the twelve names a root session sees.
private let delegatedSurfaceCoordinationToolNames: [String] =
    delegatedSurfaceDeniedToolNames + delegatedSurfaceCollaborationToolNames

/// The delegation lifecycle tools, which a delegated coordinator runs only
/// through the executor it borrows from its parent.
private let delegatedSurfaceDelegationToolNames: [String] =
    delegatedSurfaceRootOnlyToolNames.filter { $0.hasPrefix("agent.") }

/// The compatibility aliases of the delegation lifecycle tools.
private let delegatedSurfaceDelegationAliases: [String] = delegatedSurfaceRootOnlyAliases
    .filter { delegatedSurfaceDelegationToolNames.contains($0.canonicalName) }
    .map(\.alias)

/// The calls a borrowed executor received, in order.
private actor DelegatedSurfaceBorrowedCalls {
    private(set) var calls: [AgentBorrowedToolCall] = []

    func record(_ call: AgentBorrowedToolCall) {
        calls.append(call)
    }
}

/// What a borrowed executor throws when its parent cannot serve a call.
private struct DelegatedSurfaceBorrowedFailure: Error {}

/// Creates the task `report` of the graph `graph` as `executor`, which must be
/// able to run `tasks.create`.
private func createDelegatedSurfaceReportTask(
    on executor: DirectToolExecutor,
    sessionID: String,
    workingDirectory: URL
) async throws {
    _ = try await executor.executeThrowingResult(
        sessionID: sessionID,
        toolCall: directToolCall(
            name: "tasks.create",
            arguments: [
                "graphID": "graph",
                "tasks": [["id": "report", "title": "Report findings"]],
            ]
        ),
        workingDirectory: workingDirectory,
        allowedToolNames: nil
    )
}

/// Compatibility aliases of the task-reporting tools, with the canonical tool
/// each one is normalized to by `SubAgentToolRequestCompatibility`.
private let delegatedSurfaceTaskReportingAliases: [(alias: String, canonicalName: String)] = [
    ("list_tasks", "tasks.list"), ("tasks_list", "tasks.list"),
    ("tasks_get", "tasks.get"), ("tasks_status", "tasks.get"),
    ("tasks_set", "tasks.update"),
]

/// Compatibility aliases of root-only tools, with the canonical tool each one
/// is normalized to by `SubAgentToolRequestCompatibility`.
private let delegatedSurfaceRootOnlyAliases: [(alias: String, canonicalName: String)] = [
    ("tasks_cancel", "tasks.cancel"), ("tasks_stop", "tasks.cancel"),
    ("tasks_rerun", "tasks.retry"), ("tasks_add", "tasks.create"),
    ("agent_stop", "agent.close"), ("agent_join", "agent.wait"),
    ("agent_spawn", "agent.create"),
]

/// A child executor that borrows its parent's agent-runtime surface, with the
/// parent runtime and the root executor that created the shared task graph.
private struct DelegatedSurfaceChild {
    let rootExecutor: DirectToolExecutor
    let parentRuntime: DirectSubAgentRuntime
    let executor: DirectToolExecutor
    let agentID: String
    let workingDirectory: URL

    var sessionID: String { "\(agentID)_session" }

    func shutdown() async {
        await executor.shutdown()
        await rootExecutor.shutdown()
        await parentRuntime.shutdown()
    }

    /// The names of the tools the executor offers the child under
    /// `allowedToolNames`.
    func offeredNames(allowedToolNames: Set<String>?) async -> [String] {
        await executor.descriptors(
            allowedToolNames: allowedToolNames,
            sessionID: sessionID,
            discoversFeatureTools: false
        ).map(\.name)
    }

    /// Runs `name` as the child and returns its output.
    func run(
        _ name: String,
        _ arguments: [String: Any] = [:],
        allowedToolNames: Set<String>?
    ) async throws -> String {
        try await executor.executeThrowingResult(
            sessionID: sessionID,
            toolCall: directToolCall(name: name, arguments: arguments),
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames
        ).output
    }

    /// Records an issue unless running `name` as the child throws
    /// `toolNotAllowed` for that very name.
    func expectRefused(
        _ name: String,
        allowedToolNames: Set<String>?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await expectToolNotAllowed(
            name,
            on: executor,
            sessionID: sessionID,
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames,
            sourceLocation: sourceLocation
        )
    }
}

/// Creates the child `worker`, through the parent runtime, and its executor.
/// A task-bound child takes the task `report` of the graph `graph` that the
/// root executor creates first; a taskless child gets no graph, because the
/// orchestrator refuses a graph once a root session delegated without a task.
/// Both executors have no installed feature, so nothing depends on the host.
private func makeDelegatedSurfaceChild(
    taskBound: Bool,
    workingDirectory: URL
) async throws -> DelegatedSurfaceChild {
    let orchestrator = SessionTaskOrchestrator()
    let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
        throw DirectSubAgentBackendFactoryError.unavailable
    }
    let rootExecutor = DirectToolExecutor(
        swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
        subAgentContextualBackendFactory: unavailableFactory
    )
    await rootExecutor.installTaskOrchestrator(orchestrator)
    if taskBound {
        _ = try await rootExecutor.executeThrowingResult(
            sessionID: "root",
            toolCall: directToolCall(
                name: "tasks.create",
                arguments: [
                    "graphID": "graph",
                    "tasks": [["id": "report", "title": "Report findings"]],
                ]
            ),
            workingDirectory: workingDirectory,
            allowedToolNames: ["tasks.create"]
        )
    }

    let parentRuntime = makeDirectSubAgentRuntime(backend: CapturingSubAgentRuntimeBackend())
    await parentRuntime.installTaskOrchestrator(orchestrator)
    var arguments: [String: JSONValue] = [
        "name": .string("worker"),
        "profile": .string("Developer"),
    ]
    if taskBound {
        arguments["taskID"] = .string("report")
    }
    _ = try await parentRuntime.createAgents(
        arguments: arguments,
        workingDirectory: workingDirectory,
        parentAllowedToolNames: ["tasks.create"],
        rootSessionID: "root"
    )

    let snapshot = try #require(await parentRuntime.snapshots().first)
    let childExecutor = DirectToolExecutor(
        swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
        borrowedSubAgentToolExecutor: { toolCall in
            try await parentRuntime.executeBorrowedSubAgentTool(
                senderID: snapshot.id,
                rootSessionID: "root",
                toolCall: toolCall
            )
        },
        subAgentContextualBackendFactory: unavailableFactory
    )
    await childExecutor.installTaskOrchestrator(orchestrator)
    return DelegatedSurfaceChild(
        rootExecutor: rootExecutor,
        parentRuntime: parentRuntime,
        executor: childExecutor,
        agentID: snapshot.id,
        workingDirectory: workingDirectory
    )
}

/// Checks the surface of a child without a task under `allowedToolNames`: none
/// of the nine denied names is offered and each one is refused with
/// `toolNotAllowed`, while the collaboration tools are offered. Returns the
/// offered names.
private func expectTaskLessDelegatedSurface(
    of child: DelegatedSurfaceChild,
    allowedToolNames: Set<String>?
) async -> [String] {
    let names = await child.offeredNames(allowedToolNames: allowedToolNames)
    for name in delegatedSurfaceDeniedToolNames {
        #expect(!names.contains(name), "\(name) is offered to a child without a task")
    }
    for name in delegatedSurfaceCollaborationToolNames {
        #expect(names.contains(name), "\(name) is missing from the child descriptors")
    }
    #expect(Set(names).count == names.count)

    for name in delegatedSurfaceDeniedToolNames {
        await child.expectRefused(name, allowedToolNames: allowedToolNames)
    }
    return names
}

/// Runs `name` on `executor` and records an issue unless it throws
/// `toolNotAllowed` for that very name.
private func expectToolNotAllowed(
    _ name: String,
    on executor: DirectToolExecutor,
    sessionID: String,
    workingDirectory: URL,
    allowedToolNames: Set<String>?,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await executor.executeThrowingResult(
            sessionID: sessionID,
            toolCall: directToolCall(name: name, arguments: [:]),
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames
        )
        Issue.record("\(name) ran on a delegated executor", sourceLocation: sourceLocation)
    } catch DirectToolExecutor.DirectToolExecutorError.toolNotAllowed(let toolName) {
        #expect(toolName == name, sourceLocation: sourceLocation)
    } catch {
        Issue.record(
            "\(name) failed with \(error) instead of toolNotAllowed",
            sourceLocation: sourceLocation
        )
    }
}

/// A child executor whose execution context is a sub-agent's and, with
/// `isDelegatedCoordinator`, a delegated coordinator's, with an empty feature
/// runtime and the task orchestrator of a fresh session. It borrows nothing
/// unless `borrowedSubAgentToolExecutor` is given.
private func makeDelegatedSurfaceCoordinatorExecutor(
    isDelegatedCoordinator: Bool,
    borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil
) async -> DirectToolExecutor {
    let unavailableFactory: DirectSubAgentContextualBackendFactory = { _ in
        throw DirectSubAgentBackendFactoryError.unavailable
    }
    let executor = DirectToolExecutor(
        swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
        borrowedSubAgentToolExecutor: borrowedSubAgentToolExecutor,
        toolExecutionContext: ToolExecutionContext(
            isSubAgent: true,
            isDelegatedCoordinator: isDelegatedCoordinator
        ),
        subAgentContextualBackendFactory: unavailableFactory
    )
    await executor.installTaskOrchestrator(SessionTaskOrchestrator())
    return executor
}

/// Runs `name` with no arguments on `executor` and records an issue only if it
/// throws `toolNotAllowed`: any other outcome, an argument error included,
/// means the call was admitted and reached its tool.
private func expectNotRefusedAsToolNotAllowed(
    _ name: String,
    on executor: DirectToolExecutor,
    sessionID: String,
    workingDirectory: URL,
    allowedToolNames: Set<String>?,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await executor.executeThrowingResult(
            sessionID: sessionID,
            toolCall: directToolCall(name: name, arguments: [:]),
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames
        )
    } catch DirectToolExecutor.DirectToolExecutorError.toolNotAllowed(let toolName) {
        Issue.record(
            "\(name) was refused as not allowed (\(toolName))",
            sourceLocation: sourceLocation
        )
    } catch {
        // Admitted: the tool itself rejected the empty arguments.
    }
}
