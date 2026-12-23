#include "CWebKitGtk.h"

#include <dlfcn.h>
#include <gtk/gtk.h>
#include <string.h>

// The functions of WebKitGTK 6.0 and JavaScriptCore used here, declared as their headers declare
// them, and found in the library when it opens. `-DPOLYVIBE_CHECK_WEBKIT_HEADERS` compiles this
// file against the real headers, which CI does (interface-proof.yml): a prototype that differs
// fails there rather than on a person's machine.
#ifdef POLYVIBE_CHECK_WEBKIT_HEADERS
#include <webkit/webkit.h>
#else
typedef struct _WebKitWebView WebKitWebView;
typedef struct _WebKitSettings WebKitSettings;
typedef struct _WebKitNetworkSession WebKitNetworkSession;
typedef struct _WebKitCookieManager WebKitCookieManager;
typedef struct _WebKitWebsiteDataManager WebKitWebsiteDataManager;
typedef struct _WebKitUserContentManager WebKitUserContentManager;
typedef struct _WebKitUserScript WebKitUserScript;
typedef struct _WebKitPolicyDecision WebKitPolicyDecision;
typedef struct _WebKitNavigationPolicyDecision WebKitNavigationPolicyDecision;
typedef struct _WebKitResponsePolicyDecision WebKitResponsePolicyDecision;
typedef struct _WebKitNavigationAction WebKitNavigationAction;
typedef struct _WebKitURIRequest WebKitURIRequest;
typedef struct _WebKitURIResponse WebKitURIResponse;
typedef struct _WebKitPermissionRequest WebKitPermissionRequest;
typedef struct _WebKitUserMediaPermissionRequest WebKitUserMediaPermissionRequest;
typedef struct _WebKitDownload WebKitDownload;
typedef struct _WebKitScriptDialog WebKitScriptDialog;
typedef struct _WebKitBackForwardList WebKitBackForwardList;
typedef struct _JSCValue JSCValue;
typedef enum { WEBKIT_LOAD_STARTED, WEBKIT_LOAD_REDIRECTED, WEBKIT_LOAD_COMMITTED,
               WEBKIT_LOAD_FINISHED } WebKitLoadEvent;
typedef enum { WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION,
               WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION,
               WEBKIT_POLICY_DECISION_TYPE_RESPONSE } WebKitPolicyDecisionType;
typedef enum { WEBKIT_NAVIGATION_TYPE_LINK_CLICKED } WebKitNavigationType;
typedef enum { WEBKIT_SCRIPT_DIALOG_ALERT, WEBKIT_SCRIPT_DIALOG_CONFIRM,
               WEBKIT_SCRIPT_DIALOG_PROMPT,
               WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM } WebKitScriptDialogType;
typedef enum { WEBKIT_COOKIE_PERSISTENT_STORAGE_TEXT,
               WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE } WebKitCookiePersistentStorage;
typedef enum { WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES } WebKitUserContentInjectedFrames;
typedef enum { WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START } WebKitUserScriptInjectionTime;
typedef enum { WEBKIT_SNAPSHOT_REGION_VISIBLE } WebKitSnapshotRegion;
typedef enum { WEBKIT_SNAPSHOT_OPTIONS_NONE } WebKitSnapshotOptions;
typedef enum { WEBKIT_WEB_PROCESS_CRASHED } WebKitWebProcessTerminationReason;
typedef guint WebKitWebsiteDataTypes;
#endif

// Every kind of data known to date, one bit each; a library that lacks the last ones ignores them.
#define EVERY_DATA ((WebKitWebsiteDataTypes)((1 << 13) - 1))
// Codes of `WebKitPolicyError` and `WebKitNetworkError`.
#define POLICY_INTERRUPTED 102
#define NETWORK_CANCELLED 302

