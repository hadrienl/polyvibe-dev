#include "CNotificationsGtk.h"
#include <gtk/gtk.h>
#include <string.h>

static polyvibe_notification_answer answered;
static GtkWindow *main_window;
static char *click;

// What lets the window come forward, given just before the answer by KDE's service among others.
// GLib drops it, up to 2.86 at least: Ubuntu 24.04 has 2.80.
static void click_given(GDBusConnection *bus, const char *sender, const char *path,
                        const char *interface, const char *signal, GVariant *parameters,
                        gpointer data) {
  (void)bus, (void)sender, (void)path, (void)interface, (void)signal, (void)data;
  if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(us)"))) return;
  g_free(click);
  g_variant_get(parameters, "(us)", NULL, &click);
}

static void activated(GSimpleAction *action, GVariant *parameter, gpointer data) {
  (void)action;
  (void)data;
  const char *token = NULL, *name = NULL;
  g_variant_get(parameter, "(&s&s)", &token, &name);
  if (click && main_window) gtk_window_set_startup_id(main_window, click);
  g_clear_pointer(&click, g_free);
  answered(token, name);
}

void polyvibe_notifications_start(void *window, polyvibe_notification_answer answer) {
  GApplication *application = g_application_get_default();
  if (answered || !application) return;
  answered = answer;
  g_set_weak_pointer(&main_window, GTK_WINDOW(window));
  GDBusConnection *bus = g_application_get_dbus_connection(application);
  if (bus) {
    g_dbus_connection_signal_subscribe(bus, "org.freedesktop.Notifications",
                                       "org.freedesktop.Notifications", "ActivationToken",
                                       "/org/freedesktop/Notifications", NULL,
                                       G_DBUS_SIGNAL_FLAGS_NONE, click_given, NULL, NULL);
  }
  GSimpleAction *action = g_simple_action_new("notification", G_VARIANT_TYPE("(ss)"));
  g_signal_connect(action, "activate", G_CALLBACK(activated), NULL);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(action));
  g_object_unref(action);
}

static GVariant *call(GDBusConnection *bus, const char *name, const char *path,
                      const char *interface, const char *method, GVariant *parameters,
                      const char *type) {
  return g_dbus_connection_call_sync(bus, name, path, interface, method, parameters,
                                     G_VARIANT_TYPE(type), G_DBUS_CALL_FLAGS_NONE, 2000, NULL,
                                     NULL);
}

int polyvibe_notifications_read_markup(void) {
  GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
  if (!bus) return TRUE;
  // GLib gives GNOME's service the notification when it is there, and the common one otherwise.
  GVariant *reply =
      call(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
           "NameHasOwner", g_variant_new("(s)", "org.gtk.Notifications"), "(b)");
  gboolean is_gnome = FALSE;
  if (reply) {
    g_variant_get(reply, "(b)", &is_gnome);
    g_variant_unref(reply);
  }
  gboolean reads = !is_gnome;
  if (!is_gnome) {
    reply = call(bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                 "org.freedesktop.Notifications", "GetCapabilities", NULL, "(as)");
    if (reply) {
      const char **names = NULL;
      g_variant_get(reply, "(^a&s)", &names);
      reads = g_strv_contains(names, "body-markup");
      g_free(names);
      g_variant_unref(reply);
    }
  }
  g_object_unref(bus);
  return reads;
}

void polyvibe_notification_show(const char *token, const char *title, const char *body,
                                const char *const *actions, const char *const *labels, int count) {
  GApplication *application = g_application_get_default();
  if (!application) return;
  GNotification *notification = g_notification_new(title);
  if (*body) g_notification_set_body(notification, body);
  g_notification_set_default_action_and_target(notification, "app.notification", "(ss)", token,
                                               "open");
  for (int index = 0; index < count; index++) {
    g_notification_add_button_with_target(notification, labels[index], "app.notification", "(ss)",
                                          token, actions[index]);
  }
  g_application_send_notification(application, token, notification);
  g_object_unref(notification);
}

void polyvibe_notification_withdraw(const char *token) {
  GApplication *application = g_application_get_default();
  if (application) g_application_withdraw_notification(application, token);
}

