#include <windows.h>
#include <notificationactivationcallback.h>
#include <roapi.h>
#include <shellapi.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <winstring.h>
#include <wrl/client.h>
#include <wtsapi32.h>

#include <string>

#include "CSystemNotification.h"

// `Windows.UI.Notifications` through its COM interfaces, which swift-winui does not project (#508).
// An application without a package is known to it by a key of the user's registry, and is told of a
// click, in the banner as in the notification center, by a COM class it registers while it runs.

using Microsoft::WRL::ComPtr;
using namespace ABI::Windows::Data::Xml::Dom;
using namespace ABI::Windows::Foundation::Collections;
using namespace ABI::Windows::UI::Notifications;

namespace {

struct Text {
  HSTRING value = nullptr;
  explicit Text(const std::wstring &text) {
    WindowsCreateString(text.c_str(), static_cast<UINT32>(text.size()), &value);
  }
  Text(const Text &) = delete;
  Text &operator=(const Text &) = delete;
  ~Text() { WindowsDeleteString(value); }
};

template <typename Interface>
ComPtr<Interface> factory(const wchar_t *name) {
  ComPtr<Interface> result;
  const Text text(name);
  RoGetActivationFactory(
      text.value, __uuidof(Interface), reinterpret_cast<void **>(result.GetAddressOf()));
  return result;
}

const wchar_t group[] = L"polyvibe";
std::wstring identifier;
polyvibe_toast_answer answer;
ComPtr<IToastNotifier> notifier;
DWORD registration;
// What an earlier run left is taken away once, and never after a toast of this one.
bool is_cleared = false;

// Called on the thread that registered the class, by its message loop.
class Activator final : public INotificationActivationCallback {
 public:
  IFACEMETHODIMP QueryInterface(REFIID id, void **object) override {
    if (id != __uuidof(IUnknown) && id != __uuidof(INotificationActivationCallback)) {
      *object = nullptr;
      return E_NOINTERFACE;
    }
    *object = static_cast<INotificationActivationCallback *>(this);
    AddRef();
    return S_OK;
  }
  IFACEMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&count_); }
  IFACEMETHODIMP_(ULONG) Release() override {
    const ULONG count = InterlockedDecrement(&count_);
    if (count == 0) delete this;
    return count;
  }
  IFACEMETHODIMP Activate(
      LPCWSTR, LPCWSTR arguments, const NOTIFICATION_USER_INPUT_DATA *, ULONG) override {
    if (answer && arguments) answer(arguments);
    return S_OK;
  }

 private:
  ~Activator() = default;
  LONG count_ = 1;
};

// The application has one activator, given to whoever asks.
class ActivatorFactory final : public IClassFactory {
 public:
  IFACEMETHODIMP QueryInterface(REFIID id, void **object) override {
    if (id != __uuidof(IUnknown) && id != __uuidof(IClassFactory)) {
      *object = nullptr;
      return E_NOINTERFACE;
    }
    *object = static_cast<IClassFactory *>(this);
    return S_OK;
  }
  // As long as the process.
  IFACEMETHODIMP_(ULONG) AddRef() override { return 2; }
  IFACEMETHODIMP_(ULONG) Release() override { return 1; }
  IFACEMETHODIMP CreateInstance(IUnknown *outer, REFIID id, void **object) override {
    *object = nullptr;
    if (outer) return CLASS_E_NOAGGREGATION;
    auto *activator = new Activator();
    const HRESULT result = activator->QueryInterface(id, object);
    activator->Release();
    return result;
  }
  IFACEMETHODIMP LockServer(BOOL) override { return S_OK; }
};

std::wstring registry_key() { return L"Software\\Classes\\AppUserModelId\\" + identifier; }