#define WEBKIT_FUNCTIONS(F)                                                                        \
  F(GType, webkit_web_view_get_type, (void))                                                       \
  F(GType, webkit_user_media_permission_request_get_type, (void))                                  \
  F(void, webkit_web_view_load_uri, (WebKitWebView *, const gchar *))                              \
  F(void, webkit_web_view_reload, (WebKitWebView *))                                               \
  F(void, webkit_web_view_reload_bypass_cache, (WebKitWebView *))                                  \
  F(void, webkit_web_view_stop_loading, (WebKitWebView *))                                         \
  F(void, webkit_web_view_go_back, (WebKitWebView *))                                              \
  F(void, webkit_web_view_go_forward, (WebKitWebView *))                                           \
  F(gboolean, webkit_web_view_can_go_back, (WebKitWebView *))                                      \
  F(gboolean, webkit_web_view_can_go_forward, (WebKitWebView *))                                   \
  F(gboolean, webkit_web_view_is_loading, (WebKitWebView *))                                       \
  F(const gchar *, webkit_web_view_get_uri, (WebKitWebView *))                                     \
  F(const gchar *, webkit_web_view_get_title, (WebKitWebView *))                                   \
  F(gdouble, webkit_web_view_get_estimated_load_progress, (WebKitWebView *))                       \
  F(WebKitBackForwardList *, webkit_web_view_get_back_forward_list, (WebKitWebView *))             \
  F(WebKitNetworkSession *, webkit_web_view_get_network_session, (WebKitWebView *))                \
  F(void, webkit_web_view_evaluate_javascript,                                                     \
    (WebKitWebView *, const char *, gssize, const char *, const char *, GCancellable *,            \
     GAsyncReadyCallback, gpointer))                                                               \
  F(JSCValue *, webkit_web_view_evaluate_javascript_finish,                                        \
    (WebKitWebView *, GAsyncResult *, GError **))                                                  \
  F(void, webkit_web_view_call_async_javascript_function,                                          \
    (WebKitWebView *, const char *, gssize, GVariant *, const char *, const char *,                \
     GCancellable *, GAsyncReadyCallback, gpointer))                                               \
  F(JSCValue *, webkit_web_view_call_async_javascript_function_finish,                             \
    (WebKitWebView *, GAsyncResult *, GError **))                                                  \
  F(void, webkit_web_view_get_snapshot,                                                            \
    (WebKitWebView *, WebKitSnapshotRegion, WebKitSnapshotOptions, GCancellable *,                 \
     GAsyncReadyCallback, gpointer))                                                               \
  F(GdkTexture *, webkit_web_view_get_snapshot_finish,                                             \
    (WebKitWebView *, GAsyncResult *, GError **))                                                  \
  F(WebKitSettings *, webkit_settings_new, (void))                                                 \
  F(WebKitNetworkSession *, webkit_network_session_new, (const char *, const char *))              \
  F(WebKitCookieManager *, webkit_network_session_get_cookie_manager, (WebKitNetworkSession *))    \
  F(WebKitWebsiteDataManager *, webkit_network_session_get_website_data_manager,                   \
    (WebKitNetworkSession *))                                                                      \
  F(void, webkit_network_session_allow_tls_certificate_for_host,                                   \
    (WebKitNetworkSession *, GTlsCertificate *, const char *))                                     \
  F(void, webkit_cookie_manager_set_persistent_storage,                                            \
    (WebKitCookieManager *, const gchar *, WebKitCookiePersistentStorage))                         \
  F(void, webkit_website_data_manager_clear,                                                       \
    (WebKitWebsiteDataManager *, WebKitWebsiteDataTypes, GTimeSpan, GCancellable *,                \
     GAsyncReadyCallback, gpointer))                                                               \
  F(gboolean, webkit_website_data_manager_clear_finish,                                            \
    (WebKitWebsiteDataManager *, GAsyncResult *, GError **))                                       \
  F(WebKitUserContentManager *, webkit_user_content_manager_new, (void))                           \
  F(void, webkit_user_content_manager_add_script,                                                  \
    (WebKitUserContentManager *, WebKitUserScript *))                                              \
  F(gboolean, webkit_user_content_manager_register_script_message_handler,                         \
    (WebKitUserContentManager *, const char *, const char *))                                      \
  F(WebKitUserScript *, webkit_user_script_new,                                                    \
    (const gchar *, WebKitUserContentInjectedFrames, WebKitUserScriptInjectionTime,                \
     const gchar *const *, const gchar *const *))                                                  \
  F(WebKitUserScript *, webkit_user_script_new_for_world,                                          \
    (const gchar *, WebKitUserContentInjectedFrames, WebKitUserScriptInjectionTime, const gchar *, \
     const gchar *const *, const gchar *const *))                                                  \
  F(void, webkit_user_script_unref, (WebKitUserScript *))                                          \
  F(void, webkit_policy_decision_use, (WebKitPolicyDecision *))                                    \
  F(void, webkit_policy_decision_ignore, (WebKitPolicyDecision *))                                 \
  F(void, webkit_policy_decision_download, (WebKitPolicyDecision *))                               \
  F(WebKitNavigationAction *, webkit_navigation_policy_decision_get_navigation_action,             \
    (WebKitNavigationPolicyDecision *))                                                            \
  F(gboolean, webkit_response_policy_decision_is_mime_type_supported,                              \
    (WebKitResponsePolicyDecision *))                                                              \
  F(gboolean, webkit_response_policy_decision_is_main_frame_main_resource,                         \
    (WebKitResponsePolicyDecision *))                                                              \
  F(WebKitURIResponse *, webkit_response_policy_decision_get_response,                             \
    (WebKitResponsePolicyDecision *))                                                              \
  F(guint, webkit_uri_response_get_status_code, (WebKitURIResponse *))                             \
  F(WebKitNavigationType, webkit_navigation_action_get_navigation_type, (WebKitNavigationAction *)) \
  F(unsigned, webkit_navigation_action_get_mouse_button, (WebKitNavigationAction *))               \
  F(unsigned, webkit_navigation_action_get_modifiers, (WebKitNavigationAction *))                  \
  F(gboolean, webkit_navigation_action_is_user_gesture, (WebKitNavigationAction *))                \
  F(WebKitURIRequest *, webkit_navigation_action_get_request, (WebKitNavigationAction *))          \
  F(const gchar *, webkit_uri_request_get_uri, (WebKitURIRequest *))                               \
  F(void, webkit_permission_request_allow, (WebKitPermissionRequest *))                            \
  F(void, webkit_permission_request_deny, (WebKitPermissionRequest *))                             \
  F(gboolean, webkit_user_media_permission_is_for_audio_device,                                    \
    (WebKitUserMediaPermissionRequest *))                                                          \
  F(gboolean, webkit_user_media_permission_is_for_video_device,                                    \
    (WebKitUserMediaPermissionRequest *))                                                          \
  F(gboolean, webkit_user_media_permission_is_for_display_device,                                  \
    (WebKitUserMediaPermissionRequest *))                                                          \
  F(WebKitScriptDialogType, webkit_script_dialog_get_dialog_type, (WebKitScriptDialog *))          \
  F(void, webkit_script_dialog_confirm_set_confirmed, (WebKitScriptDialog *, gboolean))            \
  F(WebKitWebView *, webkit_download_get_web_view, (WebKitDownload *))                             \
  F(void, webkit_download_set_destination, (WebKitDownload *, const gchar *))                      \
  F(void, webkit_download_cancel, (WebKitDownload *))                                              \
  F(GQuark, webkit_network_error_quark, (void))                                                    \
  F(GQuark, webkit_policy_error_quark, (void))                                                     \
  F(char *, jsc_value_to_json, (JSCValue *, guint))

