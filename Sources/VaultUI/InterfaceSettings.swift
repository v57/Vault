import ComponentKit
import Observation
import SwiftUI
import VaultKit

/// Keeps how the interface sounds and moves (`KitInterface`) the same in every v57 app: the sound pack on all the user's
/// devices, the rest in the apps of this one. The choices are made in ComponentKit's `KitInterfaceSettings`; ComponentKit
/// itself knows nothing of the vault. Call it once, where the app opens its vault:
///
/// ```swift
/// VaultInterface.follow(.shared)
/// ```
@MainActor
public enum VaultInterface {
  private static var link: VaultInterfaceLink?

  public static func follow(_ vault: Vault = .shared) {
    let vault = vault.personalVault
    guard link?.vault !== vault else { return }
    link = VaultInterfaceLink(vault: vault, interface: .shared)
  }
}

/// A vault and an interface that tell each other what was chosen.
@MainActor
final class VaultInterfaceLink {
  let vault: Vault
  let interface: KitInterface

  init(vault: Vault, interface: KitInterface) {
    self.vault = vault
    self.interface = interface
    interface.onChange = { [weak self] in self?.save($0) }
    watch()
  }

  /// Takes what the vault says now, and again each time it changes: another app chose, or another device synced.
  private func watch() {
    let settings = withObservationTracking {
      vault.interfaceSettings
    } onChange: { [weak self] in
      Task { @MainActor in self?.watch() }
    }
    guard let settings else { return }
    interface.follow {
      if let pack = settings.soundPack { interface.soundPackID = pack }
      guard let id = vault.store?.deviceID, let own = settings.devices[id] else { return }
      if let playsSounds = own.playsSounds { interface.playsSounds = playsSounds }
      if let amount = own.soundAmount.flatMap({ KitSoundAmount(rawValue: $0) }), amount != .off { interface.soundAmount = amount }
      if let volume = own.soundVolume { interface.soundVolume = min(1, max(0, Double(volume) / 100)) }
      if let animates = own.animates { interface.animates = animates }
    }
  }

  private func save(_ choices: Set<KitInterface.Choice>) {
    vault.perform { [interface] store in
      // As the store has it now: another app may have chosen something else meanwhile.
      var settings =
        try store.record(VaultInterfaceSettings.self, id: VaultInterfaceSettings.recordID) ?? VaultInterfaceSettings()
      var own = settings.devices[store.deviceID] ?? VaultInterfaceSettings.Device()
      for choice in choices {
        switch choice {
        case .sounds: own.playsSounds = interface.playsSounds
        case .soundPack: settings.soundPack = interface.soundPackID
        case .soundAmount: own.soundAmount = interface.soundAmount.rawValue
        case .soundVolume: own.soundVolume = Int((interface.soundVolume * 100).rounded())
        case .animations: own.animates = interface.animates
        }
      }
      if own != VaultInterfaceSettings.Device() { settings.devices[store.deviceID] = own }
      try store.save(settings)
    }
  }
}
