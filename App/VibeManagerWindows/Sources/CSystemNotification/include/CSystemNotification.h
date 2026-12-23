#pragma once
#include <wchar.h>

/// Shows a notification of Windows for a while, from the process's own icon (#511): the balloon of
/// `Shell_NotifyIcon`, which Windows 10 and 11 show as a notification, and which needs neither a
/// package nor a shortcut in the Start menu. Clicked, it brings the application's window forward.
/// Called on the window's thread, whose messages it needs.
void polyvibe_notify(const wchar_t *title, const wchar_t *text);