#ifdef POLYVIBE_CHECK_WEBKIT_HEADERS
// The same function, declared twice: the compiler refuses two prototypes that differ.
#define CHECK(result, name, parameters)                                                            \
  G_STATIC_ASSERT(__builtin_types_compatible_p(result(*) parameters, __typeof__(&name)));
WEBKIT_FUNCTIONS(CHECK)
#undef CHECK
// And the values written above.
G_STATIC_ASSERT(WEBKIT_LOAD_STARTED == 0 && WEBKIT_LOAD_REDIRECTED == 1);
G_STATIC_ASSERT(WEBKIT_LOAD_COMMITTED == 2 && WEBKIT_LOAD_FINISHED == 3);
G_STATIC_ASSERT(WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION == 0);
G_STATIC_ASSERT(WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION == 1);
G_STATIC_ASSERT(WEBKIT_POLICY_DECISION_TYPE_RESPONSE == 2);
G_STATIC_ASSERT(WEBKIT_NAVIGATION_TYPE_LINK_CLICKED == 0);
G_STATIC_ASSERT(WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM == 3);
G_STATIC_ASSERT(WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE == 1);
G_STATIC_ASSERT(WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES == 0);
G_STATIC_ASSERT(WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START == 0);
G_STATIC_ASSERT(WEBKIT_SNAPSHOT_REGION_VISIBLE == 0 && WEBKIT_SNAPSHOT_OPTIONS_NONE == 0);
G_STATIC_ASSERT((WEBKIT_WEBSITE_DATA_ALL & ~EVERY_DATA) == 0);
G_STATIC_ASSERT(WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE == POLICY_INTERRUPTED);
G_STATIC_ASSERT(WEBKIT_NETWORK_ERROR_CANCELLED == NETWORK_CANCELLED);
#endif

static struct {
#define MEMBER(result, name, parameters) result(*name) parameters;
  WEBKIT_FUNCTIONS(MEMBER)
#undef MEMBER
} webkit;

static const char *AGENT_WORLD = "vibe-agent";
static const char *APPLICATION_WORLD = "vibe-application";
static const char *PAGE_KEY = "polyvibe-page";
static const char *ASKS_KEY = "polyvibe-asks";

