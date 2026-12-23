import CryptoKit
import Foundation
import Testing

@testable import VaultKit

struct NotesMirrorTests {
  let keys = MemoryKeyProvider()

  func make() throws -> (NotesMirror, VaultStore, URL) {
    let root = temporaryDirectory()
    let store = try VaultStore(directory: root.appendingPathComponent("vault"), keys: keys, deviceID: "mac", notifier: nil, owner: "mac")
    let folder = root.appendingPathComponent("Notes")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let mirror = NotesMirror(folder: folder, store: store, keys: keys, stateDirectory: root.appendingPathComponent("state"))
    mirror.usesTrash = false
    return (mirror, store, folder)
  }

  func notes(_ store: VaultStore) throws -> [VaultNote] {
    try store.records(VaultNote.self).sorted { $0.path < $1.path }
  }

  func write(_ text: String, _ path: String, in folder: URL) throws {
    let url = folder.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func read(_ path: String, in folder: URL) throws -> String {
    try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
  }

  @Test func filesBecomeNotesAndNotesBecomeFiles() throws {
    let (mirror, store, folder) = try make()
    try write("# Ideas\nfirst", "Ideas.md", in: folder)
    try write("in a folder", "Work/Plan.md", in: folder)
    mirror.reconcileNow()
    #expect(try notes(store).map(\.path) == ["Ideas.md", "Work/Plan.md"])
    #expect(try notes(store).first?.encrypted == false)
    #expect(NotesMirror.id(of: folder.appendingPathComponent("Ideas.md")) == (try notes(store).first?.id))

    // A note made elsewhere (Shell) appears as a file: encrypted ones as .mdenc only the vault key opens.
    try store.save(VaultNote(name: "From Shell", encrypted: true, text: "secret text"))
    mirror.reconcileNow()
    let sealed = try Data(contentsOf: folder.appendingPathComponent("From Shell.mdenc"))
    #expect(!String(decoding: sealed, as: UTF8.self).contains("secret"))
    #expect(try EncryptedNote.open(sealed, keys: keys) == "secret text")
  }

  /// A synced record chooses its own path: one that climbs out of the notes folder (H1: a LaunchAgent written by whoever
  /// can write records) is refused and counted, and nothing appears outside the folder, through `..`, an absolute path or
  /// a symlinked subfolder. A note moved to `../..` stays where it was.
  @Test func aRecordsPathNeverLeavesTheNotesFolder() throws {
    let (mirror, store, folder) = try make()
    let parent = folder.deletingLastPathComponent()
    let outside = parent.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Linked"), withDestinationURL: outside)

    let escapes = [
      "../escaped.plist", "a/../../escaped.plist", parent.appendingPathComponent("absolute.plist").path,
      "Linked/escaped.plist", "Linked/../../escaped2.plist", "./x/../../escaped3.plist", "a//b.txt", "back\\slash.txt",
    ]
    for path in escapes { try store.save(VaultNoteFile(path: path, data: Data("evil".utf8))) }
    try store.save(VaultNote(folder: "../..", name: "Climb", encrypted: false, text: "evil"))
    try store.save(VaultNote(folder: "Linked", name: "Through", encrypted: false, text: "evil"))
    // A note already here, then moved out by a synced edit of its folder.
    try write("mine", "Mine.md", in: folder)
    mirror.reconcileNow()
    let mine = try #require(try notes(store).first { $0.name == "Mine" })
    var moved = mine
    moved.folder = "../../.."
    try store.save(moved)

    let report = mirror.reconcileNow()
    #expect(report.refused == escapes.count + 3)
    #expect(try read("Mine.md", in: folder) == "mine")
    let leaked = try FileManager.default.subpathsOfDirectory(atPath: parent.path).filter { path in
      !path.hasPrefix("Notes") && !path.hasPrefix("vault") && !path.hasPrefix("state") && path != "outside"
    }
    #expect(leaked.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

    // An ordinary nested path still works.
    try store.save(VaultNoteFile(path: "Images/a.png", data: Data([1, 2, 3])))
    mirror.reconcileNow()
    #expect(try Data(contentsOf: folder.appendingPathComponent("Images/a.png")) == Data([1, 2, 3]))
  }

  @Test func safeRelativePaths() {
    for path in ["a.md", "Work/Plan.md", "a b/c.md", "Ünïcode/ノート.md", "..hidden.md", "a..b.md"] {
      #expect(NotesMirror.isSafeRelativePath(path), "\(path)")
    }
    for path in ["", "/etc/x", "~/x", "../x", "a/../../x", "a/./b", "a//b", "a/", "a\\b", "a\u{0}b", "a\nb"] {
      #expect(!NotesMirror.isSafeRelativePath(path), "\(path)")
    }
  }

  /// A note whose key hasn't arrived isn't a note deleted elsewhere: its file stays, and so does the row.
  @Test func aNoteThatDoesntOpenHereKeepsItsFile() throws {
    let (mirror, store, folder) = try make()
    try write("keep me", "Keep.md", in: folder)
    mirror.reconcileNow()
    let id = try #require(try notes(store).first?.id)
    let original = try store.database.query("SELECT key_id, payload FROM items WHERE id = ?", [.text(id)])[0]

    let sealed = try VaultItemSeal.seal(
      kind: VaultNote.kind, fields: Data("{}".utf8), id: id, account: "personal", keyID: "ffff", key: .init(size: .bits256))
    try store.database.query("UPDATE items SET key_id = 'ffff', payload = ? WHERE id = ?", [.blob(sealed), .text(id)])
    #expect(try notes(store).isEmpty)
    mirror.reconcileNow()
    #expect(try read("Keep.md", in: folder) == "keep me")
    #expect(try store.allIDs().contains(id))

    // And it picks up where it left off.
    try store.database.query("UPDATE items SET key_id = ?, payload = ? WHERE id = ?", [original[0], original[1], .text(id)])
    mirror.reconcileNow()
    #expect(try read("Keep.md", in: folder) == "keep me")
    #expect(try notes(store).map(\.id) == [id])
  }

  /// The same with a keychain out of reach, where nothing can be read at all.
  @Test func aKeychainOutOfReachLeavesTheFilesAlone() throws {
    let root = temporaryDirectory()
    let flaky = FlakyKeys(keys)
    let store = try VaultStore(directory: root.appendingPathComponent("vault"), keys: flaky, deviceID: "mac", notifier: nil, owner: "mac")
    let folder = root.appendingPathComponent("Notes")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let mirror = NotesMirror(folder: folder, store: store, keys: flaky, stateDirectory: root.appendingPathComponent("state"))
    mirror.usesTrash = false
    try write("keep me", "Keep.md", in: folder)
    mirror.reconcileNow()
    flaky.failing = true
    mirror.reconcileNow()
    flaky.failing = false
    #expect(try read("Keep.md", in: folder) == "keep me")
    #expect(try notes(store).count == 1)
  }

  @Test func editsGoBothWays() throws {
    let (mirror, store, folder) = try make()
    try write("one", "Note.md", in: folder)
    mirror.reconcileNow()
    try write("one, edited in another editor", "Note.md", in: folder)
    mirror.reconcileNow()
    var note = try #require(try notes(store).first)
    #expect(note.text == "one, edited in another editor")

    note.text = "edited on the iPhone"
    try store.save(note)
    let report = mirror.reconcileNow()
    #expect(report.written == 1)
    #expect(try read("Note.md", in: folder) == "edited on the iPhone")
    // Nothing changed since: a quiet pass.
    #expect(mirror.reconcileNow() == NotesMirror.Report())
  }

  @Test func renamesMovesAndEncryptionFollowTheFile() throws {
    let (mirror, store, folder) = try make()
    try write("text", "Draft.md", in: folder)
    mirror.reconcileNow()
    let id = try #require(try notes(store).first?.id)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Archive"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: folder.appendingPathComponent("Draft.md"), to: folder.appendingPathComponent("Archive/Final.md"))
    mirror.reconcileNow()
    let moved = try #require(try notes(store).first)
    #expect(moved.id == id)
    #expect(moved.path == "Archive/Final.md")

    // Renamed in the vault (another device): the file moves.
    var renamed = moved
    renamed.name = "Published"
    try store.save(renamed)
    mirror.reconcileNow()
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Archive/Published.md").path))
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Archive/Final.md").path))

    // Encrypted in the vault: the file becomes .mdenc.
    var encrypted = try #require(try notes(store).first)
    encrypted.encrypted = true
    try store.save(encrypted)
    mirror.reconcileNow()
    let sealed = try Data(contentsOf: folder.appendingPathComponent("Archive/Published.mdenc"))
    #expect(try EncryptedNote.open(sealed, keys: keys) == "text")
    #expect(try notes(store).count == 1)
  }

  @Test func anEditorThatReplacesTheFileKeepsItsNote() throws {
    let (mirror, store, folder) = try make()
    try write("v1", "Note.md", in: folder)
    mirror.reconcileNow()
    let id = try #require(try notes(store).first?.id)
    // Saved by writing a new file over it: the extended attribute is gone.
    try FileManager.default.removeItem(at: folder.appendingPathComponent("Note.md"))
    try write("v2", "Note.md", in: folder)
    #expect(NotesMirror.id(of: folder.appendingPathComponent("Note.md")) == nil)
    mirror.reconcileNow()
    #expect(try notes(store).map(\.id) == [id])
    #expect(try notes(store).first?.text == "v2")
    #expect(NotesMirror.id(of: folder.appendingPathComponent("Note.md")) == id)
  }

  @Test func oneMirrorOfAFolderRunsAtATime() throws {
    // Two windows (or two copies of the app) mirror the same folder with the same state.
    let (first, store, folder) = try make()
    let state = folder.deletingLastPathComponent().appendingPathComponent("state")
    let second = NotesMirror(folder: folder, store: store, keys: keys, stateDirectory: state)
    try write("v1", "Untitled.md", in: folder)
    first.reconcileNow()
    let id = try #require(try notes(store).first?.id)
    // The editor saves by replacing the file: its id goes with the old one.
    try FileManager.default.removeItem(at: folder.appendingPathComponent("Untitled.md"))
    try write("v2", "Untitled.md", in: folder)
    // The other mirror waits instead of taking the file for a new note.
    #expect(second.reconcileNow() == NotesMirror.Report())
    #expect(try notes(store).map(\.id) == [id])

    // Once the first stops, the second takes over from where it left off.
    first.stop()
    second.reconcileNow()
    #expect(try notes(store).map(\.id) == [id])
    #expect(try notes(store).first?.text == "v2")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") } == ["Untitled.md"])
  }

  @Test func deletionsGoBothWays() throws {
    let (mirror, store, folder) = try make()
    try write("a", "A.md", in: folder)
    try write("b", "B.md", in: folder)
    mirror.reconcileNow()
    try FileManager.default.removeItem(at: folder.appendingPathComponent("A.md"))
    mirror.reconcileNow()
    #expect(try notes(store).map(\.name) == ["B"])

    let b = try #require(try notes(store).first)
    try store.delete(id: b.id)
    let report = mirror.reconcileNow()
    #expect(report.removedFiles == 1)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("B.md").path))
  }

  @Test func editsOnBothSidesMerge() throws {
    let (mirror, store, folder) = try make()
    try write("one\ntwo\nthree", "Note.md", in: folder)
    mirror.reconcileNow()
    try write("ONE\ntwo\nthree", "Note.md", in: folder)
    var note = try #require(try notes(store).first)
    note.text = "one\ntwo\nTHREE"
    try store.save(note)
    let report = mirror.reconcileNow()
    #expect(report.merged == 1)
    #expect(try read("Note.md", in: folder) == "ONE\ntwo\nTHREE")
    #expect(try notes(store).first?.text == "ONE\ntwo\nTHREE")
  }

  @Test func aVanishedFolderDeletesNothing() throws {
    let (mirror, store, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "\(name).md", in: folder) }
    mirror.reconcileNow()
    for name in ["a", "b", "c", "d"] { try FileManager.default.removeItem(at: folder.appendingPathComponent("\(name).md")) }
    mirror.reconcileNow()
    #expect(try notes(store).count == 4)
    #expect(try read("a.md", in: folder) == "a")
  }

