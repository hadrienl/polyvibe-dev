import VibeAgents
import VibeBrowser

/// What an agent starts this executable for (#505): the hook that reports its activity, on Windows,
/// and the bridge to the application's tools. Asked first at launch, before anything is composed.
public enum AgentHelpers {
  /// Runs the one the arguments ask for, and never returns then.
  public static func runIfRequested() {
    AgentActivityHookProgram.runIfRequested()
    BrowserBridge.runIfRequested()
  }
}