int polyvibe_web_load(const char **error) {
  static int loaded = 0;
  static char *reason = NULL;
  if (loaded) return 1;
  g_clear_pointer(&reason, g_free);
  void *library = dlopen("libwebkitgtk-6.0.so.4", RTLD_NOW | RTLD_GLOBAL);
  if (!library) {
    reason = g_strdup(dlerror());
    if (error) *error = reason;
    return 0;
  }
#define FIND(result, name, parameters)                                                             \
  webkit.name = (result(*) parameters)dlsym(library, #name);                                       \
  if (!webkit.name) {                                                                              \
    reason = g_strdup("WebKitGTK is too old: " #name " is missing.");                              \
    if (error) *error = reason;                                                                    \
    return 0;                                                                                      \
  }
  WEBKIT_FUNCTIONS(FIND)
#undef FIND
  loaded = 1;
  return 1;
}

typedef struct {
  WebKitWebView *view;
  PolyvibeWebCallbacks callbacks;
  void *context;
  // The certificate that last failed, and its host.
  GTlsCertificate *certificate;
  char *certificate_host;
  // A load that failed still ends: it did not finish.
  gboolean failed;
  gboolean closed;
} Page;

static int modifiers_of(GdkModifierType state) {
  return ((state & GDK_CONTROL_MASK) ? POLYVIBE_WEB_CONTROL : 0) |
         ((state & GDK_SHIFT_MASK) ? POLYVIBE_WEB_SHIFT : 0) |
         ((state & GDK_ALT_MASK) ? POLYVIBE_WEB_ALT : 0);
}

// MARK: - Downloads

static gboolean decide_destination(WebKitDownload *download, const char *name, gpointer data) {
  WebKitWebView *view = webkit.webkit_download_get_web_view(download);
  Page *page = view ? g_object_get_data(G_OBJECT(view), PAGE_KEY) : NULL;
  if (!page || page->closed) {
    webkit.webkit_download_cancel(download);
    return TRUE;
  }
  // Answered later: the download waits for its destination.
  page->callbacks.download(
      page->context, g_object_ref(download), name,
      GPOINTER_TO_INT(g_object_get_data(G_OBJECT(download), ASKS_KEY)));
  return TRUE;
}

static void download_started(WebKitNetworkSession *session, WebKitDownload *download, gpointer d) {
  WebKitWebView *view = webkit.webkit_download_get_web_view(download);
  Page *page = view ? g_object_get_data(G_OBJECT(view), PAGE_KEY) : NULL;
  int asks = page && !page->closed ? page->callbacks.download_asks(page->context) : 1;
  g_object_set_data(G_OBJECT(download), ASKS_KEY, GINT_TO_POINTER(asks));
  g_signal_connect(download, "decide-destination", G_CALLBACK(decide_destination), NULL);
}

void polyvibe_web_download_answer(void *download, const char *path) {
  if (path) {
    webkit.webkit_download_set_destination(download, path);
  } else {
    webkit.webkit_download_cancel(download);
  }
  g_object_unref(download);
}

// MARK: - Sessions

void *polyvibe_web_session_new(const char *data_folder, const char *cache_folder) {
  WebKitNetworkSession *session = webkit.webkit_network_session_new(data_folder, cache_folder);
  char *cookies = g_build_filename(data_folder, "cookies.sqlite", NULL);
  webkit.webkit_cookie_manager_set_persistent_storage(
      webkit.webkit_network_session_get_cookie_manager(session), cookies,
      WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
  g_free(cookies);
  g_signal_connect(session, "download-started", G_CALLBACK(download_started), NULL);
  return session;
}

typedef struct {
  void *context;
  void (*done)(void *);
} Clearing;

static void cleared(GObject *source, GAsyncResult *result, gpointer data) {
  Clearing *clearing = data;
  webkit.webkit_website_data_manager_clear_finish(
      (WebKitWebsiteDataManager *)source, result, NULL);
  clearing->done(clearing->context);
  g_free(clearing);
}

void polyvibe_web_session_clear(void *session, void *context, void (*done)(void *)) {
  Clearing *clearing = g_new0(Clearing, 1);
  clearing->context = context;
  clearing->done = done;
  webkit.webkit_website_data_manager_clear(
      webkit.webkit_network_session_get_website_data_manager(session), EVERY_DATA, 0,
      NULL, cleared, clearing);
}

// MARK: - What a page says

static void title_changed(GObject *view, GParamSpec *spec, Page *page) {
  page->callbacks.title(page->context, webkit.webkit_web_view_get_title(page->view));
}

static void uri_changed(GObject *view, GParamSpec *spec, Page *page) {
  page->callbacks.address(page->context, webkit.webkit_web_view_get_uri(page->view));
}

static void loading_changed(GObject *view, GParamSpec *spec, Page *page) {
  page->callbacks.loading(page->context, webkit.webkit_web_view_is_loading(page->view));
}

static void progress_changed(GObject *view, GParamSpec *spec, Page *page) {
  page->callbacks.progress(
      page->context, webkit.webkit_web_view_get_estimated_load_progress(page->view));
}

static void history_changed(Page *page) {
  page->callbacks.history(
      page->context, webkit.webkit_web_view_can_go_back(page->view),
      webkit.webkit_web_view_can_go_forward(page->view));
}

static void list_changed(gpointer list, gpointer added, gpointer removed, Page *page) {
  history_changed(page);
}

static void load_changed(WebKitWebView *view, WebKitLoadEvent event, Page *page) {
  switch (event) {
  case WEBKIT_LOAD_STARTED:
    page->failed = FALSE;
    page->callbacks.started(page->context);
    break;
  case WEBKIT_LOAD_COMMITTED:
    page->callbacks.committed(page->context, webkit.webkit_web_view_get_uri(view));
    history_changed(page);
    break;
  case WEBKIT_LOAD_FINISHED:
    if (!page->failed) page->callbacks.finished(page->context);
    break;
  default:
    break;
  }
}

static int failure_kind(const GError *error) {
  if (error->domain == webkit.webkit_policy_error_quark()) {
    // Turned into a download, or stopped by the policy.
    return error->code == POLICY_INTERRUPTED ? POLYVIBE_WEB_FAILURE_CANCELLED : POLYVIBE_WEB_FAILURE_OTHER;
  }
  if (error->domain == webkit.webkit_network_error_quark()) {
    return error->code == NETWORK_CANCELLED ? POLYVIBE_WEB_FAILURE_CANCELLED : POLYVIBE_WEB_FAILURE_OTHER;
  }
  if (error->domain == G_RESOLVER_ERROR) {
    return g_network_monitor_get_network_available(g_network_monitor_get_default())
               ? POLYVIBE_WEB_FAILURE_UNREACHABLE
               : POLYVIBE_WEB_FAILURE_OFFLINE;
  }
  if (error->domain == G_TLS_ERROR) return POLYVIBE_WEB_FAILURE_INSECURE;
  if (error->domain == G_IO_ERROR) {
    switch (error->code) {
    case G_IO_ERROR_CANCELLED:
      return POLYVIBE_WEB_FAILURE_CANCELLED;
    case G_IO_ERROR_CONNECTION_REFUSED:
      return POLYVIBE_WEB_FAILURE_CANNOT_CONNECT;
    case G_IO_ERROR_NETWORK_UNREACHABLE:
      return POLYVIBE_WEB_FAILURE_OFFLINE;
    case G_IO_ERROR_HOST_UNREACHABLE:
    case G_IO_ERROR_HOST_NOT_FOUND:
    case G_IO_ERROR_TIMED_OUT:
    case G_IO_ERROR_CONNECTION_CLOSED:
      return POLYVIBE_WEB_FAILURE_UNREACHABLE;
    default:
      return POLYVIBE_WEB_FAILURE_OTHER;
    }
  }
  return POLYVIBE_WEB_FAILURE_OTHER;
}

static gboolean load_failed(
    WebKitWebView *view, WebKitLoadEvent event, const char *uri, GError *error, Page *page) {
  page->failed = TRUE;
  page->callbacks.failed(page->context, failure_kind(error), uri, error->message);
  // Handled: Polyvibe says it in the panel, not WebKit in a page of its own.
  return TRUE;
}

static gboolean load_failed_with_tls_errors(
    WebKitWebView *view, const char *uri, GTlsCertificate *certificate, GTlsCertificateFlags flags,
    Page *page) {
  page->failed = TRUE;
  g_set_object(&page->certificate, certificate);
  g_clear_pointer(&page->certificate_host, g_free);
  GUri *parsed = g_uri_parse(uri, G_URI_FLAGS_NONE, NULL);
  if (parsed) {
    page->certificate_host = g_strdup(g_uri_get_host(parsed));
    g_uri_unref(parsed);
  }
  page->callbacks.failed(page->context, POLYVIBE_WEB_FAILURE_INSECURE, uri, "");
  return TRUE;
}

static void process_terminated(
    WebKitWebView *view, WebKitWebProcessTerminationReason reason, Page *page) {
  page->callbacks.crashed(page->context);
}

static void console_message(WebKitUserContentManager *manager, JSCValue *value, Page *page) {
  char *json = webkit.jsc_value_to_json(value, 0);
  if (json) page->callbacks.logged(page->context, json);
  g_free(json);
}

// MARK: - What a page asks

static gboolean decide_policy(
    WebKitWebView *view, WebKitPolicyDecision *decision, WebKitPolicyDecisionType type,
    Page *page) {
  if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
    WebKitResponsePolicyDecision *response = (WebKitResponsePolicyDecision *)decision;
    if (webkit.webkit_response_policy_decision_is_main_frame_main_resource(response)) {
      page->callbacks.answered(
          page->context, webkit.webkit_uri_response_get_status_code(
                             webkit.webkit_response_policy_decision_get_response(response)));
    }
    if (webkit.webkit_response_policy_decision_is_mime_type_supported(response)) return FALSE;
    webkit.webkit_policy_decision_download(decision);
    return TRUE;
  }
  // A new window is decided when it is asked for (`create`).
  if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) return FALSE;
  WebKitNavigationAction *action = webkit.webkit_navigation_policy_decision_get_navigation_action(
      (WebKitNavigationPolicyDecision *)decision);
  const char *uri =
      webkit.webkit_uri_request_get_uri(webkit.webkit_navigation_action_get_request(action));
  int answer = page->callbacks.navigate(
      page->context, uri,
      webkit.webkit_navigation_action_get_navigation_type(action) ==
          WEBKIT_NAVIGATION_TYPE_LINK_CLICKED,
      (int)webkit.webkit_navigation_action_get_mouse_button(action),
      modifiers_of(webkit.webkit_navigation_action_get_modifiers(action)),
      webkit.webkit_navigation_action_is_user_gesture(action));
  if (answer == POLYVIBE_WEB_ALLOW) return FALSE;
  webkit.webkit_policy_decision_ignore(decision);
  return TRUE;
}

// As on the Mac: `alert` returns, `confirm` says no, and a page is left as asked. WebKit's own dialog
// would hold the page of a session that is not on screen, and the tool that waits for it (#507).
static gboolean script_dialog(WebKitWebView *view, WebKitScriptDialog *dialog, Page *page) {
  if (webkit.webkit_script_dialog_get_dialog_type(dialog) ==
      WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM) {
    webkit.webkit_script_dialog_confirm_set_confirmed(dialog, TRUE);
  }
  return TRUE;
}

static void lay_out(WebKitWebView *view);

static GtkWidget *create(WebKitWebView *view, WebKitNavigationAction *action, Page *page) {
  Page *made = page->callbacks.open_window(
      page->context,
      webkit.webkit_uri_request_get_uri(webkit.webkit_navigation_action_get_request(action)),
      webkit.webkit_navigation_action_get_navigation_type(action) ==
          WEBKIT_NAVIGATION_TYPE_LINK_CLICKED,
      (int)webkit.webkit_navigation_action_get_mouse_button(action),
      modifiers_of(webkit.webkit_navigation_action_get_modifiers(action)));
  if (!made) return NULL;
  lay_out(made->view);
  return GTK_WIDGET(made->view);
}

static void close_requested(WebKitWebView *view, Page *page) {
  page->callbacks.closed(page->context);
}

static gboolean permission_requested(
    WebKitWebView *view, WebKitPermissionRequest *request, Page *page) {
  if (!g_type_check_instance_is_a(
          (GTypeInstance *)request, webkit.webkit_user_media_permission_request_get_type())) {
    // As on the Mac: a place, a notification, the clipboard are not given to pages.
    webkit.webkit_permission_request_deny(request);
    return TRUE;
  }
  WebKitUserMediaPermissionRequest *media = (WebKitUserMediaPermissionRequest *)request;
  gboolean audio = webkit.webkit_user_media_permission_is_for_audio_device(media);
  gboolean video = webkit.webkit_user_media_permission_is_for_video_device(media);
  // The screen is asked the same way, neither audio nor video: never given.
  if (webkit.webkit_user_media_permission_is_for_display_device(media) || (!audio && !video)) {
    webkit.webkit_permission_request_deny(request);
    return TRUE;
  }
  page->callbacks.capture(page->context, g_object_ref(request), audio, video);
  return TRUE;
}

void polyvibe_web_permission_answer(void *request, int is_allowed) {
  if (is_allowed) {
    webkit.webkit_permission_request_allow(request);
  } else {
    webkit.webkit_permission_request_deny(request);
  }
  g_object_unref(request);
}

// MARK: - The user in the page

// The events themselves rather than a gesture, which WebKit's own may take the release from.
static gboolean pointer_event(GtkEventControllerLegacy *controller, GdkEvent *event, Page *page) {
  int modifiers = modifiers_of(gdk_event_get_modifier_state(event));
  switch (gdk_event_get_event_type(event)) {
  case GDK_BUTTON_PRESS:
    page->callbacks.pressed(page->context, modifiers, (int)gdk_button_event_get_button(event));
    break;
  case GDK_TOUCH_BEGIN:
    page->callbacks.pressed(page->context, modifiers, 1);
    break;
  case GDK_BUTTON_RELEASE:
  case GDK_TOUCH_END:
    page->callbacks.released(page->context);
    break;
  default:
    break;
  }
  return FALSE;
}

static gboolean key_pressed(
    GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType state,
    Page *page) {
  int modifiers = modifiers_of(state);
  if (page->callbacks.key(page->context, keyval, modifiers)) return TRUE;
  page->callbacks.typed(page->context, modifiers, gdk_keyval_to_unicode(keyval));
  return FALSE;
}

static void focus_entered(GtkEventControllerFocus *controller, Page *page) {
  page->callbacks.focused(page->context, 1);
}

static void focus_left(GtkEventControllerFocus *controller, Page *page) {
  page->callbacks.focused(page->context, 0);
}

// MARK: - Pages

static void add_script(
    WebKitUserContentManager *manager, const char *source, const char *world) {
  WebKitUserScript *script =
      world ? webkit.webkit_user_script_new_for_world(
                  source, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                  WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, world, NULL, NULL)
            : webkit.webkit_user_script_new(
                  source, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                  WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
  webkit.webkit_user_content_manager_add_script(manager, script);
  webkit.webkit_user_script_unref(script);
}

void *polyvibe_web_page_new(
    void *session, void *opener, const char *console, const char *agent, int mock_devices,
    const PolyvibeWebCallbacks *callbacks, void *context) {
  Page *page = g_new0(Page, 1);
  page->callbacks = *callbacks;
  page->context = context;

  WebKitUserContentManager *manager = webkit.webkit_user_content_manager_new();
  webkit.webkit_user_content_manager_register_script_message_handler(manager, "vibeConsole", NULL);
  g_signal_connect(
      manager, "script-message-received::vibeConsole", G_CALLBACK(console_message), page);
  add_script(manager, console, NULL);
  add_script(manager, agent, AGENT_WORLD);

  WebKitSettings *settings = webkit.webkit_settings_new();
  g_object_set(
      settings, "enable-developer-extras", TRUE, "enable-media-stream", TRUE,
      "enable-mock-capture-devices", mock_devices ? TRUE : FALSE,
      // As on the Mac: a window opens after a press of the user's, never by itself.
      "javascript-can-open-windows-automatically", FALSE, NULL);

  // A window's page shares its opener's session and process: that is what ties the two.
  if (opener) {
    page->view = g_object_new(
        webkit.webkit_web_view_get_type(), "related-view", ((Page *)opener)->view,
        "user-content-manager", manager, "settings", settings, NULL);
  } else {
    page->view = g_object_new(
        webkit.webkit_web_view_get_type(), "network-session", session, "user-content-manager",
        manager, "settings", settings, NULL);
  }
  g_object_ref_sink(page->view);
  g_object_unref(manager);
  g_object_unref(settings);
  g_object_set_data(G_OBJECT(page->view), PAGE_KEY, page);

  GtkWidget *widget = GTK_WIDGET(page->view);
  gtk_widget_set_hexpand(widget, TRUE);
  gtk_widget_set_vexpand(widget, TRUE);

  g_signal_connect(widget, "notify::title", G_CALLBACK(title_changed), page);
  g_signal_connect(widget, "notify::uri", G_CALLBACK(uri_changed), page);
  g_signal_connect(widget, "notify::is-loading", G_CALLBACK(loading_changed), page);
  g_signal_connect(
      widget, "notify::estimated-load-progress", G_CALLBACK(progress_changed), page);
  g_signal_connect(
      webkit.webkit_web_view_get_back_forward_list(page->view), "changed",
      G_CALLBACK(list_changed), page);
  g_signal_connect(widget, "load-changed", G_CALLBACK(load_changed), page);
  g_signal_connect(widget, "load-failed", G_CALLBACK(load_failed), page);
  g_signal_connect(
      widget, "load-failed-with-tls-errors", G_CALLBACK(load_failed_with_tls_errors), page);
  g_signal_connect(widget, "web-process-terminated", G_CALLBACK(process_terminated), page);
  g_signal_connect(widget, "decide-policy", G_CALLBACK(decide_policy), page);
  g_signal_connect(widget, "create", G_CALLBACK(create), page);
  g_signal_connect(widget, "script-dialog", G_CALLBACK(script_dialog), page);
  g_signal_connect(widget, "close", G_CALLBACK(close_requested), page);
  g_signal_connect(widget, "permission-request", G_CALLBACK(permission_requested), page);

  // Before the page: it cannot hide a press from the application.
  GtkEventController *pointer = gtk_event_controller_legacy_new();
  gtk_event_controller_set_propagation_phase(pointer, GTK_PHASE_CAPTURE);
  g_signal_connect(pointer, "event", G_CALLBACK(pointer_event), page);
  gtk_widget_add_controller(widget, pointer);
  GtkEventController *keys = gtk_event_controller_key_new();
  gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
  g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), page);
  gtk_widget_add_controller(widget, keys);
  GtkEventController *focus = gtk_event_controller_focus_new();
  g_signal_connect(focus, "enter", G_CALLBACK(focus_entered), page);
  g_signal_connect(focus, "leave", G_CALLBACK(focus_left), page);
  gtk_widget_add_controller(widget, focus);
  return page;
}