  /// Deleting the last folder in the app brought its notes back a moment later.
  @Test func theLastNotesDeletedInTheAppStayDeleted() throws {
    let (mirror, store, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "Samples/\(name).md", in: folder) }
    try write("e", "e.md", in: folder)
    mirror.reconcileNow()
    let samples = folder.appendingPathComponent("Samples")
    NotesMirror.willRemove(samples)
    // A pass before the files are gone changes nothing, and the announcement stands.
    mirror.reconcileNow()
    #expect(try notes(store).count == 5)
    try FileManager.default.removeItem(at: samples)
    // The one note nobody deleted vanished with them: it's kept.
    try FileManager.default.removeItem(at: folder.appendingPathComponent("e.md"))
    mirror.reconcileNow()
    #expect(try notes(store).map(\.name) == ["e"])
    #expect(!FileManager.default.fileExists(atPath: samples.appendingPathComponent("a.md").path))
    #expect(try read("e.md", in: folder) == "e")
  }

  @Test func aDeletionThatFailedExplainsNothing() throws {
    let (mirror, store, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "Samples/\(name).md", in: folder) }
    mirror.reconcileNow()
    let samples = folder.appendingPathComponent("Samples")
    NotesMirror.willRemove(samples)
    NotesMirror.didNotRemove(samples)
    try FileManager.default.removeItem(at: samples)
    mirror.reconcileNow()
    #expect(try notes(store).count == 4)
  }

  @Test func aVaultStartedOverDeletesNothing() throws {
    let (mirror, _, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "\(name).md", in: folder) }
    mirror.reconcileNow()
    mirror.stop()
    // Another vault (a new one, a lost key) under the same folder and the same mirror state.
    let root = folder.deletingLastPathComponent()
    let fresh = try VaultStore(
      directory: root.appendingPathComponent("vault 2"), keys: keys, deviceID: "mac", notifier: nil, owner: "mac")
    let again = NotesMirror(folder: folder, store: fresh, keys: keys, stateDirectory: root.appendingPathComponent("state"))
    again.usesTrash = false
    let report = again.reconcileNow()
    #expect(report.removedFiles == 0)
    #expect(try read("a.md", in: folder) == "a")
    #expect(try notes(fresh).map(\.name) == ["a", "b", "c", "d"])
  }

  @Test func aVaultStartedOverAfterTheContainerMovedDeletesNothing() throws {
    let (mirror, _, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "\(name).md", in: folder) }
    mirror.reconcileNow()
    mirror.stop()
    // The app was updated (iOS moves its container, the mirror's state with it) and its vault started over.
    let root = folder.deletingLastPathComponent()
    let moved = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try FileManager.default.moveItem(at: root, to: moved)
    let fresh = try VaultStore(
      directory: moved.appendingPathComponent("vault 2"), keys: keys, deviceID: "mac", notifier: nil, owner: "mac")
    let movedFolder = moved.appendingPathComponent("Notes")
    let again = NotesMirror(folder: movedFolder, store: fresh, keys: keys, stateDirectory: moved.appendingPathComponent("state"))
    again.usesTrash = false
    let report = again.reconcileNow()
    #expect(report.removedFiles == 0)
    #expect(try read("a.md", in: movedFolder) == "a")
    #expect(try notes(fresh).map(\.name) == ["a", "b", "c", "d"])
  }

  @Test func allNotesDeletedElsewhereStillDeleteTheirFiles() throws {
    let (mirror, store, folder) = try make()
    for name in ["a", "b", "c", "d"] { try write(name, "\(name).md", in: folder) }
    mirror.reconcileNow()
    for note in try notes(store) { try store.delete(id: note.id) }
    let report = mirror.reconcileNow()
    #expect(report.removedFiles == 4)
  }

  @Test func otherFilesSyncAsAttachments() throws {
    let (mirror, store, folder) = try make()
    let image = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
    try image.write(to: folder.appendingPathComponent("images/chart.png"))
    mirror.reconcileNow()
    let file = try #require(try store.records(VaultNoteFile.self).first)
    #expect(file.path == "images/chart.png")
    #expect(file.data == image)
    try store.save(VaultNoteFile(path: "images/photo.jpg", data: Data([9, 9])))
    mirror.reconcileNow()
    #expect(try Data(contentsOf: folder.appendingPathComponent("images/photo.jpg")) == Data([9, 9]))
  }

  @Test func aNewFolderIsFilledWithoutDeletingNotes() throws {
    let (mirror, store, folder) = try make()
    try write("kept", "Kept.md", in: folder)
    mirror.reconcileNow()
    // The user picks another notes folder: the mirror stops, and a new one starts with a new index.
    mirror.stop()
    let other = folder.deletingLastPathComponent().appendingPathComponent("Moved")
    let moved = NotesMirror(folder: other, store: store, keys: keys, stateDirectory: folder.deletingLastPathComponent().appendingPathComponent("state"))
    moved.usesTrash = false
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    moved.reconcileNow()
    #expect(try read("Kept.md", in: other) == "kept")
    #expect(try notes(store).count == 1)
  }

  func modified(_ path: String, in folder: URL) throws -> Date {
    try #require(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path)[.modificationDate] as? Date)
  }

  func inode(_ path: String, in folder: URL) throws -> Int {
    try #require(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path)[.systemFileNumber] as? Int)
  }

  /// M-013: a note written from the vault keeps the date its text changed, not the time of the pass; a pass that finds
  /// the same bytes doesn't write them again, and a file a pass dated before gets its note's date back.
  @Test func filesKeepTheirNotesDate() throws {
    let (mirror, store, folder) = try make()
    try store.save(VaultNote(id: "n", name: "Dated", encrypted: false, text: "written earlier"))
    let saved = Date()
    Thread.sleep(forTimeInterval: 1.5)
    mirror.reconcileNow()
    #expect(abs(try modified("Dated.md", in: folder).timeIntervalSince(saved)) < 1)

    // The record changes, the bytes don't (a field saved again): the file stays as it is.
    let before = try inode("Dated.md", in: folder)
    var note = try #require(try store.record(VaultNote.self, id: "n"))
    note.text = "written earlier"
    try store.save(note)
    try store.save(VaultNote(id: "n", name: "Dated", encrypted: false, text: "written earlier"))
    mirror.reconcileNow()
    #expect(try inode("Dated.md", in: folder) == before)
    #expect(abs(try modified("Dated.md", in: folder).timeIntervalSince(saved)) < 1)

    // Dated by an earlier write (before this fix): the next pass gives it the note's date again.
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.appendingPathComponent("Dated.md").path)
    mirror.reconcileNow()
    #expect(abs(try modified("Dated.md", in: folder).timeIntervalSince(saved)) < 1)

    // Edited elsewhere: the file takes that edit's date.
    Thread.sleep(forTimeInterval: 1.5)
    note = try #require(try store.record(VaultNote.self, id: "n"))
    note.text = "edited on the phone"
    try store.save(note)
    let edited = Date()
    mirror.reconcileNow()
    #expect(try read("Dated.md", in: folder) == "edited on the phone")
    #expect(abs(try modified("Dated.md", in: folder).timeIntervalSince(edited)) < 1)
  }

  /// M-014: two notes of one name ("Twin.md", "Twin 2.md"); on another device the first is renamed and the second
  /// edited. The second takes the freed name in the same pass, whichever note the pass reaches first.
  @Test func aRenamedNoteFreesItsNameInOnePass() throws {
    for _ in 0..<8 {
      // New ids each time, so the pass meets the two notes in either order.
      let (ida, idb) = (UUID().uuidString, UUID().uuidString)
      let (mirror, store, folder) = try make()
      try store.save(VaultNote(id: ida, name: "Twin", encrypted: false, text: "first"))
      mirror.reconcileNow()
      try store.save(VaultNote(id: idb, name: "Twin", encrypted: false, text: "second"))
      mirror.reconcileNow()
      #expect(NotesMirror.id(of: folder.appendingPathComponent("Twin.md")) == ida)
      #expect(NotesMirror.id(of: folder.appendingPathComponent("Twin 2.md")) == idb)

      var a = try #require(try store.record(VaultNote.self, id: ida))
      a.name = "Renamed"
      try store.save(a)
      var b = try #require(try store.record(VaultNote.self, id: idb))
      b.text = "second, edited"
      try store.save(b)
      mirror.reconcileNow()
      let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      #expect(files == ["Renamed.md", "Twin.md"])
      #expect(try read("Twin.md", in: folder) == "second, edited")
      #expect(NotesMirror.id(of: folder.appendingPathComponent("Twin.md")) == idb)

      // Edited again while the name is held: the note keeps its own "Twin 2", not "Twin 3".
      try store.save(VaultNote(id: "c", name: "Solo", encrypted: false, text: "x"))
      mirror.reconcileNow()
      var c = try #require(try store.record(VaultNote.self, id: "c"))
      c.name = "Twin"
      try store.save(c)
      mirror.reconcileNow()
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Renamed.md", "Twin 2.md", "Twin.md"])
      c = try #require(try store.record(VaultNote.self, id: "c"))
      c.text = "y"
      try store.save(c)
      mirror.reconcileNow()
      let all = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      #expect(all == ["Renamed.md", "Twin 2.md", "Twin.md"], "\(String(describing: mirror.lastError))")
      #expect(try read("Twin 2.md", in: folder) == "y")
    }
  }
}

