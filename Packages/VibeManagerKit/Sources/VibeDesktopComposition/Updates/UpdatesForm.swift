import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

/// The Updates page of the settings outside the Mac (#515): `UpdatesSettingsView` as rows, on the
/// same model and in the Mac's words, less what this copy's updater does not do.
@MainActor
public enum UpdatesForm {
  public static func sections(of updates: UpdatesModel) -> [SettingsFormSection] {
    var sections: [SettingsFormSection] = []
    if case .unavailable(let reason) = updates.availability {
      sections.append(
        SettingsFormSection(
          id: "unavailable", title: nil,
          rows: [
            SettingsRow(id: "unavailable", title: explanation(of: reason), control: .text)
          ]))
    }
    sections.append(checks(updates))
    sections.append(channel(updates))
    sections.append(state(updates))
    return sections
  }

  private static func ui(_ resource: LocalizedStringResource) -> SettingsText {
    .localized(resource)
  }

  private static func checks(_ updates: UpdatesModel) -> SettingsFormSection {
    let settings = updates.settings
    var rows = [
      SettingsRow(
        id: "update-checks",
        title: ui(
          LocalizedStringResource("Check for updates automatically", bundle: .target("VibeUI"))),
        isEnabled: updates.isAvailable,
        control: .toggle(
          isOn: settings.automaticallyChecks,
          set: { isOn in updates.change { $0.automaticallyChecks = isOn } })),
      SettingsRow(
        id: "update-interval",
        title: ui(LocalizedStringResource("Check", bundle: .target("VibeUI"))),
        isEnabled: updates.isAvailable && settings.automaticallyChecks,
        control: .choice(
          selection: settings.interval.rawValue,
          options: UpdateCheckInterval.allCases.map {
            SettingsOption(id: $0.rawValue, title: name(of: $0))
          },
          set: { id in
            guard let interval = UpdateCheckInterval(rawValue: id) else { return }
            updates.change { $0.interval = interval }
          })),
    ]
    if updates.reach == .full {
      rows.append(
        SettingsRow(
          id: "update-downloads",
          title: ui(
            LocalizedStringResource(
              "Download and install updates automatically", bundle: .target("VibeUI"))),
          detail: ui(
            LocalizedStringResource(
              """
              A new version is downloaded in the background and installed the next time you quit \
              Polyvibe. Turned off, you are told first.
              """, bundle: .target("VibeUI"))),
          isEnabled: updates.isAvailable,
          control: .toggle(
            isOn: settings.automaticallyDownloads,
            set: { isOn in updates.change { $0.automaticallyDownloads = isOn } })))
    }
    return SettingsFormSection(
      id: "updates", title: ui(LocalizedStringResource("Updates", bundle: .target("VibeUI"))),
      rows: rows,
      footer: updates.isAvailable && updates.reach == .notice
        ? ui(
          LocalizedStringResource(
            """
            Polyvibe can't replace this copy by itself: you are told of a new version, with a link \
            to download it.
            """, bundle: .module)) : nil)
  }

  private static func channel(_ updates: UpdatesModel) -> SettingsFormSection {
    SettingsFormSection(
      id: "update-channel", title: nil,
      rows: [
        SettingsRow(
          id: "update-channel",
          title: ui(LocalizedStringResource("Channel", bundle: .target("VibeUI"))),
          detail: ui(
            LocalizedStringResource(
              """
              Unstable also offers the release candidates: versions still being tested before they \
              are final, which may have defects.
              """, bundle: .target("VibeUI"))),
          isEnabled: updates.isAvailable,
          control: .choice(
            selection: updates.settings.channel.rawValue,
            options: UpdateChannel.allCases.map {
              SettingsOption(id: $0.rawValue, title: name(of: $0))
            },
            set: { id in
              guard let channel = UpdateChannel(rawValue: id) else { return }
              updates.change { $0.channel = channel }
            }))
      ])
  }