void *polyvibe_web_page_widget(void *page) { return ((Page *)page)->view; }

// A page an agent opens in a session that is not on screen is in no window, where nothing gives it
// a size: it is given one, as the Mac's parking window does, so that it lays its content out and can
// be captured (#507). The panel gives it its own once it is shown.
static void lay_out(WebKitWebView *view) {
  GtkWidget *widget = GTK_WIDGET(view);
  if (gtk_widget_get_mapped(widget) || gtk_widget_get_parent(widget)) return;
  if (gtk_widget_get_width(widget) > 0 && gtk_widget_get_height(widget) > 0) return;
  gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, NULL, NULL, NULL, NULL);
  gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, 1280, NULL, NULL, NULL, NULL);
  gtk_widget_allocate(widget, 1280, 800, -1, NULL);
}

void polyvibe_web_page_load(void *page, const char *uri) {
  lay_out(((Page *)page)->view);
  webkit.webkit_web_view_load_uri(((Page *)page)->view, uri);
}

void polyvibe_web_page_reload(void *page, int ignoring_cache) {
  if (ignoring_cache) {
    webkit.webkit_web_view_reload_bypass_cache(((Page *)page)->view);
  } else {
    webkit.webkit_web_view_reload(((Page *)page)->view);
  }
}

void polyvibe_web_page_stop(void *page) {
  webkit.webkit_web_view_stop_loading(((Page *)page)->view);
}