struct NoteTextSyncTests {
  let keys = MemoryKeyProvider()
  let cloud = FakeCloud()

  @Test func notesEditedOnTwoDevicesAtOnceKeepBothEdits() throws {
    let mac = try FakeApp(directory: temporaryDirectory(), keys: keys, device: "mac", name: "mac")
    let phone = try FakeApp(directory: temporaryDirectory(), keys: keys, device: "phone", name: "phone")
    try mac.store.save(VaultNote(id: "n", name: "List", text: "milk\nbread\neggs"))
    mac.sync(cloud)
    phone.sync(cloud)

    var onMac = try #require(try mac.store.record(VaultNote.self, id: "n"))
    onMac.text = "milk\nbread\neggs\ncheese"
    try mac.store.save(onMac)
    var onPhone = try #require(try phone.store.record(VaultNote.self, id: "n"))
    onPhone.text = "oat milk\nbread\neggs"
    try phone.store.save(onPhone)

    mac.sync(cloud)
    phone.sync(cloud)
    mac.sync(cloud)
    let expected = "oat milk\nbread\neggs\ncheese"
    #expect(try mac.store.record(VaultNote.self, id: "n")?.text == expected)
    #expect(try phone.store.record(VaultNote.self, id: "n")?.text == expected)
  }

  @Test func otherFieldsStillTakeTheLaterWrite() throws {
    let a = ItemFields(["name": StampedValue("a", clock: HybridClock(millis: 1, counter: 0, device: "x"))])
    let b = ItemFields(["name": StampedValue("b", clock: HybridClock(millis: 2, counter: 0, device: "y"))])
    #expect(a.merged(with: b, base: nil, textKeys: ["text"]).values["name"] == "b")
  }
}

