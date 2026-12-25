import Foundation
import Testing

@testable import VibeAgents

/// What a program started before an installer misses, read back from Windows' registry (#880).
@Suite("The environment an agent is looked for in, as it is now")
struct AgentSearchEnvironmentTests {
  private typealias Registry = AgentSearchEnvironment.Registry

  @Test("The registry's folders follow the inherited ones, each once, their variables replaced")
  func path() {
    let environment = AgentSearchEnvironment.merged(
      ["Path": #"C:\Windows;C:\Old"#, "LOCALAPPDATA": #"C:\Users\Zoé B\AppData\Local"#],
      with: Registry(
        machine: ["Path": #"c:\windows\;"C:\Program Files\nodejs""#],
        user: ["Path": #"%LOCALAPPDATA%\Programs\OpenAI\Codex\bin;;%NOWHERE%\bin"#]))
    #expect(
      environment["Path"]
        == [
          #"C:\Windows"#, #"C:\Old"#, #"C:\Program Files\nodejs"#,
          #"C:\Users\Zoé B\AppData\Local\Programs\OpenAI\Codex\bin"#, #"%NOWHERE%\bin"#,
        ].joined(separator: ";"))
    #expect(environment["PATH"] == nil)
  }

  @Test("An installer's variable the application was started without is taken, resolved")
  func variables() {
    let environment = AgentSearchEnvironment.merged(
      ["PATH": "", "SCOOP": #"D:\scoop"#, "USERPROFILE": #"C:\Users\me"#],
      with: Registry(
        user: [
          "PNPM_HOME": #"%USERPROFILE%\pnpm"#, "SCOOP": #"C:\other"#, "SECRET": "x",
          "Path": #"%PNPM_HOME%\bin"#,
        ]))
    #expect(environment["PNPM_HOME"] == #"C:\Users\me\pnpm"#)
    #expect(environment["SCOOP"] == #"D:\scoop"#)
    #expect(environment["SECRET"] == nil)
    #expect(environment["PATH"] == #"C:\Users\me\pnpm\bin"#)
  }

  @Test("Variables that name each other do not turn for ever")
  func cycle() {
    let environment = AgentSearchEnvironment.merged(
      ["Path": #"C:\Windows"#],
      with: Registry(user: ["A": "%B%", "B": "%A%", "Path": #"%A%\bin"#]))
    #expect(environment["Path"]?.hasPrefix(#"C:\Windows"#) == true)
  }
}