void polyvibe_web_page_back(void *page) { webkit.webkit_web_view_go_back(((Page *)page)->view); }

void polyvibe_web_page_forward(void *page) {
  webkit.webkit_web_view_go_forward(((Page *)page)->view);
}

int polyvibe_web_page_is_loading(void *page) {
  return webkit.webkit_web_view_is_loading(((Page *)page)->view);
}

int polyvibe_web_page_is_on_screen(void *page) {
  return gtk_widget_get_mapped(GTK_WIDGET(((Page *)page)->view));
}

const char *polyvibe_web_page_uri(void *page) {
  return webkit.webkit_web_view_get_uri(((Page *)page)->view);
}

int polyvibe_web_page_trust(void *opaque, const char *host) {
  Page *page = opaque;
  if (!page->certificate || g_strcmp0(page->certificate_host, host) != 0) return 0;
  webkit.webkit_network_session_allow_tls_certificate_for_host(
      webkit.webkit_web_view_get_network_session(page->view), page->certificate, host);
  return 1;
}

void polyvibe_web_page_focus(void *page) {
  gtk_widget_grab_focus(GTK_WIDGET(((Page *)page)->view));
}

void polyvibe_web_page_free(void *opaque) {
  Page *page = opaque;
  page->closed = TRUE;
  GtkWidget *widget = GTK_WIDGET(page->view);
  WebKitUserContentManager *manager = NULL;
  g_object_get(widget, "user-content-manager", &manager, NULL);
  g_signal_handlers_disconnect_by_data(manager, page);
  g_object_unref(manager);
  g_signal_handlers_disconnect_by_data(
      webkit.webkit_web_view_get_back_forward_list(page->view), page);
  g_signal_handlers_disconnect_by_data(widget, page);
  // Its controllers go with their signals: the view may outlive this call.
  GListModel *controllers = gtk_widget_observe_controllers(widget);
  for (guint i = 0; i < g_list_model_get_n_items(controllers); i++) {
    GObject *controller = g_list_model_get_item(controllers, i);
    g_signal_handlers_disconnect_by_data(controller, page);
    g_object_unref(controller);
  }
  g_object_unref(controllers);
  g_object_set_data(G_OBJECT(widget), PAGE_KEY, NULL);
  webkit.webkit_web_view_stop_loading(page->view);
  GtkWidget *parent = gtk_widget_get_parent(widget);
  if (parent && GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), widget);
  g_object_unref(page->view);
  g_clear_object(&page->certificate);
  g_free(page->certificate_host);
  g_free(page);
}

