import ComponentKit
import SwiftUI
import VaultKit

/// Settings ▸ Accounts, the same in every app, as the pane of a `KitSettings`: a card per account (Personal first) with
/// the name and email the user goes by in it and its Apple developer teams, and New Account…. The device's own name is in
/// `VaultDevicesPane`.
///
/// ```swift
/// KitSettings(selection: $pane) {
///   …
///   VaultAccountsPane()
///   VaultDevicesPane()
///   VaultICloudPane("Shell", keeps: items)
/// }
/// ```
///
/// Its id is "Accounts" unless given, for what opens the settings at it (Manage Accounts…).
public struct VaultAccountsPane: View {
  private let vaults: Vaults
  private let section: LocalizedStringKey?
  private let id: String?

  public init(vaults: Vaults = .shared, section: LocalizedStringKey? = "v57", id: String? = nil) {
    self.vaults = vaults
    self.section = section
    self.id = id
  }

  public var body: some View {
    SettingsPane("Accounts", systemImage: "person.2", hue: .indigo, section: section, id: id) {
      VaultAccountsSettings(vaults: vaults, showsDevice: false)
    }
    .words("vault client work team")
    .finds(Self.finds(vaults))
  }

  static func finds(_ vaults: Vaults) -> [KitFind] {
    vaults.allAccounts.map { account in
      KitFind("\(account.name)", words: "account delete edit", systemImage: account.systemImage, hue: account.hue)
    } + [
      KitFind("Your name", words: "email author commits signature", systemImage: "person.text.rectangle", hue: .gray),
      KitFind("Apple teams", words: "developer signing certificate", systemImage: "person.badge.key", hue: .gray),
      KitFind("New Account…", words: "add create", systemImage: "plus", hue: .gray),
    ]
  }
}

extension VaultAccount {
  var systemImage: String { isPersonal ? "person.crop.circle" : "building.2" }
}

/// What `VaultAccountsPane` shows, for an app that puts it in a pane of its own or in a sheet (`VaultAccountsSheet`): this
/// device's name, then the accounts.
///
/// ```swift
/// SettingsPane("Accounts", systemImage: "person.2", hue: .indigo, section: "v57") { VaultAccountsSettings() }
/// ```
public struct VaultAccountsSettings: View {
  @State private var vaults: Vaults
  @Environment(\.kitIdiom) private var idiom
  @State private var creating = false
  @State private var editing: VaultAccount?
  @State private var deleting: VaultAccount?
  @State private var addingTeamTo: VaultAccount?
  @State private var removingTeam: AccountTeam?
  @State private var naming: VaultAccount?
  @State private var renamingDevice = false
  /// The accounts' vaults, opened outside the body (opening one writes `Vaults` state).
  @State private var opened: [String: Vault] = [:]

  private let showsDevice: Bool

  /// `showsDevice: false` leaves the device's name to the Devices pane.
  public init(vaults: Vaults = .shared, showsDevice: Bool = true) {
    _vaults = State(initialValue: vaults)
    self.showsDevice = showsDevice
  }

  public var body: some View {
    if showsDevice {
      FormCard("This \(KitDevice.name)") {
        FormRow(
          "\(VaultDevice.name)", help: "Its name on your Hub, its SSH key and the servers that let it in",
          systemImage: KitDevice.systemImage, hue: .gray
        ) {
          Button("Rename…") { renamingDevice = true }.buttonStyle(.kit)
        }
      }
    }
    ForEach(vaults.allAccounts) { account in
      // The shortcuts only where there's a keyboard to press them on (the Mac, an iPad with one connected).
      FormCard(
        footer: !account.isPersonal ? nil : KitDevice.hasKeyboard
          ? "Always here. A window shows one account; ⌃⌘1 to ⌃⌘9 switch."
          : idiom == .phone ? "Always here. One account is shown at a time." : "Always here. A window shows one account."
      ) {
        accountRow(account)
        profileRow(account)
        if let vault = opened[account.id] {
          ForEach(vault.appleTeams) { team in
            FormRow("\(team.name.isEmpty ? team.teamID : team.name)", help: "Apple team \(team.teamID)",
                    systemImage: "apple.logo", hue: .gray) {
              Button("Remove…", role: .destructive) { removingTeam = AccountTeam(account: account, team: team) }
                .buttonStyle(.kit)
            }
          }
        }
        FormRow("Apple teams", help: "This account’s keys sign the projects of these teams",
                systemImage: "person.badge.key", hue: .gray) {
          Button("Add…") { addingTeamTo = account }.buttonStyle(.kit)
        }
      }
    }
    HStack {
      Spacer()
      Button("New Account…", systemImage: "plus") { creating = true }.buttonStyle(.kit).kitFindable("New Account…")
    }
    if let error = vaults.error {
      Text(error).font(.callout).foregroundStyle(Hue.red.text)
    }
    Color.clear
      .frame(height: 0)
      .onChange(of: vaults.allAccounts, initial: true) {
        opened = Dictionary(uniqueKeysWithValues: vaults.allAccounts.compactMap { account in
          vaults.vault(for: account).map { (account.id, $0) }
        })
      }
      .kitSheet(isPresented: $creating) { VaultAccountSheet(account: nil) }
      .kitSheet(item: $editing) { VaultAccountSheet(account: $0) }
      .kitSheet(item: $naming) { VaultProfileSheet(account: $0, vaults: vaults) }
      .kitSheet(isPresented: $renamingDevice) { VaultDeviceNameSheet(vault: vaults.personal) }
      .kitSheet(item: $addingTeamTo) { account in
        VaultAppleTeamSheet(vault: opened[account.id])
      }
      .kitConfirmation(
        "Remove \(removingTeam?.name ?? "")?",
        isPresented: Binding { removingTeam != nil } set: { if !$0 { removingTeam = nil } },
        message: """
          \(removingTeam?.account.name ?? "")’s keys no longer sign and upload this team’s projects. You can add it again.
          """,
        systemImage: "apple.logo", confirm: "Remove"
      ) { [removingTeam] in
        if let removingTeam { opened[removingTeam.account.id]?.delete(removingTeam.team) }
      }
      .kitConfirmation(
        "Delete \(deleting?.name ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
        message: "Its projects, hosts, passwords and settings are deleted on every device. Personal keeps everything.",
        systemImage: "trash", confirm: "Delete"
      ) {
        guard let account = deleting else { return }
        Task {
          do { try await vaults.delete(account) } catch { vaults.error = error.localizedDescription }
        }
      }
  }