  private static func state(_ updates: UpdatesModel) -> SettingsFormSection {
    let isReady = updates.readyToInstall != nil && updates.canOfferReadyUpdate
    let button =
      isReady
      ? SettingsButton(
        id: "update-install",
        title: ui(
          LocalizedStringResource(
            "Install Polyvibe \(updates.readyToInstall?.version ?? "") and Relaunch…",
            bundle: .module)),
        perform: { updates.offerReadyUpdate() })
      : SettingsButton(
        id: "update-check",
        title: ui(LocalizedStringResource("Check Now", bundle: .target("VibeUI"))),
        isEnabled: updates.canCheck, perform: { updates.checkNow() })
    return SettingsFormSection(
      id: "update-state", title: nil,
      rows: [
        SettingsRow(id: "update-state", title: status(updates), control: .text, buttons: [button])
      ],
      footer: updates.reach == .notice
        ? nil
        : ui(
          LocalizedStringResource(
            """
            Agents running when an update is installed keep running if you choose to: you are \
            asked first, as when quitting, and they are back on screen after the relaunch.
            """, bundle: .target("VibeUI"))))
  }

  private static func status(_ updates: UpdatesModel) -> SettingsText {
    if let download = updates.download {
      let part = download.fraction.formatted(
        .percent.precision(.fractionLength(0)).locale(.interface))
      return ui(
        LocalizedStringResource(
          "Downloading version \(download.version): \(part)", bundle: .module,
          comment: "A version number, then how much of it is there: 42%."))
    }
    if let ready = updates.readyToInstall {
      return ui(
        LocalizedStringResource(
          "Version \(ready.version) will be installed when you quit Polyvibe.",
          bundle: .target("VibeUI")))
    }
    if let waiting = updates.waitingVersion {
      return ui(
        LocalizedStringResource("Version \(waiting) is available.", bundle: .target("VibeUI")))
    }
    if let last = updates.lastCheck {
      return ui(
        LocalizedStringResource(
          "Last checked \(last.interfaceText(date: .abbreviated, time: .shortened))",
          bundle: .target("VibeUI")))
    }
    return ui(LocalizedStringResource("Never checked", bundle: .target("VibeUI")))
  }

  private static func name(of interval: UpdateCheckInterval) -> SettingsText {
    switch interval {
    case .daily: ui(LocalizedStringResource("Daily", bundle: .target("VibeUI")))
    case .weekly: ui(LocalizedStringResource("Weekly", bundle: .target("VibeUI")))
    case .monthly: ui(LocalizedStringResource("Monthly", bundle: .target("VibeUI")))
    }
  }

  private static func name(of channel: UpdateChannel) -> SettingsText {
    switch channel {
    case .stable: ui(LocalizedStringResource("Stable", bundle: .target("VibeUI")))
    case .unstable: ui(LocalizedStringResource("Unstable", bundle: .target("VibeUI")))
    }
  }

  static func explanation(of reason: UpdateAvailability.Reason) -> SettingsText {
    switch reason {
    case .developmentBuild:
      ui(
        LocalizedStringResource(
          """
          This copy of Polyvibe was built from its source, and is never replaced by a release. \
          Updates come to the copies downloaded from GitHub.
          """, bundle: .target("VibeUI")))
    case .isolatedCopy:
      ui(
        LocalizedStringResource(
          """
          This copy keeps its data apart (VIBE_DATA_DIRECTORY), and does not update itself: the \
          copy it runs beside does.
          """, bundle: .target("VibeUI")))
    case .turnedOff:
      ui(
        LocalizedStringResource(
          "Updates are turned off for this copy (VIBE_UPDATES=off).", bundle: .target("VibeUI")))
    case .notConfigured:
      ui(
        LocalizedStringResource(
          "This build has no key to check updates with, so it does not look for any.",
          bundle: .target("VibeUI")))
    case .failed:
      ui(
        LocalizedStringResource(
          """
          Updates could not be started in this copy. The next version can still be downloaded from \
          GitHub.
          """, bundle: .target("VibeUI")))
    }
  }
}
