import ComponentKit
import SwiftUI
import VaultKit

/// Settings ▸ Devices, the same in every app, as the pane of a `KitSettings`: the user's devices, this one's name and, on
/// the Mac, which of them may sign in to it over SSH (`VaultRemoteSettings`).
///
/// ```swift
/// VaultDevicesPane()
/// ```
///
/// Its id is "Devices" unless given.
public struct VaultDevicesPane: View {
  private let vaults: Vaults
  private let section: LocalizedStringKey?
  private let id: String?
  #if os(macOS)
    private let keys: VaultAuthorizedKeys

    /// `keys` is who may sign in to this Mac (`~/.ssh/authorized_keys`).
    public init(
      vaults: Vaults = .shared, keys: VaultAuthorizedKeys = .user, section: LocalizedStringKey? = "v57", id: String? = nil
    ) {
      self.vaults = vaults
      self.keys = keys
      self.section = section
      self.id = id
    }
  #else
    public init(vaults: Vaults = .shared, section: LocalizedStringKey? = "v57", id: String? = nil) {
      self.vaults = vaults
      self.section = section
      self.id = id
    }
  #endif

  public var body: some View {
    SettingsPane("Devices", systemImage: "laptopcomputer", hue: .teal, section: section, id: id) {
      #if os(macOS)
        VaultRemoteSettings(vaults: vaults, keys: keys)
      #else
        VaultRemoteSettings(vaults: vaults)
      #endif
    }
    .words("remote ssh sign in computer")
    .finds(finds)
    #if os(macOS)
      .task { await ThisMacLogin.shared.check() }  // whether password login is there to be found
    #endif
  }

  private var finds: [KitFind] {
    var finds = Self.finds(devices: vaults.personal.deviceKeys)
    #if os(macOS)
      finds += VaultRemoteSettings.finds
    #endif
    return finds
  }

  static func finds(devices: [VaultDeviceKey]) -> [KitFind] {
    devices.map {
      KitFind(
        "\($0.deviceName)", words: "rename remove lost stolen computer", group: "Your devices",
        systemImage: $0.systemImage, hue: .blue)
    }
  }
}

/// The user's devices, the same in every app: this one first, with Rename…, then the others. Their menu (and the row's
/// context menu) has Rename…, Remove… (`Vaults.removeDevice`) for one they don't use any more, such as a Mac before its
/// reinstall, and Lost Device… (`VaultLostDeviceSheet`) for one they lost. Devices taken out that way are listed as not
/// trusted. `VaultDevicesPane` shows it, on the Mac with a switch on each device (`control`).
///
/// ```swift
/// VaultDevicesSettings()
/// VaultDevicesSettings(note: "Turn on the devices that can sign in.") { device in Toggle(…) }
/// ```
public struct VaultDevicesSettings<Control: View>: View {
  @State private var vaults: Vaults
  @State private var renaming: VaultDeviceKey?
  /// This device, while it isn't in the vault.
  @State private var renamingUnlisted = false
  @State private var removing: VaultDeviceKey?
  @State private var lost: VaultDeviceKey?
  @State private var trusting: VaultRevokedDevice?
  /// The accounts' vaults, opened outside the body (opening one writes `Vaults` state).
  @State private var opened: [Vault] = []
  private let note: String?
  /// What `control` says, over its column.
  private let controlTitle: LocalizedStringKey?
  @ViewBuilder private let control: (VaultDeviceKey) -> Control

  /// - Parameters:
  ///   - note: what the card's footer says first, about `control`.
  ///   - control: a row's trailing control.
  public init(
    vaults: Vaults = .shared, note: String? = nil, @ViewBuilder control: @escaping (VaultDeviceKey) -> Control
  ) {
    _vaults = State(initialValue: vaults)
    self.note = note
    self.controlTitle = nil
    self.control = control
  }

  /// With `controlTitle` over the column of controls.
  init(
    vaults: Vaults, controlTitle: LocalizedStringKey?, @ViewBuilder control: @escaping (VaultDeviceKey) -> Control
  ) {
    _vaults = State(initialValue: vaults)
    self.note = nil
    self.controlTitle = controlTitle
    self.control = control
  }

  /// The devices live in the Personal vault.
  private var vault: Vault { vaults.personal }
  /// This device first, then the others by name.
  private var devices: [VaultDeviceKey] {
    vault.deviceKeys.filter { $0.id == vault.deviceID } + vault.deviceKeys.filter { $0.id != vault.deviceID }
  }

  private var hasOthers: Bool { devices.contains { $0.id != vault.deviceID } }

  /// The app's note, then the card's own sentence, localized here since they're joined.
  private var footer: String {
    let own = hasOthers
      ? String(localized: "If one is lost or stolen, use Lost Device. Remove only takes it off the list.")
      : String(localized: "Your other devices show up here once a v57 app runs on them.")
    return [hasOthers ? note : nil, own].compactMap { $0 }.joined(separator: " ")
  }