// The settings of `name`, whose keys are checked: reading one that is not there ends the process.
static GSettings *settings_of(const char *name, const char *path, const char *key) {
  GSettingsSchemaSource *source = g_settings_schema_source_get_default();
  GSettingsSchema *schema = source ? g_settings_schema_source_lookup(source, name, TRUE) : NULL;
  GSettings *settings = NULL;
  if (schema && g_settings_schema_has_key(schema, key)) {
    settings = path ? g_settings_new_with_path(name, path) : g_settings_new(name);
  }
  if (schema) g_settings_schema_unref(schema);
  return settings;
}

static int setting(const char *name, const char *path, const char *key) {
  GSettings *settings = settings_of(name, path, key);
  if (!settings) return -1;
  const int value = g_settings_get_boolean(settings, key);
  g_object_unref(settings);
  return value;
}

// GNOME's settings of one application, under its identifier in small letters, dashes between them.
static int application_setting(const char *key) {
  GApplication *application = g_application_get_default();
  const char *identifier = application ? g_application_get_application_id(application) : NULL;
  if (!identifier) return -1;
  char *name = g_ascii_strdown(identifier, -1);
  g_strcanon(name, "abcdefghijklmnopqrstuvwxyz0123456789-", '-');
  char *path = g_strdup_printf("/org/gnome/desktop/notifications/application/%s/", name);
  const int value = setting("org.gnome.desktop.notifications.application", path, key);
  g_free(path);
  g_free(name);
  return value;
}

static gboolean is_kde(void) {
  const char *desktop = g_getenv("XDG_CURRENT_DESKTOP");
  return desktop && strstr(desktop, "KDE");
}

int polyvibe_notifications_allowed(void) {
  return is_kde() ? -1 : application_setting("enable");
}

static gboolean is_inhibited(void) {
  GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
  if (!bus) return FALSE;
  GVariant *reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
      "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", "org.freedesktop.Notifications", "Inhibited"), G_VARIANT_TYPE("(v)"),
      G_DBUS_CALL_FLAGS_NO_AUTO_START, 2000, NULL, NULL);
  g_object_unref(bus);
  if (!reply) return FALSE;
  GVariant *value = NULL;
  g_variant_get(reply, "(v)", &value);
  const gboolean inhibited =
      g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(value);
  g_variant_unref(value);
  g_variant_unref(reply);
  return inhibited;
}

int polyvibe_notifications_quiet(void) {
  if (is_kde()) return is_inhibited();
  return setting("org.gnome.desktop.notifications", NULL, "show-banners") == 0 ||
         application_setting("enable-sound-alerts") == 0;
}

int polyvibe_session_locked(void) {
  GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, NULL);
  if (!bus) return FALSE;
  GVariant *reply = call(bus, "org.freedesktop.login1", "/org/freedesktop/login1/session/auto",
                         "org.freedesktop.DBus.Properties", "Get",
                         g_variant_new("(ss)", "org.freedesktop.login1.Session", "LockedHint"),
                         "(v)");
  g_object_unref(bus);
  if (!reply) return FALSE;
  GVariant *value = NULL;
  g_variant_get(reply, "(v)", &value);
  const gboolean locked =
      g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(value);
  g_variant_unref(value);
  g_variant_unref(reply);
  return locked;
}

void polyvibe_notifications_flush(void) {
  GApplication *application = g_application_get_default();
  GDBusConnection *bus = application ? g_application_get_dbus_connection(application) : NULL;
  if (bus) g_dbus_connection_flush_sync(bus, NULL, NULL);
}

void polyvibe_badge_set(int count) {
  GApplication *application = g_application_get_default();
  GDBusConnection *bus = application ? g_application_get_dbus_connection(application) : NULL;
  if (!bus) return;
  char *address =
      g_strdup_printf("application://%s.desktop", g_application_get_application_id(application));
  GVariantBuilder properties;
  g_variant_builder_init(&properties, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&properties, "{sv}", "count", g_variant_new_int64(count));
  g_variant_builder_add(&properties, "{sv}", "count-visible", g_variant_new_boolean(count > 0));
  g_dbus_connection_emit_signal(bus, NULL, "/com/hadrienl/VibeManager/LauncherEntry",
                                "com.canonical.Unity.LauncherEntry", "Update",
                                g_variant_new("(sa{sv})", address, &properties), NULL);
  g_free(address);
}
