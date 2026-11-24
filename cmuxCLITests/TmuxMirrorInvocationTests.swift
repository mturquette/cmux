import Foundation
import Testing

// TmuxMirrorInvocation.swift compiles into this target, so it needs no app import.

/// The `cmux tmux-mirror` argument contract.
@Suite struct TmuxMirrorInvocationTests {
    @Test func noArgumentsMirrorsTheCallersServer() throws {
        let invocation = try TmuxMirrorInvocation.parse([])
        #expect(invocation.action == .mirror)
        #expect(invocation.server == .callerDefault)
        #expect(invocation.focus == nil)
        #expect(!invocation.newWindow)
    }

    @Test func serverFlagsSelectTheServer() throws {
        #expect(try TmuxMirrorInvocation.parse(["--socket-name", "work"]).server == .socketName("work"))
        #expect(try TmuxMirrorInvocation.parse(["--socket-path", "/tmp/s"]).server == .socketPath("/tmp/s"))
        #expect(throws: CLIError.self) {
            try TmuxMirrorInvocation.parse(["--socket-name", "a", "--socket-path", "/tmp/s"])
        }
    }

    @Test func focusFlagsOverrideTheDefault() throws {
        #expect(try TmuxMirrorInvocation.parse(["--focus"]).focus == true)
        #expect(try TmuxMirrorInvocation.parse(["--no-focus"]).focus == false)
    }

    @Test func mirrorOptionsAreKept() throws {
        let invocation = try TmuxMirrorInvocation.parse(["--new-window", "--name", "dev"])
        #expect(invocation.newWindow)
        #expect(invocation.workspaceName == "dev")
    }

    @Test(arguments: ["list", "ls"])
    func listTakesOnlyServerFlags(_ verb: String) throws {
        #expect(try TmuxMirrorInvocation.parse([verb, "--socket-name", "x"]).action == .list)
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse([verb, "--name", "x"]) }
    }

    @Test func attachNeedsASession() throws {
        #expect(try TmuxMirrorInvocation.parse(["attach", "work"]).action == .attach(session: "work"))
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["attach"]) }
    }

    /// BACKLOG 17: `new` (tmux's word) and `start` (the word the owner reached for)
    /// create the session if needed and mirror it.
    @Test(arguments: ["new", "start", "NEW"])
    func newAndStartCreateOrAttachASession(_ verb: String) throws {
        #expect(try TmuxMirrorInvocation.parse([verb, "dnd"]).action == .new(session: "dnd", cwd: nil))
        #expect(try TmuxMirrorInvocation.parse([verb, "dnd", "--cwd", "/tmp/x"]).action
            == .new(session: "dnd", cwd: "/tmp/x"))
        #expect(try TmuxMirrorInvocation.parse(["--cwd", "/tmp/x", verb, "dnd"]).action
            == .new(session: "dnd", cwd: "/tmp/x"))
        let withOptions = try TmuxMirrorInvocation.parse([verb, "dnd", "--socket-name", "w", "--no-focus"])
        #expect(withOptions.server == .socketName("w"))
        #expect(withOptions.focus == false)
    }

    /// Names tmux would change (`.` and `:` become `_`) or cannot take are refused
    /// before anything is created, so the mirror never names a session that does not exist.
    @Test(arguments: ["dnd.x", "a:b", "", "  ", "$HOME", "$3"])
    func newRefusesNamesTmuxWouldChange(_ name: String) {
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["new", name]) }
    }

    /// Review F50: a name outside printable ASCII, or with a control character, leaves a
    /// session the mirror cannot find (tmux prints such bytes as `_` to a client that is not
    /// flagged UTF-8), so `new` refuses it before creating anything.
    @Test(arguments: ["émoji🙂", "café", "日本", "tab\there", "bell\u{7}", "del\u{7f}"])
    func newRefusesNamesOutsidePrintableASCII(_ name: String) {
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["new", name]) }
    }

    @Test func newNeedsASessionName() {
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["new"]) }
    }

    @Test func cwdBelongsToNewOnly() {
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["--cwd", "/tmp"]) }
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["attach", "dnd", "--cwd", "/tmp"]) }
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["new", "dnd", "--cwd"]) }
    }

    /// Names are kept exactly as typed: tmux receives them as one argument.
    @Test(arguments: ["my session", "it's", "a$HOME", "a-b", "x~y_z+1"])
    func newKeepsOtherNamesAsTyped(_ name: String) throws {
        #expect(try TmuxMirrorInvocation.parse(["new", name]).action == .new(session: name, cwd: nil))
    }

    /// BACKLOG 18: `detach` belongs to tmux-mirror now, with or without a session.
    @Test func detachTakesAnOptionalSession() throws {
        #expect(try TmuxMirrorInvocation.parse(["detach"]).action == .detach(session: nil))
        #expect(try TmuxMirrorInvocation.parse(["detach", "dnd"]).action == .detach(session: "dnd"))
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["detach", "dnd", "--new-window"]) }
    }

    @Test func helpListsNewStartAndDetach() {
        #expect(TmuxMirrorInvocation.usage.contains("tmux-mirror new <session>"))
        #expect(TmuxMirrorInvocation.usage.contains("start"))
        #expect(TmuxMirrorInvocation.usage.contains("tmux-mirror detach"))
    }

    @Test(arguments: ["create", "close", "status", "cleanup"])
    func localTmuxSubcommandsPointAtLocalTmux(_ verb: String) {
        do {
            _ = try TmuxMirrorInvocation.parse([verb])
            Issue.record("expected \(verb) to be refused")
        } catch let error as CLIError {
            #expect(error.message.contains("local-tmux"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func unknownInputIsRefused() {
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["frobnicate"]) }
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["--port", "22"]) }
        #expect(throws: CLIError.self) { try TmuxMirrorInvocation.parse(["--socket-name"]) }
    }

    @Test func helpNamesLocalTmux() {
        #expect(TmuxMirrorInvocation.usage.contains("cmux local-tmux"))
    }
}
