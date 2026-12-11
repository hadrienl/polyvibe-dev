// The text of a terminal read back without a view (#493) lives in VibeTerminalReading, which builds
// on Windows and Linux too; the Mac's views and their callers keep reaching it from here.
@_exported import VibeTerminalReading
