import ComponentKit
import Foundation
import Observation
import SwiftUI
import VaultHub
import VaultKit
import VaultUI

/// What the sidebar opens.
nonisolated enum SidebarItem: Hashable, Sendable {
  case logins, cards, notes, hosts, databases, projects
  /// Documents: `DocumentScope.all`, `.inbox` or a collection's id.
  case documents(String)
  case folder(String)
  case location(String)
  case devices, hub, recoveryKey
  /// The SSH agent (the Mac only): lends a Secure Enclave key to ssh and git for a while.
  case sshAgent
  /// Settings, pushed from the root list's bar on iPhone and iPad (the Mac has its Settings window).
  case settings

  /// The item a `--select` launch argument names: `logins`, `hosts`, `folder:<name>`, `location:<name>`…
  init?(argument: String) {
    switch argument {
    case "logins": self = .logins
    case "cards": self = .cards
    case "notes": self = .notes
    case "hosts": self = .hosts
    case "databases": self = .databases
    case "projects": self = .projects
    case "devices": self = .devices
    case "hub": self = .hub
    case "recovery-key": self = .recoveryKey
    case "ssh-agent": self = .sshAgent
    case "settings": self = .settings
    case "documents": self = .documents(DocumentScope.all)
    case "inbox": self = .documents(DocumentScope.inbox)
    default:
      if argument.hasPrefix("folder:") {
        self = .folder(String(argument.dropFirst(7)))
      } else if argument.hasPrefix("documents:") {
        self = .documents(String(argument.dropFirst(10)))
      } else if argument.hasPrefix("location:") {
        self = .location(String(argument.dropFirst(9)))
      } else {
        return nil
      }
    }
  }
}

/// A sheet over the main window.
enum AppSheet: Identifiable, Hashable {
  case newItem(NewItemKind)
  /// Edit SSH Host for the host with this id.
  case editHost(String)
  /// Edit Login for the login with this id.
  case editLogin(String)
  case addRemote
  /// Sync a Folder: a folder on this device (nil) or the vault's folder with this id, through a remote.
  case syncFolder(String?)
  case decrypt(String)
  case share(String)
  case invite
  case addDevice
  case addHub
  case scanInvite
  /// The AutoFill extension's sheet over the demo logins (`--sheet autofill`, demo runs only): the extension itself
  /// opens from Safari's suggestion and reads the shared store.
  case autoFillPreview
  /// The share extension's sheet over two demo documents (`--sheet share-preview`, demo runs only): the extension
  /// itself opens from the share sheet and saves into the shared store.
  case sharePreview
  /// Add Document over the pages in `AppModel.documentImport` (none yet: the ways to add them).
  case addDocument
  /// Edit the document with this id.
  case editDocument(String)
  /// Share a Copy of the document with this id.
  case shareCopy(String)

  var id: Self { self }

  /// A sheet the iPhone shows from the bottom, half height first (the Decrypt sheet); the rest open full height.
  var isBottomSheet: Bool {
    if case .decrypt = self { return true }
    return false
  }
}

/// What the New sheet makes.
enum NewItemKind: String, CaseIterable, Hashable, Identifiable {
  case login, card, note, host, database, remote, folder
  var id: String { rawValue }
}

/// An account's side of the app: its vault (Personal's shared store, an account's, or the demo one), the folders and
/// the services that aren't built yet, and the selection and sheet of the windows showing it.
@MainActor
@Observable
final class AppModel {
  let vault: Vault
  /// Personal's vault (the demo one with `--demo`): devices' keys (`VaultDeviceKey`) are per device, the same for
  /// every account, and only Personal's store holds them.
  let deviceVault: Vault
  /// A demo vault in a temporary folder, with in-memory keys and secrets: screenshots and design checks, never the
  /// user's data.
  let isDemo: Bool
  let folders: FolderLibrary
  let remotes: any RemoteService
  let sharing: any SharingService
  let recovery: any RecoveryService
  /// The user's own Hubs (none until they add one).
  let hubs: any HubEngine