  /// The account's name and what it holds, with Edit… and Delete… in the menu at its end.
  private func accountRow(_ account: VaultAccount) -> some View {
    let vault = opened[account.id]
    let projects = vault?.projects.count ?? 0
    let hosts = vault?.hosts.count ?? 0
    return FormRow(
      "\(account.name)", help: "\(projects) projects · \(String(localized: "\(hosts) hosts"))",
      systemImage: account.systemImage, hue: account.hue
    ) {
      if !account.isPersonal {
        RowMenu("\(account.name)") {
          Button("Edit…", systemImage: "pencil") { editing = account }
          Divider()
          Button("Delete…", systemImage: "trash", role: .destructive) { deleting = account }
        }
      }
    }
  }

  private func profileRow(_ account: VaultAccount) -> some View {
    let profile = vaults.profile(for: account)
    let help: LocalizedStringKey =
      if let signature = profile.signature { "\(signature)" } else if profile.name.isEmpty {
        "Not set: the first app that needs them asks"
      } else {
        "\(profile.name), no email yet"
      }
    return FormRow("Your name", help: help, systemImage: "person.text.rectangle", hue: .gray) {
      Button(profile.isComplete ? "Edit…" : "Set…") { naming = account }.buttonStyle(.kit)
    }
  }
}

/// A team to take out of an account.
private struct AccountTeam {
  let account: VaultAccount
  let team: VaultAppleTeam

  var name: String { team.name.isEmpty ? team.teamID : team.name }
}

/// The ⋯ at a row's end: what can be done with what the row stands for. `name` is the row's, for VoiceOver.
struct RowMenu<Content: View>: View {
  private let name: LocalizedStringKey
  private let content: Content

  init(_ name: LocalizedStringKey, @ViewBuilder content: () -> Content) {
    self.name = name
    self.content = content()
  }

  var body: some View {
    KitMenuButton("More", systemImage: "ellipsis", style: .button) { content }
      .labelStyle(.iconOnly)
      .buttonStyle(.kit)
      .accessibilityHint(name)
  }
}

/// Adds an Apple developer team to an account: its ten-character id and a name.
struct VaultAppleTeamSheet: View {
  var vault: Vault?
  @Environment(\.kitDismiss) private var dismiss
  @State private var teamID = ""
  @State private var name = ""

  private var id: String { teamID.trimmingCharacters(in: .whitespaces).uppercased() }
  private var isValid: Bool { id.count == 10 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }

  var body: some View {
    KitSheet(
      title: "Add Apple Team", meta: "The DEVELOPMENT_TEAM of the projects this account signs and uploads.",
      systemImage: "apple.logo", hue: .gray
    ) {
      FormCard {
        FormRow("Team ID", help: "Ten letters and digits, in the developer account's Membership", systemImage: "number",
                error: !teamID.isEmpty && !isValid ? "Not a team id" : nil, field: TextField("ABCDE12345", text: $teamID).kitTextContent(.verbatim))
        FormRow("Name", help: "As Apple shows it", systemImage: "character.cursor.ibeam",
                field: TextField("Acme Studio Ltd", text: $name))
      }
    } footer: {
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      Button("Add") {
        vault?.save(VaultAppleTeam(teamID: id, name: name.trimmingCharacters(in: .whitespaces)))
        dismiss()
      }
      .buttonStyle(.kitPrimary)
      .keyboardShortcut(.defaultAction)
      .disabled(!isValid || vault == nil)
    }
  }
}

/// Settings ▸ Accounts as a sheet, for apps whose settings aren't a `KitSettings` window (`VaultAccountScope` shows
/// it for Manage Accounts… when the app passes no `manage:`).
///
/// ```swift
/// .kitSheet(isPresented: $managingAccounts) { VaultAccountsSheet() }
/// ```
public struct VaultAccountsSheet: View {
  @Environment(\.kitDismiss) private var dismiss

  public init() {}

  public var body: some View {
    KitSheet(
      title: "Accounts", meta: "Each a vault of its own beside Personal, in every v57 app.", systemImage: "person.2",
      hue: .indigo, width: 560, onClose: { dismiss() }
    ) {
      VStack(alignment: .leading, spacing: 18) { VaultAccountsSettings() }
    }
  }
}
