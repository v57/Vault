import ComponentKit
import SwiftUI
import VaultKit

/// Settings ▸ iCloud, the same in every app, as the pane of a `KitSettings`: the one switch for every v57 app on this device,
/// what this app keeps in iCloud, and what the others do, for the switch is theirs too. Where the platform has no iCloud it
/// says so.
///
/// ```swift
/// VaultICloudPane("Shell", keeps: [
///   VaultICloudItem("Servers", "Addresses, sign-ins and the server keys you trusted", systemImage: "server.rack",
///                   said: String(localized: "servers")),
///   VaultICloudItem("Saved passwords", "Through iCloud Keychain", systemImage: "key", said: String(localized: "saved passwords"),
///                   is: .passwords),
/// ])
/// ```
///
/// Its id is "iCloud" unless given. Give `VaultICloudParty` the same list for the Privacy pane.
public struct VaultICloudPane: View {
  private let app: String
  private let items: [VaultICloudItem]
  private let section: LocalizedStringKey?
  private let id: String?

  /// `app` is the app's name; `items` what it keeps in iCloud, nothing for one that keeps nothing there itself.
  public init(_ app: String, keeps items: [VaultICloudItem] = [], section: LocalizedStringKey? = "v57", id: String? = nil) {
    self.app = app
    self.items = items
    self.section = section
    self.id = id
  }

  private var value: LocalizedStringKey? {
    VaultICloud.isSupported ? VaultICloudStatus.shared.isOff ? "Off" : "On" : nil
  }

  public var body: some View {
    SettingsPane("iCloud", systemImage: "icloud", hue: .blue, section: section, value: value, id: id) {
      if VaultICloud.isSupported {
        ICloudSwitch()
        ICloudContents(app: app, items: items)
      } else {
        VaultICloudCard()
      }
    }
    .words("sync data")
    .finds(Self.finds(app: app, items: items))
  }

  static func finds(app: String, items: [VaultICloudItem]) -> [KitFind] {
    guard VaultICloud.isSupported else { return [] }
    return [KitFind("Use iCloud", words: "sync keychain privacy backup", systemImage: "icloud", hue: .blue)]
      + items.map { .fact($0.title, words: "icloud sync", systemImage: $0.systemImage) }
  }
}

/// One thing an app keeps in iCloud: a line of its `VaultICloudPane`, and a word of `VaultICloudParty`'s sentence.
public struct VaultICloudItem: Identifiable, @unchecked Sendable {
  /// What the v57 apps keep there between them. An item that is one of these takes its line out of what the other apps
  /// keep.
  public enum Kind: CaseIterable, Hashable, Sendable {
    case accounts, devices, vaultItems, repositories, databases, notes, hubs, storeText, stories, soundPack, passwords
  }

  let title: LocalizedStringKey
  let help: LocalizedStringKey
  let systemImage: String
  let said: String
  let kind: Kind?
  let isSealed: Bool
  public let id: String

  /// - Parameters:
  ///   - said: the same in the middle of a sentence ("It keeps your servers, notes and …"), already localized.
  ///   - kind: which of the shared lines it stands for.
  ///   - isSealed: false for what goes there as it is, not encrypted by the app first.
  public init(
    _ title: LocalizedStringKey, _ help: LocalizedStringKey, systemImage: String, said: String, is kind: Kind? = nil,
    isSealed: Bool = true
  ) {
    self.title = title
    self.help = help
    self.systemImage = systemImage
    self.said = said
    self.kind = kind
    self.isSealed = isSealed
    id = said
  }

  /// What the apps keep there, one list for every app.
  static let all: [VaultICloudItem] = [
    .init("Accounts", "Their projects, hosts, passwords and settings", systemImage: "person.2", said: "accounts", is: .accounts),
    .init("Your devices", "Their names and how many projects each has", systemImage: "laptopcomputer", said: "devices", is: .devices),
    .init("Vault’s items", "Logins, cards, notes and everything else in Items", systemImage: "tray", said: "items", is: .vaultItems),
    .init(
      "Git’s repositories", "The list, groups, security level and last status. Not your code", systemImage: "folder",
      said: "repositories", is: .repositories),
    .init(
      "Database connections", "Their saved passwords go through iCloud Keychain", systemImage: "cylinder.split.1x2",
      said: "database connections", is: .databases),
    .init("Notes", "The ones in Markdown’s notes folder, in Shell too", systemImage: "doc.text", said: "notes", is: .notes),
    .init("Hubs", "Their names and addresses", systemImage: "server.rack", said: "Hubs", is: .hubs),
    .init("Store text", "Dev’s drafts for the App Store", systemImage: "text.document", said: "store text", is: .storeText),
    .init(
      "Ideas and stories", "Community’s, with their versions for each site", systemImage: "square.and.pencil",
      said: "ideas and stories", is: .stories),
    .init(
      "Sound pack", "The rest of Sounds & Motion stays on this device", systemImage: "speaker.wave.2", said: "sound pack",
      is: .soundPack),
    .init("Passwords and keys", "Through iCloud Keychain", systemImage: "key", said: "passwords and keys", is: .passwords),
  ]

  /// What the other apps keep there, beside an app's own `items`.
  static func others(than items: [VaultICloudItem]) -> [VaultICloudItem] {
    let own = Set(items.compactMap(\.kind))
    return all.filter { $0.kind.map { !own.contains($0) } ?? true }
  }

