import CmuxSwiftRender
import Foundation
import Testing

@testable import CmuxSidebar

/// `workspaces[i].tmux` in the custom-sidebar data (BACKLOG 3 and 10, STATUS-PLAN.md T6).
@Suite("Custom sidebar tmux field")
struct CustomSidebarTmuxFieldTests {
    private func workspace(tmux: CustomSidebarWorkspaceSnapshot.Tmux?) -> CustomSidebarWorkspaceSnapshot {
        CustomSidebarWorkspaceSnapshot(
            id: UUID(), title: "work", isSelected: true, isPinned: false, index: 0,
            directory: "/", listeningPorts: [], unreadCount: 0, surfaces: [], surfaceCount: 0,
            customDescription: nil, customColor: nil, gitBranch: nil, gitIsDirty: false,
            pullRequestValues: [], progress: nil, latestConversationMessage: nil,
            latestSubmittedMessage: nil, latestSubmittedAt: nil, remote: nil,
            taskStatus: "todo", tmux: tmux
        )
    }

    @Test("A mirror workspace carries its session and status line")
    func mirrorWorkspace() throws {
        let tmux = CustomSidebarWorkspaceSnapshot.Tmux(
            session: "work",
            statusLeft: "L-work",
            statusRight: "R",
            statusRuns: [
                .init(text: "L-work", foreground: "#cd0000", background: nil, bold: true),
                .init(text: "  ", foreground: nil, background: nil, bold: false),
                .init(text: "R", foreground: nil, background: "#002b36", bold: false),
            ]
        )
        let value = try #require(CustomSidebarDataContextBuilder().workspaceValue(workspace(tmux: tmux)).member("tmux"))
        #expect(value.member("session") == .string("work"))
        #expect(value.member("statusLeft") == .string("L-work"))
        #expect(value.member("statusRight") == .string("R"))
        guard case let .array(runs)? = value.member("statusRuns") else {
            Issue.record("statusRuns is not an array")
            return
        }
        #expect(runs.count == 3)
        #expect(runs[0].member("fg") == .string("#cd0000"))
        #expect(runs[0].member("bold") == .bool(true))
        #expect(runs[2].member("bg") == .string("#002b36"))
    }

    @Test("Other workspaces have no tmux field")
    func otherWorkspace() {
        let fields = CustomSidebarDataContextBuilder().workspaceValue(workspace(tmux: nil))
        guard case let .object(object) = fields else {
            Issue.record("workspace value is not an object")
            return
        }
        #expect(object["tmux"] == nil)
    }
}
