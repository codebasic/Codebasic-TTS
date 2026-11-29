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

    /// A user's denial that is in effect here but not yet on disk. It is applied
    /// again to whatever the file holds once it can be written.
    private enum Denial: Equatable {
        case receiptOff
        case appReceiptOff(UUID)
        case revoke(String)
    }

    private enum Disk {
        case missing
        /// The stamp is that of the bytes that failed to parse; nil when the file
        /// could not be opened or read, so the next check tries again.
        case unreadable([Int64]?)
        case loaded(File, [Int64])
    }

    static let maxClients = AgentPairing.slotCount
    /// The read and write limit. Revocations have no count limit; at about 70
    /// bytes each, this holds some 240,000 of them. Near it, approvals are no
    /// longer saved, and a new revocation of an app without an approval row stays
    /// in effect for this run only rather than push a saved one out.
    static let defaultMaxFileBytes = 16 * 1024 * 1024
    let maxFileBytes: Int
    // Approval does not expire. An approved app stays approved until the user
    // revokes it, its key changes, or it is launched by a different app.

    private let url: URL
    private let now: () -> Date
    private let write: (Data, URL) throws -> Void
    private(set) var file = File()
    private var pending: [Denial] = []
    /// The file existed and was ours when the app started.
    private let loadedExisting: Bool
    /// What this instance last read or wrote, from the same open file.
    private var diskStamp: [Int64]?
    /// The file must be read again at the next check (a write-back failed, a
    /// re-read after a write did not match, or the file could not be read).
    private var needsAdopt = false
    /// No trust is held because the file vanished or could not be read.
    private var closedByDisk = false
    /// The file exists but could not be read. Nothing is written over it except
    /// by the user turning receipt on, which starts a new list.
    private(set) var readFailed = false

    /// Builds before this one (never released) used another file name; their
    /// approvals are not imported, so those builds never share a file with this one.
    init(url: URL, now: @escaping () -> Date = Date.init,
         write: @escaping (Data, URL) throws -> Void = AgentTrustStore.writePrivately,
         maxFileBytes: Int = AgentTrustStore.defaultMaxFileBytes) {
        self.url = url
        self.maxFileBytes = maxFileBytes
        self.now = now
        self.write = write
        switch Self.readDisk(url, limit: maxFileBytes) {
        case .loaded(let loaded, let stamp):
            file = loaded
            onDisk = loaded
            lastGood = loaded
            savedRevoked = Set(loaded.revoked)
            loadedExisting = true
            diskStamp = stamp
        case .missing:
            // A first launch may connect by itself.
            file = File()
            file.receiptChoice = .auto
            loadedExisting = false
        case .unreadable(let stamp):
            // A file that exists but is not ours is no trust and no choice, so
            // receipt stays off until the user turns it on.
            file = File()
            loadedExisting = false
            readFailed = true
            closedByDisk = true
            diskStamp = stamp
            needsAdopt = stamp == nil
        }
    }

    /// Only the instance that holds the pairing socket writes this file. It reads
    /// the file again when it takes the socket over and whenever the file changed
    /// since its own last read or write. Missing or unreadable after this instance
    /// knew approvals: nothing is trusted and receipt is off. The user's denials
    /// not yet saved are applied again on top of what is read. An instance that
    /// does not hold the socket (`writeBack == false`) only reads: what it would
    /// write stays pending for when it takes the socket over.
    func adoptDisk(writeBack: Bool = true) {
        let known = file.revoked
        let disk = Self.readDisk(url, limit: maxFileBytes)
        guard case .loaded(let loaded, let stamp) = disk else {
            // What was last read is no longer what the file holds.
            onDisk = nil
            if case .unreadable(let stamp) = disk {
                diskStamp = stamp
                needsAdopt = stamp == nil
                close(failed: true)
                return
            }
            let knew = loadedExisting || diskStamp != nil || closedByDisk || !file.clients.isEmpty || !pending.isEmpty
            diskStamp = nil
            needsAdopt = false
            // A first launch that never had a file keeps its in-memory choice.
            if knew { close(failed: false) }
            // Nothing is written in place of a missing file (it may be restored);
            // unsaved denials stay and apply to whatever appears there.
            needsAdopt = false
            return
        }
        // A file this run did not write last (the original came back).
        if stamp != diskStamp { recreated = false }
        readFailed = false
        closedByDisk = false
        diskStamp = stamp
        onDisk = loaded
        lastGood = loaded
        savedRevoked.formUnion(loaded.revoked)
        needsAdopt = false
        // Revocations are undone only by the user's new approval of that key,
        // so every revocation this run knows is kept, also over a restored older
        // copy that predates it. Receipt choices are not merged this way: the user
        // may have turned receipt back on through another instance in between.
        // A missing one becomes a pending denial like the user's own, so a failed
        // write-back is retried and only a re-read file holding it settles it.
        for keyID in known where !Self.holds(loaded, .revoke(keyID)) && !pending.contains(.revoke(keyID)) {
            pending.append(.revoke(keyID))
        }
        var merged = loaded
        for denial in pending { Self.apply(denial, to: &merged) }
        guard merged != loaded else {
            // The file already says what the user asked for (or nothing is
            // pending), except one app's off for a row it does not have: that
            // stays for when the row comes back.
            file = loaded
            // A file this run re-created never settles pending denials.
            if !recreated { pending.removeAll { Self.holds(loaded, $0) } }
            return
        }
        file = merged
        guard writeBack else {
            // Read again (and written) once this instance holds the socket.
            needsAdopt = false
            return
        }
        _ = commit(merged, byUser: false, denial: true)
    }

    private static func encodedSize(_ file: File) -> Int {
        (try? JSONEncoder().encode(file))?.count ?? Int.max
    }

    /// Room kept below the limit for writes that are not denials (an approval,
    /// a key change, a reconnect time, turning receipt on). Past the limit less
    /// this, such a write is refused if it would make the file larger, so this
    /// room is only ever used by denials.
    static let reserveBytes = 8 * 1024
    /// Room a denial that adds a revocation of an app without a row leaves free,
    /// for receipt offs (at most a few hundred bytes for all slots), so turning
    /// receipt off never has to push a saved revocation out.
    static let flagReserveBytes = 1024

    /// What a denial writes when `file` would pass the limit less
    /// `flagReserveBytes`. A saved revocation is never pushed out by this app's
    /// own writes:
    /// - every revocation that removes a row of the last intact file;
    /// - that file's own revocations, then those this run saw saved in an earlier
    ///   file (a restored copy may predate them), newest first, up to the limit:
    ///   they only miss it if a file came from elsewhere already near the limit;
    /// - revocations the user asked for that are not saved yet, then any others,
    ///   newest first, up to the limit less `flagReserveBytes`.
    /// What is left out stays in effect for this run. Nil only if the rows'
    /// revocations alone do not fit, which the client limit rules out.
    private static func fitting(_ file: File, lastGood: File?, saved: Set<String>, asked: Set<String>, limit: Int) -> File? {
        let rows = Set((lastGood?.clients ?? []).map(\.keyID))
        let own = Set(lastGood?.revoked ?? [])
        let required = file.revoked.filter { rows.contains($0) }
        var fitted = file
        fitted.revoked = required
        guard encodedSize(fitted) <= limit else { return nil }
        var kept = Set(required)
        func build() -> [String] { file.revoked.filter { kept.contains($0) } }
        // Takes entries in order while the exact size stays within `cap`.
        func take(_ entries: [String], cap: Int) {
            var size = encodedSize(fitted)
            var empty = kept.isEmpty
            for keyID in entries {
                // Its quoted bytes, and a comma unless the list was empty.
                let cost = keyID.utf8.count + 2 + (empty ? 0 : 1)
                guard size + cost <= cap else { break }
                size += cost
                empty = false
                kept.insert(keyID)
            }
            fitted.revoked = build()
            var taken = entries.filter { kept.contains($0) }
            while encodedSize(fitted) > cap, let last = taken.popLast() {
                kept.remove(last)
                fitted.revoked = build()
            }
        }
        let rest = file.revoked.filter { !rows.contains($0) }
        take(Array(rest.filter { own.contains($0) }.reversed()), cap: limit)
        take(Array(rest.filter { !own.contains($0) && saved.contains($0) }.reversed()), cap: limit)
        let small = limit - flagReserveBytes
        take(Array(rest.filter { !own.contains($0) && !saved.contains($0) && asked.contains($0) }.reversed()),
             cap: max(encodedSize(fitted), small))
        take(Array(rest.filter { !own.contains($0) && !saved.contains($0) && !asked.contains($0) }.reversed()),
             cap: max(encodedSize(fitted), small))
        return fitted
    }

    private func close(failed: Bool) {
        var closed = File()
        closed.receiptChoice = .off
        closed.revoked = file.revoked
        file = closed
        closedByDisk = true
        readFailed = failed
    }

    /// The file is not what this instance last read or wrote.
    var changedOnDisk: Bool { needsAdopt || Self.stamp(url) != diskStamp }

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
    var receiptChoice: AgentReceiptChoice { file.receiptChoice ?? (file.autoReceive ? .auto : .off) }

    /// Shown until the user turns receipt on or off in this version.
    var legacyReceiptOff: Bool { loadedExisting && !closedByDisk && file.receiptChoice == nil && !file.autoReceive }

    /// `byUser: false` is the Agent tab turning receipt on by itself; it keeps the
    /// user's choice. A user's on/off also records the choice. The user turning
    /// receipt on over an unreadable file starts a new list.
    @discardableResult
    func setAutoReceive(_ value: Bool, byUser: Bool = true) -> Bool {
        // The tab never overrides the user's off.
        if !byUser, value, receiptChoice == .off { return false }
        let choice: AgentReceiptChoice = byUser ? (value ? .auto : .off) : receiptChoice
        // Memory matches a file this instance read or wrote, with nothing pending.
        let settled = !closedByDisk && pending.isEmpty
        guard !settled || file.autoReceive != value || file.receiptChoice != choice else { return true }
        var next = file
        next.autoReceive = value
        next.receiptChoice = choice
        guard value else { return deny(next, .receiptOff) }
        guard grant(next, byUser: byUser) else { return false }
        // An on seen in the file supersedes an off that was never saved.
        if byUser { pending.removeAll { $0 == .receiptOff } }
        return true
    }

    func lookup(keyID: String, host: String) -> Lookup {
        if file.revoked.contains(keyID) { return .revoked }
        guard let client = file.clients.first(where: { $0.keyID == keyID }) else { return .unknown }
        return client.host == host ? .trusted(client) : .hostChanged
    }

    /// Explicit approval can renew or rotate the credential for one registered
    /// host. Other hosts keep their records even when the labels match.
    /// A revoked key can be approved again only by the user's new approval
    /// (#33 manual check 6/7): the approval lifts its revocation.
    func trust(publicKey: Data, label: String, host: String) throws -> AgentTrustedClient {
        guard let keyID = AgentPairingProof.keyID(publicKey) else { throw Failure.invalid }
        var next = file
        next.revoked.removeAll { $0 == keyID }
        let time = now()
        let client: AgentTrustedClient
        var replaced: String?
        if let existing = next.clients.first(where: { $0.keyID == keyID }), existing.host != host {
            throw Failure.hostChanged
        }
        if let index = next.clients.firstIndex(where: { $0.host == host }) {
            let prior = next.clients[index]
            if prior.keyID != keyID {
                // The replaced key is a denial like any other: kept until the file holds it.
                Self.revoke(prior.keyID, in: &next)
                replaced = prior.keyID
            }
            client = AgentTrustedClient(id: prior.id, keyID: keyID, publicKey: publicKey, label: label,
                                        host: host, created: prior.created, lastSeen: time, receivesDrafts: true)
            next.clients[index] = client
        } else {
            guard next.clients.count < Self.maxClients else { throw Failure.full }
            client = AgentTrustedClient(id: UUID(), keyID: keyID, publicKey: publicKey, label: label,
                                        host: host, created: time, lastSeen: time, receivesDrafts: true)
            next.clients.append(client)
        }
        if let replaced, !pending.contains(.revoke(replaced)) { pending.append(.revoke(replaced)) }
        // An unsaved revocation of this key must not undo the new approval later.
        let hadPendingRevoke = pending.contains(.revoke(keyID))
        pending.removeAll { $0 == .revoke(keyID) }
        guard grant(next, byUser: false) else {
            // Not approved: the key stays revoked as before.
            if hadPendingRevoke, !pending.contains(.revoke(keyID)) { pending.append(.revoke(keyID)) }
            // The new key is not approved, but the replaced one stays revoked.
            if let replaced {
                Self.apply(.revoke(replaced), to: &file)
                needsAdopt = true
            }
            throw Failure.unwritable
        }
        return client
    }

    /// Turning one app's receipt off is kept even when its row is not loaded
    /// right now (the file could not be read); it applies once the file is back.
    @discardableResult
    func setReceiptEnabled(_ enabled: Bool, for id: UUID) -> Bool {
        guard let index = file.clients.firstIndex(where: { $0.id == id }) else {
            // The row is not in the file as read right now: nothing is written,
            // and the off applies when the row is back.
            guard !enabled else { return false }
            if !pending.contains(.appReceiptOff(id)) { pending.append(.appReceiptOff(id)) }
            return false
        }
        let settled = !closedByDisk && pending.isEmpty
        guard !settled || file.clients[index].receiptEnabled != enabled else { return true }
        var next = file
        next.clients[index].receivesDrafts = enabled
        guard enabled else { return deny(next, .appReceiptOff(id)) }
        guard grant(next, byUser: false) else { return false }
        pending.removeAll { $0 == .appReceiptOff(id) }
        return true
    }

    /// A reconnect that cannot be recorded is still valid for this run.
    func touch(_ id: UUID) {
        guard let index = file.clients.firstIndex(where: { $0.id == id }) else { return }
        var next = file
        next.clients[index].lastSeen = now()
        _ = commit(next, byUser: false, denial: false)
    }

    /// Forgetting revokes the key: it is refused until the user approves a new
    /// request from it, and a restored older copy does not bring it back. Fails
    /// closed in memory if the disk write fails.
    @discardableResult
    func forget(_ id: UUID) -> Bool {
        guard let client = file.clients.first(where: { $0.id == id }) else { return false }
        return forget(keyID: client.keyID)
    }

    /// Also used when the row is not loaded right now; the key stays revoked.
    @discardableResult
    func forget(keyID: String) -> Bool {
        var next = file
        Self.apply(.revoke(keyID), to: &next)
        return deny(next, .revoke(keyID))
    }

    private static func apply(_ denial: Denial, to file: inout File) {
        switch denial {
        case .receiptOff:
            file.autoReceive = false
            file.receiptChoice = .off
        case .appReceiptOff(let id):
            if let index = file.clients.firstIndex(where: { $0.id == id }) { file.clients[index].receivesDrafts = false }
        case .revoke(let keyID):
            file.clients.removeAll { $0.keyID == keyID }
            if !file.revoked.contains(keyID) { file.revoked.append(keyID) }
        }
    }

    /// The file records this denial. One app's off is recorded only by a file
    /// that has that app's row.
    private static func holds(_ file: File, _ denial: Denial) -> Bool {
        switch denial {
        case .receiptOff:
            return !file.autoReceive && file.receiptChoice == .off
        case .appReceiptOff(let id):
            return file.clients.first(where: { $0.id == id }).map { !$0.receiptEnabled } ?? false
        case .revoke(let keyID):
            return file.revoked.contains(keyID) && !file.clients.contains { $0.keyID == keyID }
        }
    }

    private static func revoke(_ keyID: String, in file: inout File) {
        if !file.revoked.contains(keyID) { file.revoked.append(keyID) }
    }

    /// A denial is in effect here at once and stays pending until a re-read of
    /// the file shows it. Nothing is written in place of a file that vanished or
    /// could not be read; the denial applies to it when it is back.
    private func deny(_ next: File, _ denial: Denial) -> Bool {
        if !pending.contains(denial) { pending.append(denial) }
        file = next
        if !closedByDisk { _ = commit(next, byUser: false, denial: true) }
        guard pending.contains(denial) else { return true }
        // Try again at the next check, even if nothing else changes the file.
        if !closedByDisk || readFailed { needsAdopt = true }
        return false
    }

    /// Nothing is written over a file that could not be read, except a user's
    /// turning receipt on, which replaces it with a new list.
    /// Something that opens a connection counts only once the file is read back
    /// holding it; otherwise the file is read again (with pending denials applied
    /// on top) and the grant is refused.
    private func grant(_ next: File, byUser: Bool) -> Bool {
        let before = file
        guard commit(next, byUser: byUser, denial: false) else { return false }
        guard lastCommitSeen else {
            // Nothing granted stays in memory, even if the file is now gone.
            file = before
            adoptDisk()
            return false
        }
        return true
    }

    /// This run wrote a file where the previous one had vanished; until another
    /// file shows up there, its own writes do not settle pending denials.
    private var recreated = false

    private func commit(_ next: File, byUser: Bool, denial: Bool) -> Bool {
        lastCommitSeen = false
        // A file written where the last one vanished may be replaced by the
        // original again, so pending denials are not settled by it.
        let replacingMissing = closedByDisk && !readFailed
        if replacingMissing { recreated = true }
        guard !readFailed || byUser else {
            needsAdopt = true
            return false
        }
        // Never replace the file with one that could not be read back. Near the
        // limit only the most important revocations are written; the rest stay in
        // effect here and pending.
        var toWrite = next
        if denial || readFailed {
            // A denial, or the user's turning receipt on over an unreadable file.
            if Self.encodedSize(next) > maxFileBytes - Self.flagReserveBytes {
                let asked = Set(pending.compactMap { item -> String? in
                    if case .revoke(let keyID) = item { return keyID }
                    return nil
                })
                guard let fitted = Self.fitting(next, lastGood: lastGood, saved: savedRevoked, asked: asked, limit: maxFileBytes) else {
                    if !pending.isEmpty { needsAdopt = true }
                    return false
                }
                toWrite = fitted
            }
        } else if Self.encodedSize(next) > maxFileBytes - Self.reserveBytes {
            // Not a denial: only the revocations the file holds are written, and
            // the file may not grow past the limit less the reserve.
            let base = onDisk ?? lastGood
            let keep = Set((base?.revoked ?? []) + (base?.clients ?? []).map(\.keyID))
            toWrite.revoked = next.revoked.filter { keep.contains($0) }
            let bound = min(maxFileBytes, max(maxFileBytes - Self.reserveBytes, base.map(Self.encodedSize) ?? 0))
            guard Self.encodedSize(toWrite) <= bound else {
                if !pending.isEmpty { needsAdopt = true }
                return false
            }
        }
        if toWrite != next, !readFailed, !closedByDisk, toWrite == onDisk, diskStamp != nil, Self.stamp(url) == diskStamp {
            // Nothing more fits: the file already holds all it can.
            file = next
            needsAdopt = false
            lastCommitSeen = true
            if !recreated { pending.removeAll { Self.holds(toWrite, $0) } }
            return true
        }
        guard let bytes = try? JSONEncoder().encode(toWrite), bytes.count <= maxFileBytes,
              (try? write(bytes, url)) != nil else {
            if !pending.isEmpty { needsAdopt = true }
            return false
        }
        file = next
        readFailed = false
        closedByDisk = false
        // Remember the file only if it is what was just written. Otherwise (another
        // writer got in between, or it is gone) the next check reads it again and
        // the user's denials are applied to it once more.
        if case .loaded(let disk, let stamp) = Self.readDisk(url, limit: maxFileBytes), disk == toWrite {
            diskStamp = stamp
            onDisk = disk
            lastGood = disk
            savedRevoked.formUnion(disk.revoked)
            needsAdopt = false
            lastCommitSeen = true
            if !recreated { pending.removeAll { Self.holds(toWrite, $0) } }
        } else {
            needsAdopt = true
        }
        return true
    }

    /// The file as this instance last read or wrote it.
    private var onDisk: File?
    /// The last file read or written intact, kept while the file is missing or
    /// unreadable: what it held is still what the fit keeps first.
    private var lastGood: File?
    /// Every revocation this run has seen in an intact file, also one a restored
    /// copy dropped since: the fit keeps these before any other.
    private var savedRevoked: Set<String> = []

    /// The last write was read back unchanged.
    private var lastCommitSeen = false

    /// Denials made here that the file does not hold yet.
    var hasUnsavedDenials: Bool { !pending.isEmpty }

    private static func readDisk(_ url: URL, limit maxFileBytes: Int) -> Disk {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unreadable(nil) }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var meta = stat()
        guard fstat(fd, &meta) == 0 else { return .unreadable(nil) }
        let fileStamp = stamp(meta)
        guard (meta.st_mode & S_IFMT) == S_IFREG, meta.st_uid == getuid(),
              meta.st_nlink == 1, meta.st_mode & 0o777 == 0o600, meta.st_size > 0, meta.st_size <= maxFileBytes
        else { return .unreadable(fileStamp) }
        // A read error may be passing; only bytes that do not parse keep the stamp.
        guard let bytes = try? reader.read(upToCount: maxFileBytes + 1) else { return .unreadable(nil) }
        guard bytes.count <= maxFileBytes,
              let loaded = try? JSONDecoder().decode(File.self, from: bytes), loaded.version == 1,
              loaded.clients.count <= maxClients,
              loaded.clients.allSatisfy({ AgentPairingProof.keyID($0.publicKey) == $0.keyID }),
              Set(loaded.clients.map(\.keyID)).count == loaded.clients.count,
              Set(loaded.clients.map(\.id)).count == loaded.clients.count else { return .unreadable(fileStamp) }
        let registeredHosts = loaded.clients.map(\.host).filter { $0.hasPrefix(AgentPairing.registeredHostPrefix) }
        guard Set(registeredHosts).count == registeredHosts.count else { return .unreadable(fileStamp) }
        return .loaded(loaded, fileStamp)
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