  /// What the sidebar opened; nothing at launch, so the main screen shows the welcome.
  var selection: SidebarItem? {
    didSet { if selection != oldValue { leavePages() } }
  }
  var sheet: AppSheet?
  /// Which login, host… each list has selected.
  var selectedLogin: String?
  var selectedCard: String?
  var selectedNote: String?
  var selectedHost: String?
  var selectedDatabase: String?
  var selectedProject: String?
  var selectedPerson: String?
  var selectedHubDevice: String?
  /// The document the library has selected, and the one opened large in its place (board 02).
  var selectedDocument: String?
  var openDocument: String?
  /// iPhone: the document pushed over the library and its details over that, or a login and the host it links.
  var pagePath: [PageRoute] = []
  /// iPhone: counts the times the pages pushed over a screen were left; each one pops itself then (`popsWithScreen`).
  private(set) var pagesLeft = 0
  /// Pages on their way into Add Document: scanned, imported, dropped or opened in Vault.
  var documentImport = DocumentImport()
  /// Files other apps opened in Vault, until they're read together
  @ObservationIgnored var sharedFiles: [URL] = []
  /// Shared documents being read now (`readSharedDocuments`), so two passes don't read one twice.
  var readingDocuments: Set<String> = []
  /// When iCloud last fetched (`Vault.lastSynced`: Personal's engine carries every account), never only a send; the demo
  /// sets its own.
  var lastSync: Date? {
    get { demoSync ?? vault.personalVault.lastSynced }
    set { demoSync = newValue }
  }
  private var demoSync: Date?
  /// Counts `open` calls: the iPhone shows the detail column again even when the item was selected already (a row
  /// tapped again after Back, a Save that opens its list).
  private(set) var openCount = 0

  init(vault: Vault, deviceVault: Vault? = nil, isDemo: Bool, folders: FolderLibrary, remotes: any RemoteService,
       sharing: any SharingService, recovery: any RecoveryService, hubs: any HubEngine) {
    self.vault = vault
    self.deviceVault = deviceVault ?? vault
    self.isDemo = isDemo
    self.folders = folders
    self.remotes = remotes
    self.sharing = sharing
    self.recovery = recovery
    self.hubs = hubs
  }

  /// The models windows showed in this process, by account id: Personal's (or the demo's) from `launch()`, an
  /// account's from the first window that shows it, kept so its Hubs and decrypted folders don't depend on a window.
  private static var models: [String: AppModel] = [:]
  #if (DEBUG || PERF_HOOKS) && os(macOS)
    private static var selectObserver: VaultChangeObserver?
  #endif

  /// Every account's model this process made.
  static var all: [AppModel] { Array(models.values) }

  /// The model for this launch, Personal's: the demo vault with `--demo`, the shared store otherwise.
  static func launch() -> AppModel {
    FilePreviewPage.removeLeftoverCopies()
    let model: AppModel
    if LaunchOptions.flag("--demo") {
      model = DemoVault.make()
    } else if let sandbox = sandboxDirectory {
      model = sandboxModel(sandbox)
    } else {
      let vault = Vault.shared
      // iCloud sync is on, unless the user turned it off in Settings ▸ Privacy: turning iCloud on for the Mac was the
      // consent. Remotes and Hub start off: a Hub connects only once the user adds it and turns it on for this device,
      // and even then not at launch: only once the user opens a screen that shows the Hubs (`HubEngine.connect`), so
      // nothing on the network is reached, and no Local Network prompt comes up, before the user asks (V-034).
      vault.startSync()
      VaultInterface.follow(vault)
      let hubs = HubDirectory(vault: vault)
      #if DEBUG
        // `--add-hub <ws address>`: adds a Hub and connects this device to it, for device tests without typing
        if let address = LaunchOptions.value("--add-hub") { _ = try? hubs.add(url: address) }
      #endif
      let sync = LiveFolderSync(vault: vault)
      model = AppModel(
        vault: vault, isDemo: false, folders: FolderLibrary(vault: vault, sync: sync),
        remotes: RemoteLibrary(vault: vault), sharing: PeopleLibrary(vault: vault, folderSync: sync),
        recovery: LiveRecovery(vault: vault), hubs: LiveHubs(directory: hubs))
      sync.deviceName = { [weak model] in model?.knownDeviceName($0) }
      moveSecrets()
    }
    model.applyLaunchOptions()
    models[VaultAccount.personal.id] = model
    #if (DEBUG || PERF_HOOKS) && os(macOS)
      // `notifyutil -p dev.v57.vault.debug.select` selects the item `/tmp/vault-select-<bundle id>.txt` names (a
      // `--select` argument): sidebar switches for performance runs, without clicks or accessibility lookups.
      selectObserver = VaultChangeObserver(name: "dev.v57.vault.debug.select") { [weak model] in
        Task { @MainActor in
          let url = URL(fileURLWithPath: "/tmp/vault-select-\(Bundle.main.bundleIdentifier ?? "app").txt")
          guard let model, let text = try? String(contentsOf: url, encoding: .utf8),
            let item = SidebarItem(argument: text.trimmingCharacters(in: .whitespacesAndNewlines))
          else { return }
          model.selection = model.resolve(item)
        }
      }
    #endif
    return model
  }

