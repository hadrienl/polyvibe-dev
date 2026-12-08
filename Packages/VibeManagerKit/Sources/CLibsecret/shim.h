// libsecret, the Secret Service's client on Linux (#488): GNOME Keyring, KWallet, KeePassXC.
// Declared on Linux alone, with the flags `pkg-config libsecret-1` gives.
//
// libsecret's convenience functions take their attributes as C variadic arguments, which Swift
// cannot call: these wrappers name them once.
#ifndef VIBE_CLIBSECRET_SHIM_H
#define VIBE_CLIBSECRET_SHIM_H

#include <libsecret/secret.h>

// Polyvibe's items: the service and the account of the Mac's keychain items, as attributes.
static inline const SecretSchema *vibe_secret_schema(void) {
  static const SecretSchema schema = {
      "com.hadrienl.VibeManager",
      SECRET_SCHEMA_NONE,
      {
          {"service", SECRET_SCHEMA_ATTRIBUTE_STRING},
          {"account", SECRET_SCHEMA_ATTRIBUTE_STRING},
          {NULL, 0},
      },
  };
  return &schema;
}

// Whether a Secret Service answers on the session bus, a session opened with it.
static inline gboolean vibe_secret_service_answers(void) {
  GError *error = NULL;
  SecretService *service = secret_service_get_sync(SECRET_SERVICE_OPEN_SESSION, NULL, &error);
  if (error != NULL) {
    g_error_free(error);
  }
  if (service == NULL) {
    return FALSE;
  }
  g_object_unref(service);
  return TRUE;
}

// Into the default collection — the login keyring, unlocked with the session — replacing the item
// of the same service and account.
static inline gboolean vibe_secret_store(
    const char *service, const char *account, const char *label, const char *secret,
    GError **error) {
  return secret_password_store_sync(
      vibe_secret_schema(), SECRET_COLLECTION_DEFAULT, label, secret, NULL, error, "service",
      service, "account", account, NULL);
}

// The secret, to be freed with `secret_password_free`, which wipes it; NULL when there is none.
static inline gchar *vibe_secret_lookup(const char *service, const char *account, GError **error) {
  return secret_password_lookup_sync(
      vibe_secret_schema(), NULL, error, "service", service, "account", account, NULL);
}

static inline gboolean vibe_secret_clear(const char *service, const char *account, GError **error) {
  return secret_password_clear_sync(
      vibe_secret_schema(), NULL, error, "service", service, "account", account, NULL);
}

#endif