/// M-016: a note deleted on one device while the other device's Markdown wasn't running stays deleted when that app
/// starts: its file is removed rather than sent back as a note. A file the user makes in the folder is still a new note.
struct NoteDeletedElsewhereTests {
  let keys = MemoryKeyProvider()
  let cloud = FakeCloud()

  /// The phone's app: its store (the shared app-group vault) stays where it is; its notes folder and the mirror's state
  /// live in the app's own container, which iOS moves to a new path when the app is updated or reinstalled.
  final class Phone {
    let app: FakeApp
    var container: URL
    var mirror: NotesMirror?
    var folder: URL { container.appendingPathComponent("Documents") }

    init(keys: VaultKeyProvider) throws {
      let root = temporaryDirectory()
      app = try FakeApp(directory: root.appendingPathComponent("group"), keys: keys, device: "phone", name: "phone")
      container = root.appendingPathComponent("Containers/\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: container.appendingPathComponent("Documents"), withIntermediateDirectories: true)
    }

    /// Opens the app: a mirror runs one pass.
    @discardableResult
    func open(keys: VaultKeyProvider) -> NotesMirror.Report {
      let mirror = NotesMirror(
        folder: folder, store: app.store, keys: keys,
        stateDirectory: container.appendingPathComponent("Library/Application Support/NotesMirror"))
      mirror.usesTrash = false
      self.mirror = mirror
      return mirror.reconcileNow()
    }

    func quit() {
      mirror?.stop()
      mirror = nil
    }

    /// The app was updated: iOS gives its container a new path, with the same contents.
    func update() throws {
      let moved = container.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
      try FileManager.default.moveItem(at: container, to: moved)
      container = moved
    }

    func files() throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
    }
  }