  /// `--sandbox <folder>` (Debug): an empty vault of its own in that folder, with keys, secrets and the identity in
  /// memory, live folder sync and remotes, no iCloud and no Hub. Two of them (a Mac and a simulator) test sharing a
  /// folder through a throwaway remote without touching the user's vault, keychain or iCloud. `--sandbox-device`
  /// names this device (default `sandbox-<name>`). Its keys go with the process, so each launch starts over: the store
  /// and sync state the last one left are removed (the synced files under `Folders` stay).
  static var sandboxDirectory: URL? {
    #if DEBUG
      LaunchOptions.value("--sandbox").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    #else
      nil
    #endif
  }

  static var isSandbox: Bool { sandboxDirectory != nil }

  private static func sandboxModel(_ directory: URL) -> AppModel {
    VaultSecrets.useInMemoryStore()
    VaultPersonalIdentity.useInMemoryStore()
    let keys = MemoryKeyProvider()
    let device = LaunchOptions.value("--sandbox-device") ?? "sandbox-" + KitDevice.name.lowercased().filter { $0.isLetter || $0.isNumber }
    for leftover in ["store", "FolderSync", "Decrypted"] {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(leftover))
    }
    do {
      let store = try VaultStore(directory: directory.appendingPathComponent("store"), keys: keys, deviceID: device, notifier: nil)
      let vault = Vault(store: store)
      let sync = LiveFolderSync(vault: vault, stateDirectory: directory.appendingPathComponent("FolderSync"))
      let model = AppModel(
        vault: vault, isDemo: false,
        folders: FolderLibrary(vault: vault, keys: keys, sync: sync, decryptedRoot: directory.appendingPathComponent("Decrypted")),
        remotes: RemoteLibrary(vault: vault, home: directory.appendingPathComponent("Folders")),
        sharing: PeopleLibrary(vault: vault, folderSync: sync), recovery: UnavailableRecovery(),
        hubs: LiveHubs(directory: HubDirectory(vault: vault)))
      sync.deviceName = { [weak model] in model?.knownDeviceName($0) }
      return model
    } catch {
      fatalError("The sandbox vault couldn't be made: \(error)")
    }
  }

  /// Moves what only Vault should read into its own keychain group (`VaultSecretMove`), then, with a recovery kit on, seals
  /// anything sealed elsewhere or changed while this app was closed. A device still on an old build keeps writing to the
  /// shared group, so this runs each time the app comes to the front, not just at launch.
  static func moveSecrets() {
    let stores = Vaults.shared.allAccounts.compactMap { Vaults.shared.vault(for: $0)?.store }
    guard let personal = Vaults.shared.personal.store else { return }
    Task.detached(priority: .utility) {
      let report = VaultSecretMove.forThisApp(stores: stores)?.run()
      if report?.isComplete == false {
        print("Vault: secrets not moved yet: \(report?.failed.count ?? 0) failed, \(report?.waiting ?? 0) waiting for their records")
      }
      // Documents and pages an older build or a device without the key wrote in plain fields (security audit M14).
      for store in stores { _ = try? store.sealDocuments() }
      _ = try? VaultRecovery(store: personal).wrapMissing()
      // What the share extension left, sealed to this device's drop key.
      if let key = try? VaultIncoming.vaultKey() {
        let incoming = VaultIncoming()
        try? incoming.publish(key)
        _ = incoming.collect(with: key) { files in _ = try personal.addSharedFiles(files) }
      }
    }
  }

  /// The model of the account a window shows (`VaultAccountScope`'s vault): Personal's from `launch()`, an account's
  /// made on first use with its own folders (sealed with the shared vault keys), remotes, people and Hubs (connected
  /// once a screen shows them, as Personal's). Call it outside a view's body.
  static func model(for vault: Vault) -> AppModel {
    if let model = models[vault.accountID] { return model }
    let personal = models[VaultAccount.personal.id]
    let hubs = HubDirectory(vault: vault)
    let sync = LiveFolderSync(vault: vault)
    let model = AppModel(
      vault: vault, deviceVault: personal?.vault ?? Vaults.shared.personal, isDemo: false,
      folders: FolderLibrary(vault: vault, sync: sync),
      remotes: RemoteLibrary(vault: vault), sharing: PeopleLibrary(vault: vault, folderSync: sync),
      recovery: personal?.recovery ?? LiveRecovery(vault: Vaults.shared.personal), hubs: LiveHubs(directory: hubs))
    sync.deviceName = { [weak model] in model?.knownDeviceName($0) }
    model.applyLaunchOptions()
    models[vault.accountID] = model
    return model
  }

  /// Drops the models of accounts deleted here or on another device: their Hubs disconnect and their decrypted
  /// folders lock.
  static func dropDeletedAccounts() {
    for (id, model) in models where id != VaultAccount.personal.id && Vaults.shared.account(id: id) == nil {
      model.folders.lockAll()
      (model.hubs as? LiveHubs)?.directory.stop()
      models[id] = nil
    }
  }

  /// `--select <item>`, `--login <title>`, `--host <name>`, `--person <name>`, `--sheet <name>` (new-login, add-remote, decrypt, share, scan, autofill; DEBUG and screenshots).
  func applyLaunchOptions() {
    if let item = LaunchOptions.value("--select").flatMap(SidebarItem.init(argument:)) {
      selection = resolve(item)
    }
    if let title = LaunchOptions.value("--login") {
      selectedLogin = vault.logins.first { $0.title == title }?.id
    }
    if let name = LaunchOptions.value("--host") {
      selectedHost = vault.hosts.first { $0.displayName == name }?.id
    }
    if let name = LaunchOptions.value("--person") {
      selectedPerson = sharing.people.first { $0.name == name }?.id
    }
    // `--document <title>` selects it, `--open-document` opens it large (`--full-screen`: its pages on black).
    if let title = LaunchOptions.value("--document") {
      selectedDocument = vault.documents.first { $0.displayName(kinds: vault.documentKinds) == title }?.id
      if LaunchOptions.flag("--open-document") { openDocument = selectedDocument }
    }
    switch LaunchOptions.value("--sheet") {
    case "new-login": sheet = .newItem(.login)
    case "new-note": sheet = .newItem(.note)
    case "edit-host": if let id = selectedHost { sheet = .editHost(id) }
    case "add-remote": sheet = .addRemote
    case "sync-folder": sheet = .syncFolder(nil)
    case "decrypt": if case .folder(let id) = selection { sheet = .decrypt(id) }
    case "share": if case .folder(let id) = selection { sheet = .share(id) }
    case "scan": sheet = .scanInvite
    case "add-hub": sheet = .addHub
    case "autofill": if isDemo { sheet = .autoFillPreview }
    case "share-preview": if isDemo { sheet = .sharePreview }
    case "add-document": sheet = .addDocument
    case "share-copy": if let id = selectedDocument { sheet = .shareCopy(id) }
    case "edit-document": if let id = selectedDocument { sheet = .editDocument(id) }
    default: break
    }
    // `--import <path>` (demo only): the file as if it was opened in Vault.
    if isDemo, let path = LaunchOptions.value("--import") { importDocuments([URL(fileURLWithPath: path)]) }
    #if os(macOS)
      // `--agent-on <seconds>` (demo only, 0 = until turned off): the SSH agent on, as if a length was picked.
      if isDemo, let seconds = LaunchOptions.value("--agent-on").flatMap(Int.init) {
        Task { await VaultSSHAgent.shared.turnOn(for: VaultSSHAgent.Length(rawValue: seconds)) }
      }
    #endif
    if selectedLogin == nil { selectedLogin = vault.logins.first { $0.favorite }?.id ?? vault.logins.first?.id }
    if selectedHost == nil { selectedHost = vault.hosts.first?.id }
    if selectedDatabase == nil { selectedDatabase = vault.databases.first?.id }
    if selectedPerson == nil { selectedPerson = sharing.people.first?.id }
    if let name = LaunchOptions.value("--hub-device") {
      selectedHubDevice = hubs.hubs.flatMap(\.devices).first { $0.name == name }?.id
    }
    if selectedHubDevice == nil {
      selectedHubDevice = hubs.hubs.flatMap(\.members).first { $0.id != hubs.identity?.id }?.id
    }
  }

  /// Folder and location arguments name them; the selection holds their ids.
  private func resolve(_ item: SidebarItem) -> SidebarItem {
    switch item {
    case .folder(let name): .folder(folders.folders.first { $0.name == name }?.id ?? name)
    case .location(let name): .location(remotes.locations.first { $0.name == name }?.id ?? name)
    case .documents(let name):
      .documents(vault.documentCollections.first { $0.name.lowercased() == name.lowercased() }?.id ?? name)
    default: item
    }
  }

  /// The system’s background turn (iPhone and iPad): sync iCloud (one engine carries every account) and check the
  /// remotes every account's folders use, then ask for the next turn while remote checks are on.
  static func refreshInBackground() async {
    for model in all {
      model.syncNow()
      await model.folders.syncAll()
    }
    scheduleBackgroundRefresh()
  }

  /// Asks the system for the next background turn, as often as Settings' "Check remotes" says.
  static func scheduleBackgroundRefresh() {
    let minutes = UserDefaults.standard.object(forKey: "remoteCheckMinutes") as? Int ?? 5
    if all.contains(where: { $0.folders.folders.contains { $0.record.remoteID != nil } }) {
      VaultBackgroundRefresh.schedule(after: TimeInterval(max(15, minutes) * 60))
    } else {
      VaultBackgroundRefresh.cancel()
    }
  }

  func syncNow() {
    vault.sync?.syncNow()
    folders.checkRemotes()
  }

  /// Opens an item: selects it, and on iPhone shows its screen even when it was selected already.
  func open(_ item: SidebarItem) {
    selection = item
    openCount += 1
  }

  /// Opens a screen from a link in a page that may be pushed over that same screen (a login's host, back to a login).
  func show(_ item: SidebarItem) {
    if selection == item { leavePages() } else { selection = item }
  }

  /// iPhone: back to the screen itself. Its pages hid the screen a link in them had opened.
  private func leavePages() {
    pagePath = []
    pagesLeft += 1
  }

  // MARK: Counts

  var itemCount: Int {
    vault.logins.count + vault.cards.count + notes.count + vault.hosts.count + vault.databases.count
      + vault.projects.count
  }

  /// The notes, read again only when the store changed: each read decrypts every note, and the sidebar asked three
  /// times on each update. Reads the vault's observable revision, so the sidebar's counts and the Notes list follow a
  /// save and a note that synced in (V-035).
  var notes: [VaultNote] {
    guard let store = vault.store else { return [] }
    let revision = vault.revision
    if let cached = notesCache, cached.revision == revision { return cached.notes }
    let notes = (try? store.records(VaultNote.self)) ?? []
    notesCache = (revision, notes)
    return notes
  }

  @ObservationIgnored private var notesCache: (revision: Int64, notes: [VaultNote])?

  /// Devices that published a key: this one and the others.
  var devices: [VaultDeviceKey] { deviceVault.deviceKeys.filter { $0.id == vault.deviceID } + otherDevices }

  var thisDevice: VaultDeviceKey? { deviceVault.deviceKeys.first { $0.id == vault.deviceID } }

  var otherDevices: [VaultDeviceKey] { deviceVault.deviceKeys.filter { $0.id != vault.deviceID } }

  /// The name of the device that wrote a change.
  func deviceName(_ id: String) -> String { knownDeviceName(id) ?? String(localized: "Another device") }

  /// The name of one of the user's devices, nil for anyone else's.
  func knownDeviceName(_ id: String) -> String? {
    deviceVault.deviceKeys.first { $0.id == id }?.deviceName ?? (id == vault.deviceID ? KitDevice.name : nil)
  }

  /// Whether the vault syncs through iCloud, as the status lines say. The demo claims it only where iCloud exists.
  var syncsThroughICloud: Bool { vault.sync?.isRunning == true || (isDemo && VaultICloud.isSupported) }

  /// "iCloud · 3 devices", the sidebar's status.
  var cloudSummary: String {
    syncsThroughICloud
      ? String(localized: "iCloud · \(devices.count.devicesLabel)") : String(localized: "On this \(KitDevice.name)")
  }

  /// Whether passwords, cards and codes go to iCloud Keychain: not while iCloud is off on this device, when they stay
  /// in its own keychain (`VaultKeychain`'s offline twin) and nothing syncs (V-012).
  var keepsSecretsInICloud: Bool { VaultICloud.isSupported && (isDemo || !VaultICloudStatus.shared.isOff) }

  /// Where passwords, cards and codes are kept, for a card's meta: "iCloud Keychain", "this iPhone's keychain", or off
  /// Apple platforms the system's store ("Credential Manager", "Your login keyring").
  var secretsPlace: String {
    if VaultSecrets.placeName != nil { return keysPlaceTitle }
    return keepsSecretsInICloud ? String(localized: "iCloud Keychain") : String(localized: "this \(ThisDevice.word)’s keychain")
  }

  /// Where this device keeps the vault's keys, inside a sentence: iCloud Keychain on Apple platforms, the system's
  /// store elsewhere ("your login keyring").
  var keysPlace: String { VaultSecrets.placeName ?? String(localized: "iCloud Keychain") }

  /// `keysPlace` on its own, as a value or a meta: "Your login keyring".
  var keysPlaceTitle: String { keysPlace.prefix(1).uppercased() + keysPlace.dropFirst() }

  /// "synced 3 min ago" at `now`: a view showing it redraws on `RelativeTimeSchedule(lastSync)`, or it keeps the text
  /// of its last draw (V-042)
  func syncedLine(now: Date = .now) -> String {
    if !keepsSecretsInICloud { return String(localized: "on this \(ThisDevice.word)") }
    guard let lastSync else { return isDemo ? String(localized: "synced 1 min ago") : String(localized: "not synced yet") }
    return String(localized: "synced \(RelativeTime.short(lastSync, now: now))")
  }
}

