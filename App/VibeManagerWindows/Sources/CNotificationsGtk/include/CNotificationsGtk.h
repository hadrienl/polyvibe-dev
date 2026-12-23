#pragma once

/// The notifications of the desktop and the number on the application's icon in its dock (#508), in
/// C: GVariant's and GSettings' functions are variadic. On GTK's thread, except where it is said.

typedef void (*polyvibe_notification_answer)(const char *token, const char *action);

/// The user's answers are actions of the application, which the desktop activates. `window` is the
/// GtkWindow the click may bring forward.
void polyvibe_notifications_start(void *window, polyvibe_notification_answer answer);
/// Whether the desktop reads a notification's body as markup, as KDE's service does and GNOME's
/// does not: `<` hides what follows it there. Called off GTK's thread too: it waits for an answer.
int polyvibe_notifications_read_markup(void);
/// `body` as the desktop reads it. `actions` and `labels`: the buttons, `count` of them. A click on the notification itself answers
/// "open".
void polyvibe_notification_show(const char *token, const char *title, const char *body,
                                const char *const *actions, const char *const *labels, int count);
void polyvibe_notification_withdraw(const char *token);
/// 0 when GNOME's settings turn the notifications of the application off, 1 when they leave them
/// on, -1 where no setting says.
int polyvibe_notifications_allowed(void);
/// Whether the desktop's Do Not Disturb is on: GNOME's setting, or what KDE's notifications answer
/// — within two seconds: not to be called on GTK's thread. GNOME's own switch of the application's
/// sounds counts too.
int polyvibe_notifications_quiet(void);
/// Whether the user's session is locked, as GNOME and KDE tell systemd; 0 where nobody says. Not to
/// be called on GTK's thread: it waits for an answer.
int polyvibe_session_locked(void);
/// Waits for the desktop to have been sent what was asked.
void polyvibe_notifications_flush(void);
/// Ubuntu's dock, KDE's taskbar and others show the number; GNOME alone shows none.
void polyvibe_badge_set(int count);