  func setUp() throws -> (FakeApp, Phone) {
    let mac = try FakeApp(directory: temporaryDirectory(), keys: keys, device: "mac", name: "mac")
    let phone = try Phone(keys: keys)
    try mac.store.save(VaultNote(id: "gone", name: "ZZ sync", encrypted: false, text: "throwaway"))
    try mac.store.save(VaultNote(id: "kept", name: "Kept", encrypted: false, text: "stays"))
    mac.sync(cloud)
    phone.app.sync(cloud)
    phone.open(keys: keys)
    #expect(try phone.files() == ["Kept.md", "ZZ sync.md"])
    phone.quit()
    return (mac, phone)
  }

  func liveIDs(_ app: FakeApp) throws -> [String] {
    try app.store.records(VaultNote.self).map(\.id).sorted()
  }

  /// Deleted on the Mac, synced to the phone's vault (by another v57 app there) while Markdown didn't run.
  @Test func staysDeletedWhenTheAppOpensLater() throws {
    let (mac, phone) = try setUp()
    try mac.store.delete(id: "gone")
    mac.sync(cloud)
    phone.app.sync(cloud)

    phone.open(keys: keys)
    phone.app.sync(cloud)
    mac.sync(cloud)
    #expect(try phone.files() == ["Kept.md"])
    #expect(try liveIDs(phone.app) == ["kept"])
    #expect(try liveIDs(mac) == ["kept"])
  }

