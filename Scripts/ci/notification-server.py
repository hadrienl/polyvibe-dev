"""A desktop's notifications, for the proof of Polyvibe's (#508): KDE's service or GNOME's, on the
session bus. Every call is written to a file, one JSON object a line; a line in `<file>.command`
answers as the user would: an action's name, `inhibit on|off` for KDE's Do Not Disturb, or `lock
on|off` for the session's lock, told as systemd does: the system bus is this one in the proof.

Usage: notification-server.py kde|gnome <file>
"""

import json
import os
import sys
import time

from gi.repository import Gio, GLib

KDE = """<node><interface name="org.freedesktop.Notifications">
<method name="GetCapabilities"><arg type="as" direction="out"/></method>
<method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/>
<arg type="s" direction="out"/><arg type="s" direction="out"/></method>
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/>
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/>
<arg type="u" direction="out"/></method>
<method name="CloseNotification"><arg type="u" direction="in"/></method>
<signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
<signal name="ActivationToken"><arg type="u"/><arg type="s"/></signal>
<signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
<property name="Inhibited" type="b" access="read"/>
</interface></node>"""
GNOME = """<node><interface name="org.gtk.Notifications">
<method name="AddNotification"><arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="a{sv}" direction="in"/></method>
<method name="RemoveNotification"><arg type="s" direction="in"/><arg type="s" direction="in"/>
</method></interface></node>"""

LOGIN = """<node><interface name="org.freedesktop.login1.Session">
<property name="LockedHint" type="b" access="read"/></interface></node>"""

desktop, path = sys.argv[1:]
is_kde = desktop == "kde"
name = "org.freedesktop.Notifications" if is_kde else "org.gtk.Notifications"
place = "/org/freedesktop/Notifications" if is_kde else "/org/gtk/Notifications"
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
inhibited = False
locked = False
shown = {}  # The answers offered, by their names: how each one is given back.


def write(**what):
    with open(path, "a", encoding="utf-8") as file:
        file.write(json.dumps(what, ensure_ascii=False) + "\n")


def startup_token():
    # The X server's clock, which a window manager compares: a click just now.
    return f"notification_TIME{int(time.monotonic() * 1000)}"


def answers_of_kde(identifier, actions):
    """GLib names a notification's actions "default", then "app.notification::('…', '…')"."""
    names = {}
    for action in actions[::2]:
        names["open" if action == "default" else action.split("'")[3]] = (identifier, action)
    return names


def called(_bus, _sender, _path, _interface, method, parameters, invocation):
    arguments = parameters.unpack()
    if method == "GetCapabilities":
        invocation.return_value(GLib.Variant("(as)", (["actions", "body", "body-markup"],)))
    elif method == "GetServerInformation":
        invocation.return_value(GLib.Variant("(ssss)", ("Plasma", "KDE", "6.0", "1.2")))
    elif method == "Notify":
        identifier = arguments[1] or len(shown) + 1
        shown["last"] = answers_of_kde(identifier, arguments[5])
        write(shown=arguments[3], body=arguments[4], actions=list(shown["last"]),
              labels=arguments[5][1::2])
        invocation.return_value(GLib.Variant("(u)", (identifier,)))
    elif method == "AddNotification":
        application, token, content = arguments
        answers = {"open": (application, content["default-action"], content["default-action-target"])}
        for button in content.get("buttons", []):
            answers[button["target"][1]] = (application, button["action"], button["target"])
        shown["last"] = answers
        write(shown=content["title"], body=content.get("body", ""), actions=list(answers),
              labels=[button["label"] for button in content.get("buttons", [])], token=token)
        invocation.return_value(None)
    else:
        write(removed=str(arguments[-1]))
        invocation.return_value(None)


def answer(action):
    given = shown["last"][action]
    if is_kde:
        for signal, value in (("ActivationToken", startup_token()), ("ActionInvoked", given[1])):
            bus.emit_signal(None, place, name, signal, GLib.Variant("(us)", (given[0], value)))
        return
    application, full_name, target = given
    data = {key: GLib.Variant("s", startup_token())
            for key in ("desktop-startup-id", "activation-token")}
    bus.call_sync(
        application, "/" + application.replace(".", "/").replace("-", "_"),
        "org.freedesktop.Application", "ActivateAction",
        GLib.Variant("(sava{sv})",
                     (full_name.removeprefix("app."), [GLib.Variant("(ss)", target)], data)),
        None, Gio.DBusCallFlags.NONE, 5000)


def command():
    global inhibited, locked
    try:
        with open(path + ".command", encoding="utf-8") as file:
            words = file.read().split()
        os.remove(path + ".command")
    except FileNotFoundError:
        return True
    if words[0] == "inhibit":
        inhibited = words[1] == "on"
    elif words[0] == "lock":
        locked = words[1] == "on"
    else:
        answer(words[0])
    write(did=" ".join(words))
    return True


def badge(_bus, _sender, _path, _interface, _signal, parameters):
    address, properties = parameters.unpack()
    write(badge=properties["count"], visible=properties["count-visible"], application=address)


node = Gio.DBusNodeInfo.new_for_xml(KDE if is_kde else GNOME)
bus.register_object(place, node.interfaces[0], called,
                    lambda *_: GLib.Variant("b", inhibited), None)
bus.register_object("/org/freedesktop/login1/session/auto",
                    Gio.DBusNodeInfo.new_for_xml(LOGIN).interfaces[0], None,
                    lambda *_: GLib.Variant("b", locked), None)
Gio.bus_own_name_on_connection(bus, "org.freedesktop.login1", Gio.BusNameOwnerFlags.NONE, None, None)
bus.signal_subscribe(None, "com.canonical.Unity.LauncherEntry", "Update", None, None,
                     Gio.DBusSignalFlags.NONE, badge)
Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.NONE,
                               lambda *_: write(ready=desktop), None)
GLib.timeout_add(100, command)
GLib.MainLoop().run()
