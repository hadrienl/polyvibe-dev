# Workspace notifications as toasts

Date: 2026-12-01 · Ticket: #675

## Context

Full-width notices at the top of the workspace pushed the session down, exposed long diagnostic
paths before the useful actions and accumulated across unrelated incidents. A notice could name
another session without offering a direct way to reach it. A separate closed-state strip also
duplicated the conversation's own status.

## Decision

Workspace notifications share one stack of cards at the bottom right of the detail column. The
session keeps its full size. Each card places the message above its actions, with a labeled close
button where dismissing is supported. Actions wrap and the stack scrolls within 70% of the
available detail height. The stack must leave the session interactive outside its bounds.

The stack covers store and action failures, terminal-host and agent notices, restoration and batch
reports, permissions to apply, closed and archived session states, dropped files, side-terminal
failures and web approval requests. The template library uses the same component in its own page.

The existing model owns every notice's lifetime and action. The view introduces no timeout, silent
resolution or notification history. Web approvals retain their explicit answers, Escape-to-deny,
modal accessibility and model timeout; dismissing another card cannot answer an approval.

An action concerning a session offers Open Session. Expanded reports offer it for each affected
session. Navigation uses the ID captured by the failure, reveals folded groups and opens archived
records appropriately. A session no longer present offers no stale action.

A session's state notice is suppressed while an error for that session is visible. A dismissal is
remembered for that window and lifecycle, independently for each session. Navigation and renaming
do not restore it; a subsequent closure or archive may show a fresh state notice. The conversation's
inline status, editing toolbars and the empty-state content remain part of their respective views.

## Validation

Native offscreen layout tests cover narrow and wide cards, non-overlapping actions, a long pile,
and click-through outside the cards. State tests cover dismissal, later lifecycles, drafts and
error deduplication. Existing session, template, drop, terminal and browser tests cover the retained
actions and approval semantics. The isolated demo was reviewed with fictional sessions in the
native application.