// MARK: - Scripts and pictures

typedef struct {
  void *context;
  void (*done)(void *, const char *, const char *);
  gboolean is_function;
} Run;

static void ran(GObject *source, GAsyncResult *result, gpointer data) {
  Run *run = data;
  GError *error = NULL;
  JSCValue *value =
      run->is_function ? webkit.webkit_web_view_call_async_javascript_function_finish(
                             (WebKitWebView *)source, result, &error)
                       : webkit.webkit_web_view_evaluate_javascript_finish(
                             (WebKitWebView *)source, result, &error);
  if (value) {
    char *json = webkit.jsc_value_to_json(value, 0);
    run->done(run->context, json, NULL);
    g_free(json);
    g_object_unref(value);
  } else {
    run->done(run->context, NULL, error ? error->message : "The script failed.");
  }
  g_clear_error(&error);
  g_free(run);
}

void polyvibe_web_page_run(
    void *page, const char *script, const char *arguments, int world, void *context,
    void (*done)(void *, const char *, const char *)) {
  Run *run = g_new0(Run, 1);
  run->context = context;
  run->done = done;
  run->is_function = arguments != NULL;
  const char *name = world == POLYVIBE_WEB_WORLD_AGENT         ? AGENT_WORLD
                     : world == POLYVIBE_WEB_WORLD_APPLICATION ? APPLICATION_WORLD
                                                               : NULL;
  WebKitWebView *view = ((Page *)page)->view;
  if (arguments) {
    GVariantBuilder builder;
    g_variant_builder_init(&builder, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&builder, "{sv}", "vibeArguments", g_variant_new_string(arguments));
    webkit.webkit_web_view_call_async_javascript_function(
        view, script, -1, g_variant_builder_end(&builder), name, NULL, NULL, ran, run);
  } else {
    webkit.webkit_web_view_evaluate_javascript(view, script, -1, name, NULL, NULL, ran, run);
  }
}