  /// "It keeps your servers, notes and accounts, encrypted on this device first."
  static func sentence(_ items: [VaultICloudItem]) -> String {
    func list(_ isSealed: Bool) -> String? {
      let said = items.filter { $0.isSealed == isSealed }.map(\.said)
      return said.isEmpty ? nil : said.formatted(.list(type: .and))
    }
    return [
      list(true).map { String(localized: "It keeps your \($0), encrypted on this device first.") },
      list(false).map { String(localized: "Your \($0) go there as they are.") },
    ].compactMap { $0 }.joined(separator: " ")
  }
}

/// Apple, for the Privacy pane (`KitPrivacyParties`) of an app that syncs: while iCloud is on, what the app keeps there.
/// Nothing where the platform has no iCloud.
///
/// ```swift
/// SettingsPane("Privacy", systemImage: "lock", hue: .green) {
///   KitPrivacyParties("Shell") { …; VaultICloudParty(keeps: items) }
/// }
/// .finds(VaultICloudParty.finds)
/// ```
///
/// `never` is a sentence about what doesn't go there; `pane` the id of the iCloud pane.
public struct VaultICloudParty: View {
  private let items: [VaultICloudItem]
  private let never: String?
  private let pane: String

  public init(keeps items: [VaultICloudItem], never: String? = nil, pane: String = "iCloud") {
    self.items = items
    self.never = never
    self.pane = pane
  }

  /// What the search finds of it.
  public static var finds: [KitFind] {
    VaultICloud.isSupported ? [.fact("Apple, for iCloud", words: "sync", systemImage: "icloud")] : []
  }

  public var body: some View {
    if VaultICloud.isSupported {
      let isOff = VaultICloudStatus.shared.isOff
      let why = [VaultICloudItem.sentence(items), never ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
      KitPrivacyParty(
        "Apple, for iCloud", systemImage: "icloud", when: isOff ? "Not now: iCloud is off." : "While iCloud is on.",
        why: isOff ? "What’s already there stays." : "\(why)"
      )
      .leads(to: pane)
    }
  }
}

/// What this app keeps in iCloud, then the rest folded.
private struct ICloudContents: View {
  let app: String
  let items: [VaultICloudItem]

  var body: some View {
    let others = VaultICloudItem.others(than: items)
    if items.isEmpty {
      KitFacts("What your apps keep there") { facts(others) }
    } else {
      KitFacts(VaultICloudStatus.shared.isOff ? "What \(app) keeps there when it’s on" : "What \(app) keeps there") {
        facts(items)
      }
      FormFold("What your other apps keep there", help: "\(others.count) more kinds", systemImage: "info.circle") {
        facts(others)
      }
    }
  }

  private func facts(_ items: [VaultICloudItem]) -> some View {
    ForEach(items) { KitFact($0.title, $0.help, systemImage: $0.systemImage) }
  }
}

/// The switch, in a card that asks before it turns iCloud off.
private struct ICloudSwitch: View {
  var title: LocalizedStringKey?
  var footer: LocalizedStringKey?
  @State private var status = VaultICloudStatus.shared
  @State private var isConfirming = false

  var body: some View {
    FormCard(title, footer: footer) {
      FormRow(
        "Use iCloud",
        help: status.isOff
          ? "Off in every v57 app on this device. What’s already in iCloud stays there"
          : "One switch for every v57 app on this device",
        systemImage: "icloud", hue: .blue
      ) {
        Toggle("Use iCloud", isOn: isOn)
          .toggleStyle(.kitSwitch)
          .kitLabelsHidden()
      }
      .failed(status.error == nil ? nil : String(localized: "Couldn’t change it."), why: status.error)
    }
    .kitConfirmation(
      "Turn off iCloud?", isPresented: $isConfirming,
      message: """
        Every v57 app on this device stops syncing through iCloud and iCloud Keychain. What’s already there \
        stays, and your other devices keep it.
        """,
      systemImage: "icloud.slash", confirm: "Turn Off"
    ) {
      withKitAnimation { status.setOff(true) }
    }
  }

  private var isOn: Binding<Bool> {
    Binding {
      !status.isOff
    } set: { on in
      if on {
        withKitAnimation { status.setOff(false) }
      } else {
        isConfirming = true
      }
    }
  }
}

/// The switch for iCloud (`VaultICloud`) as a card, for an app whose settings have no `VaultICloudPane` yet: one for every
/// v57 app on this device, since they share what syncs, so turning it off in one app turns it off in all of them. Where the
/// platform has no iCloud it says so.
///
/// ```swift
/// SettingsPane("Privacy", systemImage: "hand.raised", hue: .blue) { VaultICloudCard() }
/// ```
public struct VaultICloudCard: View {
  public init() {}

  public var body: some View {
    if VaultICloud.isSupported {
      ICloudSwitch(
        title: "iCloud",
        footer: VaultICloudStatus.shared.isOff
          ? "Nothing goes to iCloud from this device. Changes stay here, and go up if you turn it on again."
          : """
            Keeps your v57 data on your other devices, encrypted on this device first. Passwords and keys go through \
            iCloud Keychain.
            """)
    } else {
      FormCard("iCloud") {
        FormRow("Not on this device", help: "iCloud is only on Apple devices.", systemImage: "icloud.slash", hue: .gray)
      }
    }
  }
}
