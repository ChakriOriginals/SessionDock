import Testing
@testable import SessionDock

@Suite struct TerminalTests {
    @Test func explainsADeniedAutomationPermission() {
        let error = TerminalError(output: "execution error: Not authorized to send Apple events to Terminal. (-1743)", app: .terminal)
        #expect(error == .automationDenied(.terminal))
    }

    @Test func keepsOtherErrorsReadable() {
        #expect(TerminalError(output: "boom\n", app: .iterm) == .failed(.iterm, "boom"))
    }

    /// The command must arrive as an argument. A script with the command inside could be broken out of.
    @Test func scriptsTakeTheCommandAsAnArgument() {
        for app in TerminalApp.allCases {
            #expect(app.script.contains("on run argv"))
            #expect(app.script.contains("item 1 of argv"))
        }
    }
}
