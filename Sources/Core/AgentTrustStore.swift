import CryptoKit
import Darwin
import Foundation

/// A local MCP client the user approved once in the app. The client proves it
/// still holds the private key on every reconnect; nothing here grants access
/// to instructions, and no draft content or key material other than the public
/// key is stored.
struct AgentTrustedClient: Codable, Equatable, Identifiable {
    let id: UUID
    let keyID: String
    let publicKey: Data
    let label: String
    /// The program that launched the helper when it was approved. A different
    /// launcher presenting the same key needs a new approval.
    let host: String
    let created: Date
    var lastSeen: Date
    // The first trust-file format had only the global receipt switch.
    fileprivate var receivesDrafts: Bool? = nil
    var receiptEnabled: Bool { receivesDrafts ?? true }
}

/// Wire format shared by the app's verification and the unit tests. The helper
/// builds the same bytes in `AgentPairing.message`.
enum AgentPairingProof {
    static func keyID(_ publicKey: Data) -> String? {
        guard (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil else { return nil }
        return AgentBytes.hash(publicKey)
    }

    static func verify(publicKey: Data, signature: Data, message: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(parsed, for: message)
    }
}

/// Whether draft receipt may turn itself on when the Agent tab opens. `off` is
/// only ever set by the user turning receipt off, and it outlives restarts.
enum AgentReceiptChoice: String, Codable {
    case auto, off
}

/// Persisted next to the app's other data, mode 0600. An unreadable or foreign
/// file is treated as no trust at all, so the worst case is a new approval.
final class AgentTrustStore {
    struct File: Codable, Equatable {
        var version = 1
        var autoReceive = false
        /// Absent in files written before the Agent tab could connect by itself.
        var receiptChoice: AgentReceiptChoice? = nil
        var clients: [AgentTrustedClient] = []
        var revoked: [String] = []
    }

    enum Lookup: Equatable {
        case trusted(AgentTrustedClient)
        case unknown, revoked, hostChanged
    }

    enum Failure: Error { case invalid, full, revoked, hostChanged, unwritable }

    static let maxClients = AgentPairing.slotCount
    static let maxRevoked = 64
    // Approval does not expire. An approved app stays approved until the user
    // revokes it, its key changes, or it is launched by a different app.

    private let url: URL
    private let now: () -> Date
    private let write: (Data, URL) throws -> Void
    private(set) var file = File()
    private var hasUnsavedDenial = false
    /// The file existed and was ours when the app started.
    private let loadedExisting: Bool
    private var diskStamp: [Int64]?
    /// The file exists but could not be read. Nothing is written over it by
    /// itself; only a user's change replaces it.
    private var failedClosed = false
    /// No trust is held because the file vanished or could not be read.
    private var closedByDisk = false
    /// What this instance held when an unsaved denial met an unreadable file;
    /// the denial is applied against it once the file can be read again.
    private var denialBase: File?
    var readFailed: Bool { failedClosed }

    private enum Disk {
        case missing
        /// The stamp is that of the file that failed, when it could be opened.
        case unreadable([Int64]?)
        case loaded(File, [Int64])
    }

    init(url: URL, now: @escaping () -> Date = Date.init,
         write: @escaping (Data, URL) throws -> Void = AgentTrustStore.writePrivately) {
        self.url = url
        self.now = now
        self.write = write
        switch Self.readDisk(url) {
        case .loaded(let loaded, let stamp):
            file = loaded
            loadedExisting = true
            diskStamp = stamp
        case .missing:
            // A first launch may connect by itself.
            file = File()
            file.receiptChoice = .auto
            loadedExisting = false
        case .unreadable(let stamp):
            // A file that exists but is not ours is no trust and no choice, so
            // receipt stays off until the user asks, and only the user's change
            // replaces it.
            file = File()
            loadedExisting = false
            failedClosed = true
            diskStamp = stamp
        }
    }

