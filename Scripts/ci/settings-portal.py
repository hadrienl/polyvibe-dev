#!/usr/bin/python3
"""A deterministic Settings portal on the isolated CI session bus, not a GNOME/KDE claim."""
import pathlib
import sys
from gi.repository import Gio, GLib

path = pathlib.Path(sys.argv[1])
interface = 'org.freedesktop.portal.Settings'
object_path = '/org/freedesktop/portal/desktop'
xml = '''<node><interface name="org.freedesktop.portal.Settings">
<method name="Read"><arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="v" direction="out"/></method>
<signal name="SettingChanged"><arg type="s"/><arg type="s"/><arg type="v"/></signal>
</interface></node>'''
connection = Gio.bus_get_sync(Gio.BusType.SESSION, None)
info = Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]
mode = 2

def call(conn, sender, obj, iface, method, parameters, invocation):
    if parameters.unpack() != ('org.freedesktop.appearance', 'color-scheme'):
        invocation.return_dbus_error('org.freedesktop.portal.Error.NotFound', 'Unknown key')
        return
    invocation.return_value(GLib.Variant('(v)', (GLib.Variant('v', GLib.Variant('u', mode)),)))

connection.register_object(object_path, info, call, None, None)
Gio.bus_own_name_on_connection(connection, 'org.freedesktop.portal.Desktop', Gio.BusNameOwnerFlags.NONE, None, None)

def poll():
    global mode
    next_mode = 1 if path.read_text().strip() == 'dark' else 2
    if next_mode != mode:
        mode = next_mode
        connection.emit_signal(None, object_path, interface, 'SettingChanged', GLib.Variant(
            '(ssv)', ('org.freedesktop.appearance', 'color-scheme', GLib.Variant('u', mode))))
    return True

GLib.timeout_add(100, poll)
GLib.MainLoop().run()
