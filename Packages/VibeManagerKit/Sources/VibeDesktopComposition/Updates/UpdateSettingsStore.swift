import Foundation
import VibeApplication

/// What the user chose about updates, with this copy's other choices (#515).
struct UpdateSettingsStore {
  private enum Key {
    static let checks = "updates.automaticallyChecks"
    static let interval = "updates.interval"
    static let downloads = "updates.automaticallyDownloads"
    static let channel = "updates.channel"
  }

  let defaults: UserDefaults

  var settings: UpdateSettings {
    get {
      let usual = UpdateSettings()
      return UpdateSettings(
        automaticallyChecks: defaults.object(forKey: Key.checks) as? Bool
          ?? usual.automaticallyChecks,
        interval: defaults.string(forKey: Key.interval).flatMap(UpdateCheckInterval.init)
          ?? usual.interval,
        automaticallyDownloads: defaults.object(forKey: Key.downloads) as? Bool
          ?? usual.automaticallyDownloads,
        channel: defaults.string(forKey: Key.channel).flatMap(UpdateChannel.init) ?? usual.channel)
    }
    nonmutating set {
      defaults.set(newValue.automaticallyChecks, forKey: Key.checks)
      defaults.set(newValue.interval.rawValue, forKey: Key.interval)
      defaults.set(newValue.automaticallyDownloads, forKey: Key.downloads)
      defaults.set(newValue.channel.rawValue, forKey: Key.channel)
    }
  }
}
