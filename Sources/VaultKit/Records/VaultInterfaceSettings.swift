import Foundation

/// How the apps sound and move, in Personal's vault. One record.
///
/// The sound pack is the same everywhere. Whether a device makes sounds, how many and how loud, and whether it animates
/// are that device's own, shared by its apps: each has a field per device, so nothing said on one changes another.
public struct VaultInterfaceSettings: VaultRecord, Hashable {
  public static let kind = "interfaceSettings"
  public static let recordID = "interface.settings"
  public static let dynamicPrefixes = ["sounds.", "soundAmount.", "soundVolume.", "animations."]

  /// One device's own choices; nil until one is made there.
  public struct Device: Hashable, Sendable {
    public var playsSounds: Bool?
    /// How much is heard, 1 to 3 (ComponentKit's `KitSoundAmount`).
    public var soundAmount: Int?
    /// In percent.
    public var soundVolume: Int?
    public var animates: Bool?

    public init(playsSounds: Bool? = nil, soundAmount: Int? = nil, soundVolume: Int? = nil, animates: Bool? = nil) {
      self.playsSounds = playsSounds
      self.soundAmount = soundAmount
      self.soundVolume = soundVolume
      self.animates = animates
    }
  }

  public var id: String
  /// The pack's id (ComponentKit's `KitSoundPack`); nil until one is picked. One this version doesn't know stays.
  public var soundPack: String?
  /// Device id → its choices.
  public var devices: [String: Device]

  public init(soundPack: String? = nil, devices: [String: Device] = [:]) {
    id = Self.recordID
    self.soundPack = soundPack
    self.devices = devices
  }

  public init(id: String, values: [String: JSONValue]) {
    self.id = id
    soundPack = values["soundPack"]?.stringValue
    devices = [:]
    for (key, value) in values {
      guard let dot = key.firstIndex(of: ".") else { continue }
      let device = String(key[key.index(after: dot)...])
      switch key[..<dot] {
      case "sounds": devices[device, default: Device()].playsSounds = value.boolValue
      case "soundAmount": devices[device, default: Device()].soundAmount = value.intValue
      case "soundVolume": devices[device, default: Device()].soundVolume = value.intValue
      case "animations": devices[device, default: Device()].animates = value.boolValue
      default: break
      }
    }
    devices = devices.filter { $0.value != Device() }
  }

  public var values: [String: JSONValue] {
    var values: [String: JSONValue] = ["soundPack": soundPack.map { .string($0) } ?? .null]
    for (id, device) in devices {
      if let isOn = device.playsSounds { values["sounds.\(id)"] = .bool(isOn) }
      if let amount = device.soundAmount { values["soundAmount.\(id)"] = .int(Int64(amount)) }
      if let volume = device.soundVolume { values["soundVolume.\(id)"] = .int(Int64(volume)) }
      if let animates = device.animates { values["animations.\(id)"] = .bool(animates) }
    }
    return values
  }
}