    /// Only the instance that holds the pairing socket writes this file. It
    /// adopts the file again when it takes the socket over, and whenever the file
    /// changed since its own last read or write (an older app version running
    /// beside it does not check ownership). Missing or unreadable after this
    /// instance knew approvals: nothing is trusted and receipt is off. Keys this
    /// instance revoked stay revoked, and an unsaved denial is kept on top.
    func adoptDisk() {
        let disk = Self.readDisk(url)
        guard case .loaded(let loaded, let stamp) = disk else {
            let knew = loadedExisting || diskStamp != nil || closedByDisk || !file.clients.isEmpty
            if case .unreadable(let stamp) = disk {
                diskStamp = stamp
                return closeByDisk(failed: true)
            }
            diskStamp = nil
            // A first launch that never had a file keeps its in-memory choice.
            if knew { closeByDisk(failed: false) }
            return
        }
        let wasClosed = closedByDisk
        failedClosed = false
        closedByDisk = false
        let hadDenial = hasUnsavedDenial
        let mine = denialBase ?? file
        denialBase = nil
        // A key this instance revoked stays revoked, even if an older writer saved
        // a list that predates the revocation. When the list is full, the disk's
        // oldest entries make room; this instance's revocations are all kept.
        var merged = loaded
        let localOnly = file.revoked.filter { !loaded.revoked.contains($0) }
        let room = max(0, Self.maxRevoked - localOnly.count)
        merged.revoked = Array(loaded.revoked.suffix(room)) + localOnly.suffix(Self.maxRevoked)
        merged.clients.removeAll { merged.revoked.contains($0.keyID) || file.revoked.contains($0.keyID) }
        var keepOff = false
        if hadDenial {
            // This instance's unsaved denial stays on top of what is on disk.
            merged.clients = merged.clients.compactMap { disk in
                guard let held = mine.clients.first(where: { $0.id == disk.id }) else { return nil }
                var client = disk
                client.receivesDrafts = disk.receiptEnabled && held.receiptEnabled
                return client
            }
            merged.autoReceive = loaded.autoReceive && mine.autoReceive
            if !mine.autoReceive { merged.receiptChoice = .off }
        } else if !wasClosed, loaded.receiptChoice == nil, file.receiptChoice == .off, loaded.autoReceive {
            // An older version cannot record a choice and saves its whole list, so
            // its "on" may be a stale copy. The user's off here stays.
            merged.autoReceive = false
            merged.receiptChoice = .off
            keepOff = true
        }
        file = merged
        diskStamp = stamp
        // Write tombstones and denials back so the other writer's list does not
        // stand. If that fails they stay pending, and the next check tries again.
        if !localOnly.isEmpty || hadDenial || keepOff, !commit(merged, byUser: false) {
            hasUnsavedDenial = true
            diskStamp = nil
        }
    }

    /// Missing or unreadable after this instance knew approvals: nothing is
    /// trusted and receipt is off. Revocations are kept.
    private func closeByDisk(failed: Bool) {
        if hasUnsavedDenial, denialBase == nil { denialBase = file }
        var closed = File()
        closed.receiptChoice = .off
        closed.revoked = file.revoked
        file = closed
        closedByDisk = true
        failedClosed = failed
    }

    /// The file is not what this instance last read or wrote.
    var changedOnDisk: Bool { Self.stamp(url) != diskStamp }

    private static func stamp(_ url: URL) -> [Int64]? {
        var meta = stat()
        guard lstat(url.path, &meta) == 0 else { return nil }
        return stamp(meta)
    }

    /// Identity, content time, metadata time (covers mode changes), mode and size.
    private static func stamp(_ meta: stat) -> [Int64] {
        [Int64(meta.st_ino), Int64(meta.st_mtimespec.tv_sec), Int64(meta.st_mtimespec.tv_nsec),
         Int64(meta.st_ctimespec.tv_sec), Int64(meta.st_ctimespec.tv_nsec), Int64(meta.st_mode), Int64(meta.st_size)]
    }

    var clients: [AgentTrustedClient] { file.clients }
    var autoReceive: Bool { file.autoReceive }

    /// An older file only says whether receipt was on. If it was off, nobody can
    /// tell whether the user turned it off, so it stays off and the app says so once.
    var receiptChoice: AgentReceiptChoice { file.receiptChoice ?? (file.autoReceive ? .auto : .off) }

    /// Shown until the user turns receipt on or off in this version.
    var legacyReceiptOff: Bool { loadedExisting && file.receiptChoice == nil && !file.autoReceive }

    /// `byUser: false` is the Agent tab turning receipt on by itself; it keeps the
    /// user's choice. A user's on/off also records the choice.
    @discardableResult
    func setAutoReceive(_ value: Bool, byUser: Bool = true) -> Bool {
        // The tab never overrides the user's off.
        if !byUser, value, receiptChoice == .off { return false }
        let choice: AgentReceiptChoice = byUser ? (value ? .auto : .off) : receiptChoice
        guard file.autoReceive != value || file.receiptChoice != choice || hasUnsavedDenial || failedClosed else { return true }
        var next = file
        next.autoReceive = value
        next.receiptChoice = choice
        return value ? commit(next, byUser: byUser) : commitDenial(next, byUser: byUser)
    }

    func lookup(keyID: String, host: String) -> Lookup {
        if file.revoked.contains(keyID) { return .revoked }
        guard let client = file.clients.first(where: { $0.keyID == keyID }) else { return .unknown }
        return client.host == host ? .trusted(client) : .hostChanged
    }