  public var body: some View {
    FormCard("Your devices", footer: "\(footer)") {
      ForEach(devices) { row($0) }
      if devices.isEmpty { unlisted }
    }
    .note(hasOthers ? controlTitle : nil)
    if !vault.revokedDevices.isEmpty {
      FormCard(
        "Not trusted", footer: "Your apps ignore them, and your Macs don’t let them in."
      ) {
        ForEach(vault.revokedDevices) { device in
          FormRow(device.name, help: notTrustedDetails(device), systemImage: "exclamationmark.shield", hue: .red) {
            Button("Trust Again…") { trusting = device }.buttonStyle(.kit)
          }
        }
      }
    }
    if let error = vault.error {
      Text(error).kitFont(.caption).foregroundStyle(Hue.red.text)
    }
    Color.clear
      .frame(height: 0)
      .onChange(of: vaults.allAccounts, initial: true) {
        opened = vaults.allAccounts.compactMap { vaults.vault(for: $0) }
      }
      .kitSheet(item: $renaming) { VaultDeviceNameSheet(vault: vault, device: $0) }
      .kitSheet(isPresented: $renamingUnlisted) { VaultDeviceNameSheet(vault: vault) }
      .kitSheet(item: $lost) { VaultLostDeviceSheet(device: $0, vaults: vaults) }
      .kitConfirmation(
        "Trust \(trusting?.name ?? String(localized: "this device")) again?",
        isPresented: Binding { trusting != nil } set: { if !$0 { trusting = nil } },
        message: "It comes back the next time a v57 app runs on it. Do this only if you have it back.",
        systemImage: "checkmark.shield", confirm: "Trust Again"
      ) { [trusting] in
        if let trusting { vaults.trustAgain(trusting) }
      }
      .kitConfirmation(
        "Remove \(removing?.deviceName ?? String(localized: "this device"))?",
        isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
        message: "\(removing.map(message) ?? "")", systemImage: "trash", confirm: "Remove"
      ) { [removing] in
        // The confirmation clears `removing` before it runs this.
        if let removing { vaults.removeDevice(removing.id) }
      }
  }

  /// This device before it is in the vault (it has no key yet, or the vault didn't open): the card is never empty.
  private var unlisted: some View {
    FormRow(VaultDevice.name, help: String(localized: "This \(KitDevice.name)"), systemImage: KitDevice.systemImage, hue: .blue) {
      Button("Rename…") { renamingUnlisted = true }.buttonStyle(.kit)
    }
  }

  private func row(_ device: VaultDeviceKey) -> some View {
    let isThis = device.id == vault.deviceID
    return FormRow(device.deviceName, help: details(device), systemImage: device.systemImage, hue: .blue) {
      HStack(spacing: 8) {
        control(device)
        if isThis {
          Button("Rename…") { renaming = device }.buttonStyle(.kit)
        } else {
          RowMenu("\(device.deviceName)") { actions(device) }
        }
      }
    }
    .contentShape(Rectangle())
    .kitContextMenu {
      if isThis { Button("Rename…", systemImage: "pencil") { renaming = device } } else { actions(device) }
    }
  }

  @ViewBuilder private func actions(_ device: VaultDeviceKey) -> some View {
    Button("Rename…", systemImage: "pencil") { renaming = device }
    Divider()
    Button("Lost Device…", systemImage: "exclamationmark.shield") { lost = device }
      .kitMenuPreview(VaultLostDeviceSheet.menuPreview(device.deviceName))
    Button("Remove…", systemImage: "trash", role: .destructive) { removing = device }
  }

  private func message(_ device: VaultDeviceKey) -> String {
    let onHub = vault.hubHosts.contains { vault.vaultDevice(of: $0) == device.id }
    let message = String(localized: """
      It goes from every v57 app and can’t sign in to your Macs any more. Projects only on it go too, unless their \
      folders are on this \(KitDevice.name). This doesn’t cut it off: it keeps the keys and passwords it has, and if \
      it still runs a v57 app, it comes back when that app opens. For one that’s lost or stolen, use Lost Device.
      """)
    return onHub ? message + " " + String(localized: "Its Hub keeps listing it until you remove it there.") : message
  }

  private func notTrustedDetails(_ device: VaultRevokedDevice) -> String {
    let hasKey = vault.untrustedDeviceKeys.contains { $0.id == device.deviceID }
    return hasKey ? String(localized: "It has published itself since. It’s ignored.") : String(localized: "It hasn’t been heard from since.")
  }

  /// "This Mac · macOS · 77 projects".
  private func details(_ device: VaultDeviceKey) -> String {
    let projects = opened.reduce(0) { count, vault in count + vault.projects.filter { $0.paths[device.id] != nil }.count }
    return [
      device.id == vault.deviceID ? String(localized: "This \(KitDevice.name)") : nil,
      device.platform == "custom" ? nil : device.systemName,
      projects == 0 ? nil : String(localized: "\(projects) projects"),
    ].compactMap { $0 }.joined(separator: " · ")
  }
}

extension VaultDevicesSettings where Control == EmptyView {
  /// The devices with nothing at the end of their rows.
  public init(vaults: Vaults = .shared) {
    self.init(vaults: vaults) { _ in EmptyView() }
  }
}

extension VaultDeviceKey {
  /// The device's symbol.
  var systemImage: String {
    let name = deviceName.lowercased()
    if platform == "iOS" { return model.map { $0 == "iPhone" } ?? name.contains("iphone") ? "iphone" : "ipad" }
    if name.contains("macbook") { return "laptopcomputer" }
    if platform == "windows" || platform == "linux" { return "pc" }
    return "desktopcomputer"
  }
}
