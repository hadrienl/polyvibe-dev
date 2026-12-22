// The web view on Linux (#506): WebKitGTK 6.0, a library of the system. It is opened when the
// first page is wanted rather than linked: without it Polyvibe starts all the same, and says how
// to install it. GTK's widgets are passed as opaque pointers, GTK's types being SwiftCrossUI's
// module's to Swift.
#ifndef C_WEBKIT_GTK_H
#define C_WEBKIT_GTK_H

#include <stddef.h>

/// How a load failed.
enum {
  POLYVIBE_WEB_FAILURE_CANCELLED = 0,
  POLYVIBE_WEB_FAILURE_CANNOT_CONNECT = 1,
  POLYVIBE_WEB_FAILURE_OFFLINE = 2,
  POLYVIBE_WEB_FAILURE_INSECURE = 3,
  POLYVIBE_WEB_FAILURE_UNREACHABLE = 4,
  POLYVIBE_WEB_FAILURE_OTHER = 5,
};

/// What becomes of a navigation.
enum {
  POLYVIBE_WEB_ALLOW = 0,
  POLYVIBE_WEB_CANCEL = 1,
};

/// The keys held with a click or a key, GDK's bits read once.
enum {
  POLYVIBE_WEB_CONTROL = 1,
  POLYVIBE_WEB_SHIFT = 2,
  POLYVIBE_WEB_ALT = 4,
};

/// The world a script runs in.
enum {
  POLYVIBE_WEB_WORLD_PAGE = 0,
  POLYVIBE_WEB_WORLD_AGENT = 1,
  POLYVIBE_WEB_WORLD_APPLICATION = 2,
};

/// What a page says and asks, on the main thread. `context` is the page's, as given to
/// `polyvibe_web_page_new`. The strings are read during the call only.
typedef struct {
  void (*title)(void *context, const char *title);
  void (*address)(void *context, const char *uri);
  void (*loading)(void *context, int is_loading);
  void (*progress)(void *context, double progress);
  void (*history)(void *context, int can_go_back, int can_go_forward);
  void (*started)(void *context);
  void (*committed)(void *context, const char *uri);
  void (*finished)(void *context);
  void (*failed)(void *context, int kind, const char *uri, const char *reason);
  void (*crashed)(void *context);
  void (*answered)(void *context, int status);
  /// A line of the page's console, as JSON: `{"level":…,"text":…}`.
  void (*logged)(void *context, const char *json);
  /// The user pressed a button of the mouse in the page, numbered as below; a finger is the left.
  void (*pressed)(void *context, int modifiers, int button);
  void (*released)(void *context);
  /// The user typed `character`, 0 for a key that types none.
  void (*typed)(void *context, int modifiers, unsigned int character);
  void (*focused)(void *context, int is_focused);
  /// A key the application may want first; 1 keeps it from the page.
  int (*key)(void *context, unsigned int keyval, int modifiers);
  /// `button`: 1 left, 2 middle, 3 right, 0 none.
  int (*navigate)(
      void *context, const char *uri, int is_link, int button, int modifiers, int is_user_gesture);
  /// A window is opened: the page for it, made with this one as its opener, or NULL.
  void *(*open_window)(void *context, const char *uri, int is_link, int button, int modifiers);
  void (*closed)(void *context);
  /// Answered with `polyvibe_web_permission_answer`, which lets `request` go.
  void (*capture)(void *context, void *request, int audio, int video);
  /// A download starts: whether the user is to be asked about it. Read then, not once the server
  /// answered.
  int (*download_asks)(void *context);
  /// Answered with `polyvibe_web_download_answer`, which lets `download` go.
  void (*download)(void *context, void *download, const char *suggested_name, int asks);
} PolyvibeWebCallbacks;

/// Opens the library: 1 once it is there. `error` is why not, never freed.
int polyvibe_web_load(const char **error);

/// The cookies, storage and caches of a project, in folders of its own. Kept for the process.
void *polyvibe_web_session_new(const char *data_folder, const char *cache_folder);
/// Forgets what the session keeps, then calls `done`.
void polyvibe_web_session_clear(void *session, void *context, void (*done)(void *context));

/// A page, in `session`, or tied to `opener`, whose session it shares. `console` is the script
/// that hears the console, `agent` the agent's. `mock_devices` replaces the camera and microphone
/// with WebKit's made-up ones, for a test.
void *polyvibe_web_page_new(
    void *session, void *opener, const char *console, const char *agent, int mock_devices,
    const PolyvibeWebCallbacks *callbacks, void *context);
/// The page's widget, a `GtkWidget`.
void *polyvibe_web_page_widget(void *page);
void polyvibe_web_page_load(void *page, const char *uri);
void polyvibe_web_page_reload(void *page, int ignoring_cache);
void polyvibe_web_page_stop(void *page);
void polyvibe_web_page_back(void *page);
void polyvibe_web_page_forward(void *page);
int polyvibe_web_page_is_loading(void *page);
int polyvibe_web_page_is_on_screen(void *page);
/// The address, or NULL; read before the next call.
const char *polyvibe_web_page_uri(void *page);
/// Trusts the certificate that last failed for `host`; 0 when none did.
int polyvibe_web_page_trust(void *page, const char *host);
void polyvibe_web_page_focus(void *page);
/// Runs `script`, or, when `arguments` is not NULL, `script` as the body of an asynchronous
/// function whose one parameter, `vibeArguments`, is that text. `done` has the value as JSON
/// (NULL for `undefined`), or the error.
void polyvibe_web_page_run(
    void *page, const char *script, const char *arguments, int world, void *context,
    void (*done)(void *context, const char *json, const char *error));
/// A picture of what the page shows, in PNG; no bytes when it failed.
void polyvibe_web_page_capture(
    void *page, void *context, void (*done)(void *context, const void *bytes, size_t length));
/// The page goes: nothing is called for it any more.
void polyvibe_web_page_free(void *page);

void polyvibe_web_permission_answer(void *request, int is_allowed);
/// `path` is where the file goes, NULL refuses it.
void polyvibe_web_download_answer(void *download, const char *path);

/// Shows `page` in `holder`, a `GtkBox`, in place of the page there; NULL shows none.
void polyvibe_web_holder_show(void *holder, void *page);

#endif