    /// Explicit approval can renew or rotate the credential for one registered
    /// host. Other hosts keep their records even when the labels match.
    func trust(publicKey: Data, label: String, host: String) throws -> AgentTrustedClient {
        guard let keyID = AgentPairingProof.keyID(publicKey) else { throw Failure.invalid }
        guard !file.revoked.contains(keyID) else { throw Failure.revoked }
        var next = file
        let time = now()
        let client: AgentTrustedClient
        if let existing = next.clients.first(where: { $0.keyID == keyID }), existing.host != host {
            throw Failure.hostChanged
        }
        if let index = next.clients.firstIndex(where: { $0.host == host }) {
            let prior = next.clients[index]
            if prior.keyID != keyID { Self.revoke(prior.keyID, in: &next) }
            client = AgentTrustedClient(id: prior.id, keyID: keyID, publicKey: publicKey, label: label,
                                        host: host, created: prior.created, lastSeen: time, receivesDrafts: true)
            next.clients[index] = client
        } else {
            guard next.clients.count < Self.maxClients else { throw Failure.full }
            client = AgentTrustedClient(id: UUID(), keyID: keyID, publicKey: publicKey, label: label,
                                        host: host, created: time, lastSeen: time, receivesDrafts: true)
            next.clients.append(client)
        }
        guard commit(next, byUser: true) else { throw Failure.unwritable }
        return client
    }

    @discardableResult
    func setReceiptEnabled(_ enabled: Bool, for id: UUID) -> Bool {
        guard let index = file.clients.firstIndex(where: { $0.id == id }) else { return false }
        guard file.clients[index].receiptEnabled != enabled || hasUnsavedDenial else { return true }
        var next = file
        next.clients[index].receivesDrafts = enabled
        return enabled ? commit(next, byUser: true) : commitDenial(next, byUser: true)
    }

    /// A reconnect that cannot be recorded is still valid for this run.
    func touch(_ id: UUID) {
        guard let index = file.clients.firstIndex(where: { $0.id == id }) else { return }
        var next = file
        next.clients[index].lastSeen = now()
        _ = commit(next, byUser: false)
    }

    /// Forgetting tombstones the key, so the same credential cannot come back
    /// even inside a later approval window. Fails closed in memory if the disk
    /// write fails.
    @discardableResult
    func forget(_ id: UUID) -> Bool {
        guard let client = file.clients.first(where: { $0.id == id }) else { return false }
        var next = file
        next.clients.removeAll { $0.id == id }
        Self.revoke(client.keyID, in: &next)
        return commitDenial(next, byUser: true)
    }

    private static func revoke(_ keyID: String, in file: inout File) {
        file.revoked.append(keyID)
        if file.revoked.count > maxRevoked { file.revoked.removeFirst(file.revoked.count - maxRevoked) }
    }

    private func commitDenial(_ next: File, byUser: Bool) -> Bool {
        guard !commit(next, byUser: byUser) else { return true }
        file = next
        hasUnsavedDenial = true
        return false
    }

    /// A user's change may replace a file that could not be read; nothing else does.
    private func commit(_ next: File, byUser: Bool) -> Bool {
        guard !failedClosed || byUser else { return false }
        guard let bytes = try? JSONEncoder().encode(next), (try? write(bytes, url)) != nil else { return false }
        file = next
        hasUnsavedDenial = false
        failedClosed = false
        closedByDisk = false
        denialBase = nil
        // Remember the file only if it is what was just written; if another
        // writer got in between, the next check adopts its version.
        if case .loaded(let disk, let stamp) = Self.readDisk(url), disk == next { diskStamp = stamp } else { diskStamp = nil }
        return true
    }

    /// The stamp comes from the same open file that was read.
    private static func readDisk(_ url: URL) -> Disk {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unreadable(nil) }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var meta = stat()
        guard fstat(fd, &meta) == 0 else { return .unreadable(nil) }
        guard (meta.st_mode & S_IFMT) == S_IFREG, meta.st_uid == getuid(),
              meta.st_nlink == 1, meta.st_mode & 0o777 == 0o600, meta.st_size > 0, meta.st_size <= 256 * 1024,
              let bytes = try? reader.read(upToCount: 256 * 1024 + 1), bytes.count <= 256 * 1024,
              let loaded = try? JSONDecoder().decode(File.self, from: bytes), loaded.version == 1,
              loaded.clients.count <= maxClients,
              loaded.clients.allSatisfy({ AgentPairingProof.keyID($0.publicKey) == $0.keyID }),
              Set(loaded.clients.map(\.keyID)).count == loaded.clients.count,
              Set(loaded.clients.map(\.id)).count == loaded.clients.count else { return .unreadable(stamp(meta)) }
        let registeredHosts = loaded.clients.map(\.host).filter { $0.hasPrefix(AgentPairing.registeredHostPrefix) }
        guard Set(registeredHosts).count == registeredHosts.count else { return .unreadable(stamp(meta)) }
        return .loaded(loaded, stamp(meta))
    }

    static func writePrivately(_ bytes: Data, _ destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".agent-clients-" + UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = unlink(temp.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temp.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