bool write_value(HKEY key, const wchar_t *name, const std::wstring &value) {
  return RegSetValueExW(
             key, name, 0, REG_SZ, reinterpret_cast<const BYTE *>(value.c_str()),
             static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

ComPtr<IToastNotificationHistory> history() {
  auto manager = factory<IToastNotificationManagerStatics2>(
      RuntimeClass_Windows_UI_Notifications_ToastNotificationManager);
  ComPtr<IToastNotificationHistory> result;
  if (manager) manager->get_History(&result);
  return result;
}

bool clear() {
  auto shown = history();
  return shown && SUCCEEDED(shown->ClearWithId(Text(identifier).value));
}

ComPtr<IToastNotifier> notifier_of(const std::wstring &name) {
  auto manager = factory<IToastNotificationManagerStatics>(
      RuntimeClass_Windows_UI_Notifications_ToastNotificationManager);
  ComPtr<IToastNotifier> result;
  if (manager) manager->CreateToastNotifierWithId(Text(name).value, &result);
  return result;
}

// Focus Assist on Windows 10, which has no API of its own: the profile in use, 0 when there is
// none, published by the shell under a name Microsoft does not document.
int quiet_profile() {
  using Query = LONG(NTAPI *)(
      const ULONG *, const void *, const void *, ULONG *, void *, ULONG *);
  const HMODULE library = GetModuleHandleW(L"ntdll.dll");
  const auto query = library ? reinterpret_cast<Query>(
                                   GetProcAddress(library, "NtQueryWnfStateData"))
                             : nullptr;
  if (!query) return -1;
  const ULONG name[2] = {0xA3BF1C75, 0x0D83063E};
  ULONG stamp = 0, profile = 0, size = sizeof profile;
  if (query(name, nullptr, nullptr, &stamp, &profile, &size) < 0 || size != sizeof profile) {
    return -1;
  }
  return profile == 0 ? 0 : 1;
}

}  // namespace

bool polyvibe_toasts_start(
    const wchar_t *identifier_text, const wchar_t *name, const wchar_t *icon,
    const wchar_t *activator, polyvibe_toast_answer answered) {
  static ActivatorFactory activators;
  // Started again: Windows' service went away meanwhile (#839).
  notifier.Reset();
  if (registration) CoRevokeClassObject(registration);
  registration = 0;
  identifier = identifier_text;
  answer = answered;
  CLSID type;
  if (FAILED(CLSIDFromString(activator, &type))) return false;
  HKEY key = nullptr;
  if (RegCreateKeyExW(
          HKEY_CURRENT_USER, registry_key().c_str(), 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key,
          nullptr) != ERROR_SUCCESS) {
    return false;
  }
  bool is_written = write_value(key, L"DisplayName", name);
  if (icon) {
    is_written = write_value(key, L"IconUri", icon) && is_written;
  } else {
    RegDeleteValueW(key, L"IconUri");
  }
  is_written = write_value(key, L"CustomActivator", activator) && is_written;
  RegCloseKey(key);
  if (!is_written ||
      FAILED(CoRegisterClassObject(
          type, &activators, CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, &registration))) {
    return false;
  }
  notifier = notifier_of(identifier);
  if (notifier) {
    if (!is_cleared) is_cleared = clear();
    return true;
  }
  CoRevokeClassObject(registration);
  registration = 0;
  return false;
}

bool polyvibe_toasts_reachable(const wchar_t *identifier_text) {
  const HRESULT apartment = RoInitialize(RO_INIT_MULTITHREADED);
  // Making a notifier asks the service. Its setting says nothing of it: until a first toast is
  // shown under this identifier it is not found (0x80070490), however well the service answers.
  const bool is_reachable = notifier_of(identifier_text) != nullptr;
  if (SUCCEEDED(apartment)) RoUninitialize();
  return is_reachable;
}

bool polyvibe_toast_show(const wchar_t *tag, const wchar_t *xml, bool quietly) {
  if (!notifier) return false;
  ComPtr<IInspectable> document;
  ComPtr<IXmlDocumentIO> reading;
  ComPtr<IXmlDocument> content;
  ComPtr<IToastNotification> toast;
  ComPtr<IToastNotification2> place;
  auto toasts = factory<IToastNotificationFactory>(
      RuntimeClass_Windows_UI_Notifications_ToastNotification);
  if (!toasts ||
      FAILED(RoActivateInstance(
          Text(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).value, &document)) ||
      FAILED(document.As(&reading)) || FAILED(reading->LoadXml(Text(xml).value)) ||
      FAILED(document.As(&content)) ||
      FAILED(toasts->CreateToastNotification(content.Get(), &toast)) ||
      FAILED(toast.As(&place)) || FAILED(place->put_Tag(Text(tag).value)) ||
      FAILED(place->put_Group(Text(group).value)) ||
      FAILED(place->put_SuppressPopup(quietly))) {
    return false;
  }
  if (FAILED(notifier->Show(toast.Get()))) return false;
  is_cleared = true;
  return true;
}

bool polyvibe_toast_is_shown(const wchar_t *tag) {
  ComPtr<IToastNotificationHistory2> reading;
  ComPtr<IVectorView<ToastNotification *>> toasts;
  auto shown = history();
  unsigned count = 0;
  if (!shown || FAILED(shown.As(&reading)) ||
      FAILED(reading->GetHistoryWithId(Text(identifier).value, &toasts)) ||
      FAILED(toasts->get_Size(&count))) {
    return false;
  }
  for (unsigned index = 0; index < count; index++) {
    ComPtr<IToastNotification> toast;
    ComPtr<IToastNotification2> place;
    HSTRING text = nullptr;
    if (FAILED(toasts->GetAt(index, &toast)) || FAILED(toast.As(&place)) ||
        FAILED(place->get_Tag(&text))) {
      continue;
    }
    const bool is_it = wcscmp(WindowsGetStringRawBuffer(text, nullptr), tag) == 0;
    WindowsDeleteString(text);
    if (is_it) return true;
  }
  return false;
}

bool polyvibe_toast_withdraw(const wchar_t *tag) {
  auto shown = history();
  return shown && SUCCEEDED(shown->RemoveGroupedTagWithId(
                      Text(tag).value, Text(group).value, Text(identifier).value));
}

int polyvibe_toasts_allowed(void) {
  NotificationSetting setting;
  if (!notifier || FAILED(notifier->get_Setting(&setting))) return -1;
  return setting == NotificationSetting_Enabled ? 1 : 0;
}

int polyvibe_toasts_quiet(bool asks_service) {
  // A game or a presentation in full screen, whichever Windows it is.
  QUERY_USER_NOTIFICATION_STATE state;
  if (SUCCEEDED(SHQueryUserNotificationState(&state)) &&
      (state == QUNS_RUNNING_D3D_FULL_SCREEN || state == QUNS_PRESENTATION_MODE)) {
    return 1;
  }
  // The question below starts a stopped service again, even one the user disabled (#839).
  if (!asks_service) return quiet_profile();
  // Windows 11 says it.
  auto manager = factory<IToastNotificationManagerStatics5>(
      RuntimeClass_Windows_UI_Notifications_ToastNotificationManager);
  ComPtr<IToastNotificationManagerForUser> user;
  ComPtr<IToastNotificationManagerForUser3> modes;
  ToastNotificationMode mode;
  if (manager && SUCCEEDED(manager->GetDefault(&user)) && SUCCEEDED(user.As(&modes)) &&
      SUCCEEDED(modes->get_NotificationMode(&mode))) {
    return mode == ToastNotificationMode_Unrestricted ? 0 : 1;
  }
  return quiet_profile();
}

bool polyvibe_session_locked(void) {
  LPWSTR buffer = nullptr;
  DWORD size = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, WTS_CURRENT_SESSION,
                                   WTSSessionInfoEx, &buffer, &size)) {
    return true;
  }
  const auto *info = reinterpret_cast<const WTSINFOEXW *>(buffer);
  const bool unlocked = size >= sizeof(WTSINFOEXW) && info->Level == 1 &&
                        info->Data.WTSInfoExLevel1.SessionFlags == WTS_SESSIONSTATE_UNLOCK;
  WTSFreeMemory(buffer);
  return !unlocked;
}

void polyvibe_toasts_close(bool clears, bool forgets) {
  if (identifier.empty()) return;
  if (clears) clear();
  notifier.Reset();
  if (registration) CoRevokeClassObject(registration);
  registration = 0;
  if (forgets) RegDeleteTreeW(HKEY_CURRENT_USER, registry_key().c_str());
}
