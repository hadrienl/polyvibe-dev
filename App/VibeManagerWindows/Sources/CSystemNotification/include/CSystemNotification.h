#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <wchar.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The toasts of Windows and the badge of the taskbar's button (#508). Everything but
/// `polyvibe_toasts_reachable` is called on the window's thread, in its apartment (STA), whose
/// messages it needs.

/// `arguments` is what the toast or its button was given as such.
typedef void (*polyvibe_toast_answer)(const wchar_t *arguments);

/// Registers this copy with the notifications of Windows under `identifier`: the name and the icon
/// (a PNG's path, or NULL) shown above its toasts, and `activator`, the class (`{…}`) Windows calls
/// with the user's answer while the process runs. Takes away what an earlier run left. False when
/// Windows' notification service does not answer: called again once it does (#839).
bool polyvibe_toasts_start(const wchar_t *identifier, const wchar_t *name, const wchar_t *icon,
                           const wchar_t *activator, polyvibe_toast_answer answer);
/// Whether Windows' notification service answers for `identifier`. Asked again and again, it is
/// called off the window's thread, which it could hold.
bool polyvibe_toasts_reachable(const wchar_t *identifier);
/// Shows the toast `xml` describes, in the place of the one with the same `tag`. `quietly` leaves
/// it in the notification center, without a banner.
bool polyvibe_toast_show(const wchar_t *tag, const wchar_t *xml, bool quietly);
/// Whether a toast with this `tag` is still in the notification center.
bool polyvibe_toast_is_shown(const wchar_t *tag);
/// False when Windows did not take it.
bool polyvibe_toast_withdraw(const wchar_t *tag);
/// 1 when Windows shows this copy's toasts, 0 when it does not, -1 when it does not say: so it is
/// too, its service running, until this copy has shown a first one.
int polyvibe_toasts_allowed(void);
/// 1 while Do Not Disturb, or Windows 10's Focus Assist, keeps the toasts quiet, 0 while it does
/// not, -1 when Windows does not say. Without `asks_service`, only what the shell publishes is
/// read: for a notification service that is stopped, which the question would start again.
int polyvibe_toasts_quiet(bool asks_service);
/// Whether the user's session is locked; true too when Windows does not say.
bool polyvibe_session_locked(void);
/// Ends the answers; `clears` takes away every toast, `forgets` the registration itself.
void polyvibe_toasts_close(bool clears, bool forgets);

/// The number drawn over the taskbar's button of `window`, "9+" past nine; 0 takes it away.
/// `description` is read by screen readers.
void polyvibe_badge_set(void *window, int count, const wchar_t *description);

#ifdef __cplusplus
}
#endif
