# Ticket Validation Report

Ticket: [#675 — Notifications : remplacer les bandeaux par des toasts en bas à droite](https://github.com/hadrienl/polyvibe-dev/issues/675)

## Requirements checklist

| Requirement | Status | Evidence |
|---|---|---|
| Bottom-right cards without shifting the session | IMPLEMENTED | `RootView.workspace` overlays `WorkspaceToastStack`; template settings use the same stack. |
| Message, wrapping actions and accessible dismissal | IMPLEMENTED | `WorkspaceToast` and `ToastActionsLayout`; localized Dismiss label and opaque light/dark surfaces. |
| Open the session actually named by a failure | IMPLEMENTED | `RootView.openSessionAction(for:)` resolves its stored ID, reveals folded groups and opens archived records. Missing sessions offer no stale action. |
| Navigation from session-action failures and report rows | IMPLEMENTED | `ActionFailure.sessionID`; Open Session callbacks in `RefreshFailureToast`, `RestoreReportToast` and `BatchReportToast`. |
| Existing actions and lifetimes | IMPLEMENTED | Existing model callbacks retained for storage, host, agents, restoration, permissions, reports, reconnects and session states. No new timers or automatic answers. |
| Complete generalization of the old notification strips | IMPLEMENTED | Closed/archived states, in-process-agent notices, file drops, side-terminal failures, web approvals and template notices use the same cards. Their former strips and competing overlays are removed. |
| Long piles remain reachable | IMPLEMENTED | Measured scroll content, bottom anchor and viewport bounded to 70% of available height. |
| Narrow windows and technical details | IMPLEMENTED | Width follows the detail column; actions wrap; failure diagnostics and report rows expand inside the scrollable stack. |
| Dismissal and deduplication | IMPLEMENTED | `SessionToastState` remembers dismissals per session and lifecycle, suppresses state notices under that session’s errors, and distinguishes later closures from renames/navigation. |
| Web approval semantics | IMPLEMENTED | Explicit choices, model timeout, Escape-to-deny, modal accessibility and high-priority announcement retained. No implicit close action. |
| Accessibility and translations | IMPLEMENTED | Existing announcements and localized strings retained; all 16 language catalogs pass validation. Empty overlay space stays interactive. |
| No activity center in this iteration | IMPLEMENTED | No new history, persistence or inbox. |

## Test coverage

| Scenario | Coverage |
|---|---|
| Actions fit at 300 and 640 points without overlap | `WorkspaceToastTests.actionsFit` |
| Eight cards keep the bottom card reachable | `WorkspaceToastTests.pileIsBounded` |
| Session still accepts clicks outside cards | `WorkspaceToastTests.backgroundRemainsInteractive` |
| Closed/archived states, drafts, errors and independent dismissal | `SessionToastStateTests` |
| Rename does not restore a notice; a later closure does | `SessionToastStateTests.renameIsNotAnotherClosure` and `newLifecycle` |
| Correct session ID on an action failure | `SessionActionFailureTests` |
| Existing session, template, drop, terminal and approval actions | Targeted regression suites: 250 tests across 28 suites passed. |
| Light/dark appearance | Native offscreen SwiftUI captures inspected in both appearances. |
| Native demo | Reviewed with five fictional sessions; verified removal of the upper closed-state strip and replacement by a single error toast. |
| Format, localization and external-open checks | Changed files pass swift-format; catalog and external-open checks and their own tests pass; no whitespace errors. |

## Final verification

- 250 targeted regression tests passed, followed by 16 final confirmation tests.
- The final macOS application built successfully in Release, signed ad hoc with the companion disabled for this isolated verification build.
- Formatting, all 16 translation languages, external-open validation and whitespace checks passed.

## Independent review follow-up

The independent review identified a recovery regression for a terminal session without a mounted
pane: the failure toast suppressed the closed-state toast but had no Restart action. The failure
card now uses `restartAction(for: failure.sessionID)` and retains the existing eligibility guard.
`SessionRestartTests.failureToastKeepsRestartWithoutPane` exercises the real RootView card action:
missing folder, no pane, restored folder, changed selection, and exactly one launch of the original
session. The focused integration test and all 42 tests across the restart/toast regression suites
pass; the independent reviewer confirmed the fix without identifying a new regression.

## Issues found

No missing implementation requirements. The conversation’s inline composer state and form validation remain contextual content; they are not top-of-workspace notification strips.

## Verdict

COMPLETE for the approved toast implementation. No deployment or change to the running primary application is part of this change.