typedef struct {
  void *context;
  void (*done)(void *, const void *, size_t);
} Capture;

// The Mac's limit for what an agent is given (#507): 1568 pixels on the longer side.
#define PICTURE_SIDE 1568

static cairo_status_t append_png(void *data, const unsigned char *bytes, unsigned int length) {
  g_byte_array_append(data, bytes, length);
  return CAIRO_STATUS_SUCCESS;
}

static GBytes *png_of(GdkTexture *texture) {
  int width = gdk_texture_get_width(texture), height = gdk_texture_get_height(texture);
  int longest = MAX(width, height);
  if (longest <= PICTURE_SIDE) return gdk_texture_save_to_png_bytes(texture);
  double scale = (double)PICTURE_SIDE / longest;
  cairo_surface_t *whole = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width, height);
  gdk_texture_download(
      texture, cairo_image_surface_get_data(whole), cairo_image_surface_get_stride(whole));
  cairo_surface_mark_dirty(whole);
  cairo_surface_t *small = cairo_image_surface_create(
      CAIRO_FORMAT_ARGB32, MAX(1, (int)(width * scale)), MAX(1, (int)(height * scale)));
  cairo_t *context = cairo_create(small);
  cairo_scale(context, scale, scale);
  cairo_set_source_surface(context, whole, 0, 0);
  cairo_paint(context);
  cairo_destroy(context);
  GByteArray *png = g_byte_array_new();
  cairo_surface_write_to_png_stream(small, append_png, png);
  cairo_surface_destroy(small);
  cairo_surface_destroy(whole);
  return g_byte_array_free_to_bytes(png);
}

static void captured(GObject *source, GAsyncResult *result, gpointer data) {
  Capture *capture = data;
  GdkTexture *texture =
      webkit.webkit_web_view_get_snapshot_finish((WebKitWebView *)source, result, NULL);
  if (texture) {
    GBytes *png = png_of(texture);
    gsize length = 0;
    const void *bytes = g_bytes_get_data(png, &length);
    capture->done(capture->context, bytes, length);
    g_bytes_unref(png);
    g_object_unref(texture);
  } else {
    capture->done(capture->context, NULL, 0);
  }
  g_free(capture);
}

void polyvibe_web_page_capture(
    void *page, void *context, void (*done)(void *, const void *, size_t)) {
  lay_out(((Page *)page)->view);
  Capture *capture = g_new0(Capture, 1);
  capture->context = context;
  capture->done = done;
  webkit.webkit_web_view_get_snapshot(
      ((Page *)page)->view, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE, NULL,
      captured, capture);
}

void polyvibe_web_holder_show(void *holder, void *opaque) {
  Page *page = opaque;
  GtkWidget *shown = page ? GTK_WIDGET(page->view) : NULL;
  GtkWidget *child = gtk_widget_get_first_child(holder);
  if (child == shown) return;
  while (child) {
    GtkWidget *next = gtk_widget_get_next_sibling(child);
    gtk_box_remove(holder, child);
    child = next;
  }
  if (!shown) return;
  GtkWidget *parent = gtk_widget_get_parent(shown);
  if (parent && GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), shown);
  gtk_box_append(holder, shown);
}
