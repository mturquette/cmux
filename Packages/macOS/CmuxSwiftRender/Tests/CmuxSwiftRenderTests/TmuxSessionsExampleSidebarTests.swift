import Foundation
import Testing
@testable import CmuxSwiftRender

/// The tmux-sessions prototype sidebar (`Examples/CustomSidebars/tmux-sessions.swift`, BACKLOG 10),
/// interpreted against data shaped like the app's: one mirrored session with two windows and
/// one plain workspace. On the owner's Mac (2026-12-05) the session row was missing, the window
/// rows were spread far apart, and a click on a window row did nothing.
@Suite struct TmuxSessionsExampleSidebarTests {
    private let interpreter = SwiftViewInterpreter()

    private static let source: String = {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CmuxSwiftRenderTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // CmuxSwiftRender
            .deletingLastPathComponent() // macOS
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent()
        let file = repoRoot.appendingPathComponent("Examples/CustomSidebars/tmux-sessions.swift")
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }()

    private static let state: [String: SwiftValue] = [
        "workspaces": .array([
            .object([
                "id": .string("ws-scout"),
                "title": .string("Scout"),
                "selected": .bool(true),
                "unread": .int(0),
                "tmux": .object([
                    "session": .string("Scout"),
                    "statusLeft": .string(" petit "),
                    "statusRight": .string(" Sat 2026-12-05 "),
                    "statusRuns": .array([
                        .object(["text": .string(" petit "), "bold": .bool(true), "fg": .string("#ffffff"), "bg": .string("#0087af")]),
                        .object(["text": .string(" Sat 2026-12-05 "), "bold": .bool(false)]),
                    ]),
                ]),
                "tabs": .array([
                    .object(["id": .string("tab-1"), "title": .string("YNAB Mom & Dad"), "focused": .bool(false),
                             "hasUnread": .bool(false), "surfaceId": .string("surface-1")]),
                    .object(["id": .string("tab-2"), "title": .string("cmux dev"), "focused": .bool(true),
                             "hasUnread": .bool(false), "surfaceId": .string("surface-2")]),
                ]),
            ]),
            .object([
                "id": .string("ws-home"),
                "title": .string("~"),
                "selected": .bool(false),
                "unread": .int(0),
                "tabs": .array([]),
            ]),
        ]),
    ]

    private func render() throws -> RenderNode {
        #expect(!Self.source.isEmpty, "the example file was not found")
        return try #require(interpreter.evaluate(Self.source, state: Self.state))
    }

    private func allNodes(_ node: RenderNode) -> [RenderNode] {
        [node] + node.children.flatMap(allNodes) + node.modifiers.flatMap { $0.children.flatMap(allNodes) }
    }

    private func texts(_ node: RenderNode) -> [String] {
        allNodes(node).filter { $0.kind == .text }.compactMap(\.text)
    }

    /// The button whose label shows `title`.
    private func button(showing title: String, in root: RenderNode) -> RenderNode? {
        allNodes(root).first { $0.kind == .button && texts($0).contains(title) }
    }

    @Test func theSessionRowShowsTheSessionNameAndItsStatusLine() throws {
        let root = try render()
        let header = try #require(button(showing: "Scout", in: root), "no row shows the session name")
        #expect(texts(header).contains(" petit "))
        #expect(texts(header).contains(" Sat 2026-12-05 "))
        #expect(header.action?.commands == [.cmux(method: "workspace.select", params: ["workspace_id": "ws-scout"])])
    }

    @Test func aClickOnAWindowRowSelectsThatWindowsTab() throws {
        let root = try render()
        for (title, surface) in [("YNAB Mom & Dad", "surface-1"), ("cmux dev", "surface-2")] {
            let row = try #require(button(showing: title, in: root), "no row for \(title)")
            let commands = row.action?.commands ?? []
            #expect(
                commands.contains(.cmux(method: "surface.focus", params: ["surface_id": surface, "workspace_id": "ws-scout"])),
                "\(title): \(commands)"
            )
        }
    }

    @Test func otherWorkspacesAreListedBelowTheSessions() throws {
        let root = try render()
        let row = try #require(button(showing: "~", in: root))
        #expect(row.action?.commands == [.cmux(method: "workspace.select", params: ["workspace_id": "ws-home"])])
    }

    /// The sidebar renderer draws `.padding` with one number as written, and anything else
    /// (such as `.padding(.leading, 18)`) as SwiftUI's default padding on every side, which
    /// spread the window rows far apart. Every padding in the file must be drawn as written.
    @Test func everyPaddingIsDrawnAsWritten() throws {
        let root = try render()
        for node in allNodes(root) {
            for modifier in node.modifiers where modifier.name == "padding" {
                #expect(modifier.args.count == 1 && Double(modifier.firstValue ?? "") != nil, "\(modifier.args)")
            }
        }
    }
}