/// Short relative times the design writes ("1 min ago", "3 min ago", "just now").
enum RelativeTime {
  static func short(_ date: Date, now: Date = .now) -> String {
    let seconds = Int(now.timeIntervalSince(date))
    if seconds < 45 { return String(localized: "just now") }
    if seconds < 3600 { return String(localized: "\(max(1, seconds / 60)) min ago") }
    if seconds < 86400 { return String(localized: "\(seconds / 3600) hr ago") }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  /// "Oct 12", "Today", "Yesterday".
  static func day(_ date: Date, now: Date = .now) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
      return String(localized: "Yesterday")
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  /// "seen today", "seen yesterday", "seen Oct 12": each its own phrase, so a translation doesn't lowercase a day.
  static func seen(_ date: Date, now: Date = .now) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) { return String(localized: "seen today") }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
      return String(localized: "seen yesterday")
    }
    return String(localized: "seen \(date.formatted(.dateTime.month(.abbreviated).day()))")
  }
}

/// Launch arguments (`--demo`, `--select logins`…), read once.
enum LaunchOptions {
  /// `--push` (iPhone): the screen also pushes its selected item (a login's, host's or person's page).
  static var pushes: Bool { flag("--push") }

  nonisolated(unsafe) static var arguments = ProcessInfo.processInfo.arguments

  static func flag(_ name: String) -> Bool { arguments.contains(name) }

  /// `--dark` or `--light` (design checks); nil follows the system.
  static var colorScheme: ColorScheme? { flag("--dark") ? .dark : flag("--light") ? .light : nil }

  static func value(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
  }
}