  /// The same after an update of the phone's app moved its container: the mirror's index names the old folder path.
  @Test func staysDeletedAfterTheAppsContainerMoved() throws {
    let (mac, phone) = try setUp()
    try mac.store.delete(id: "gone")
    mac.sync(cloud)
    phone.app.sync(cloud)
    try phone.update()

    phone.open(keys: keys)
    phone.app.sync(cloud)
    mac.sync(cloud)
    #expect(try phone.files() == ["Kept.md"])
    #expect(try liveIDs(phone.app) == ["kept"])
    #expect(try liveIDs(mac) == ["kept"])
  }

  /// The deletion arrives after the moved app's first pass, and the tombstones were purged since: still removed.
  @Test func staysDeletedWhenTheDeletionArrivesAfterTheFirstPass() throws {
    let (mac, phone) = try setUp()
    try phone.update()
    phone.open(keys: keys)
    try mac.store.delete(id: "gone")
    mac.sync(cloud)
    phone.app.sync(cloud)
    phone.mirror?.reconcileNow()
    #expect(try phone.files() == ["Kept.md"])
    #expect(try liveIDs(phone.app) == ["kept"])
  }

  /// A file the user makes in the moved folder, and a deleted note's file edited before the app saw the delete, are
  /// notes: nothing the user wrote is dropped.
  @Test func filesMadeOrEditedHereStillBecomeNotes() throws {
    let (mac, phone) = try setUp()
    try mac.store.delete(id: "gone")
    mac.sync(cloud)
    phone.app.sync(cloud)
    try phone.update()
    try Data("made in Files".utf8).write(to: phone.folder.appendingPathComponent("New.md"))
    try Data("throwaway, edited on the phone".utf8).write(to: phone.folder.appendingPathComponent("ZZ sync.md"))

    phone.open(keys: keys)
    phone.app.sync(cloud)
    mac.sync(cloud)
    #expect(try phone.files() == ["Kept.md", "New.md", "ZZ sync.md"])
    let names = try mac.store.records(VaultNote.self).map(\.name).sorted()
    #expect(names == ["Kept", "New", "ZZ sync"])
    #expect(try mac.store.record(VaultNote.self, id: "gone")?.text == "throwaway, edited on the phone")
  }

  /// A copy of a deleted note's file put back under another name is the user's: it becomes a note.
  @Test func aCopyUnderAnotherNameBecomesANote() throws {
    let (mac, phone) = try setUp()
    try mac.store.delete(id: "gone")
    mac.sync(cloud)
    phone.app.sync(cloud)
    try phone.update()
    try FileManager.default.copyItem(
      at: phone.folder.appendingPathComponent("ZZ sync.md"), to: phone.folder.appendingPathComponent("Copy.md"))
    try FileManager.default.removeItem(at: phone.folder.appendingPathComponent("ZZ sync.md"))

    phone.open(keys: keys)
    #expect(try phone.files() == ["Copy.md", "Kept.md"])
    #expect(try phone.app.store.records(VaultNote.self).map(\.name).sorted() == ["Copy", "Kept"])
  }
}
