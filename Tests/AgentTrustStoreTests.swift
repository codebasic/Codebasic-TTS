import CryptoKit
import Foundation

/// An approved agent app stays approved across restarts and idle time until the
/// user revokes it; approvals of different apps stay independent.
@main struct AgentTrustStoreTests {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let url = directory.appendingPathComponent("agent-clients.json")
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        func store() -> AgentTrustStore { AgentTrustStore(url: url, now: { clock }) }
        let hostA = AgentPairing.registeredHostPrefix + "team.ABCDE12345:com.example.agent-a"
        let hostB = AgentPairing.registeredHostPrefix + "team.ABCDE12345:com.example.agent-b"
        let keyA = P256.Signing.PrivateKey().publicKey.x963Representation
        let keyB = P256.Signing.PrivateKey().publicKey.x963Representation
        let idA = AgentPairingProof.keyID(keyA)!, idB = AgentPairingProof.keyID(keyB)!

        let first = store()
        let a = try first.trust(publicKey: keyA, label: "Agent", host: hostA)
        let b = try first.trust(publicKey: keyB, label: "Agent", host: hostB)
        precondition(a.id != b.id)

        // A year without reconnecting and an app restart keep the approval.
        clock = clock.addingTimeInterval(365 * 24 * 3600)
        let reopened = store()
        precondition(reopened.lookup(keyID: idA, host: hostA) == .trusted(reopened.clients.first { $0.id == a.id }!))
        precondition(reopened.lookup(keyID: idB, host: hostB) != .unknown)

        // The same key presented through another app is not the approved app.
        precondition(reopened.lookup(keyID: idA, host: hostB) == .hostChanged)

        // Revoking A leaves B approved, also after a restart.
        precondition(reopened.forget(a.id))
        let afterRevoke = store()
        precondition(afterRevoke.lookup(keyID: idA, host: hostA) == .revoked)
        if case .trusted = afterRevoke.lookup(keyID: idB, host: hostB) {} else { preconditionFailure("B lost approval") }
        // Receipt choice (#31): a first launch may connect by itself, the user's
        // off sticks, and an older file saved as off stays off with a notice.
        let fresh = AgentTrustStore(url: directory.appendingPathComponent("fresh.json"))
        precondition(fresh.receiptChoice == .auto && !fresh.autoReceive && !fresh.legacyReceiptOff)
        precondition(fresh.setAutoReceive(true, byUser: false) && fresh.receiptChoice == .auto)
        precondition(fresh.setAutoReceive(false) && fresh.receiptChoice == .off)
        let freshAgain = AgentTrustStore(url: directory.appendingPathComponent("fresh.json"))
        precondition(freshAgain.receiptChoice == .off && !freshAgain.autoReceive && !freshAgain.legacyReceiptOff)
        precondition(freshAgain.setAutoReceive(true) && freshAgain.receiptChoice == .auto)

        let legacyURL = directory.appendingPathComponent("legacy.json")
        try AgentTrustStore.writePrivately(Data(#"{"version":1,"autoReceive":false,"clients":[],"revoked":[]}"#.utf8), legacyURL)
        let legacy = AgentTrustStore(url: legacyURL)
        precondition(legacy.receiptChoice == .off && legacy.legacyReceiptOff)
        precondition(legacy.setAutoReceive(true) && !legacy.legacyReceiptOff && legacy.receiptChoice == .auto)
        try AgentTrustStore.writePrivately(Data(#"{"version":1,"autoReceive":true,"clients":[],"revoked":[]}"#.utf8), legacyURL)
        precondition(AgentTrustStore(url: legacyURL).receiptChoice == .auto)

        // A standby instance that takes the socket over adopts what the previous
        // holder saved; an unreadable file then means no trust and receipt off.
        let sharedURL = directory.appendingPathComponent("shared.json")
        let holder = AgentTrustStore(url: sharedURL), standby = AgentTrustStore(url: sharedURL)
        let sharedKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let sharedClient = try holder.trust(publicKey: sharedKey, label: "Agent", host: hostA)
        precondition(holder.setAutoReceive(true))
        precondition(holder.forget(sharedClient.id) && holder.setAutoReceive(false))
        standby.adoptDisk()
        precondition(standby.clients.isEmpty && !standby.autoReceive && standby.receiptChoice == .off)
        precondition(standby.lookup(keyID: AgentPairingProof.keyID(sharedKey)!, host: hostA) == .revoked)
        precondition(!standby.setAutoReceive(true, byUser: false) && !standby.autoReceive)
        let onBadFile = AgentTrustStore(url: directory.appendingPathComponent("fresh.json"))
        // A change saved by the holder is noticed; a deleted file after
        // approvals were known means no trust, with the revocation kept.
        let readd = try holder.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "B", host: hostB)
        precondition(!holder.changedOnDisk && standby.changedOnDisk)
        standby.adoptDisk()
        precondition(standby.clients.map(\.id) == [readd.id] && !standby.changedOnDisk)
        let lastClient = try standby.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "C", host: hostA)
        precondition(standby.clients.map(\.id) == [readd.id, lastClient.id])
        precondition(unlink(sharedURL.path) == 0 && standby.changedOnDisk)
        standby.adoptDisk()
        precondition(standby.clients.isEmpty && standby.receiptChoice == .off && !standby.autoReceive)
        precondition(standby.lookup(keyID: AgentPairingProof.keyID(sharedKey)!, host: hostA) == .revoked)
        precondition(chmod(directory.appendingPathComponent("fresh.json").path, 0o644) == 0)
        let freshURL = directory.appendingPathComponent("fresh.json")
        let freshBytes = try Data(contentsOf: freshURL)
        onBadFile.adoptDisk()
        precondition(onBadFile.clients.isEmpty && onBadFile.receiptChoice == .off && !onBadFile.autoReceive)
        // Nothing is written over a file that could not be read by itself, and it
        // is adopted again once it can be.
        precondition(onBadFile.readFailed && !onBadFile.setAutoReceive(true, byUser: false) && !onBadFile.changedOnDisk)
        let bytesAfterRefusal = try Data(contentsOf: freshURL)
        precondition(bytesAfterRefusal == freshBytes)
        precondition(chmod(freshURL.path, 0o600) == 0 && onBadFile.changedOnDisk)
        onBadFile.adoptDisk()
        precondition(onBadFile.autoReceive && onBadFile.receiptChoice == .auto && !onBadFile.changedOnDisk)
        // A user's off while the file cannot be read is not written over it; it
        // is applied to the file once it can be read again.
        precondition(chmod(freshURL.path, 0o644) == 0)
        onBadFile.adoptDisk()
        precondition(onBadFile.readFailed && !onBadFile.setAutoReceive(false) && onBadFile.readFailed)
        precondition(chmod(freshURL.path, 0o600) == 0)
        onBadFile.adoptDisk()
        precondition(!onBadFile.readFailed && !onBadFile.autoReceive && onBadFile.receiptChoice == .off && !onBadFile.changedOnDisk)
        let afterUserOff = AgentTrustStore(url: freshURL)
        precondition(afterUserOff.receiptChoice == .off && !afterUserOff.autoReceive && !afterUserOff.readFailed)
        // A corrupt file at launch is no trust; only the user turning receipt on
        // replaces it.
        let corruptURL = directory.appendingPathComponent("corrupt.json")
        try AgentTrustStore.writePrivately(Data("{".utf8), corruptURL)
        let corrupt = AgentTrustStore(url: corruptURL)
        precondition(corrupt.readFailed && corrupt.receiptChoice == .off && !corrupt.setAutoReceive(true, byUser: false))
        precondition(!corrupt.setAutoReceive(false) && corrupt.readFailed)
        precondition(corrupt.setAutoReceive(true) && !corrupt.readFailed && AgentTrustStore(url: corruptURL).autoReceive)

        // A denial that failed to save is tried again at the next check even when
        // nothing else changed the file, and survives a restart once saved.
        var spaceLeft = true
        let retryURL = directory.appendingPathComponent("retry-denial.json")
        let retrying = AgentTrustStore(url: retryURL, write: { bytes, url in
            guard spaceLeft else { throw POSIXError(.ENOSPC) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        let retried = try retrying.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "R", host: hostA)
        precondition(retrying.setAutoReceive(true) && !retrying.changedOnDisk)
        spaceLeft = false
        precondition(!retrying.forget(retried.id) && !retrying.setAutoReceive(false) && retrying.changedOnDisk)
        spaceLeft = true
        retrying.adoptDisk()
        precondition(!retrying.changedOnDisk)
        let retryReopened = AgentTrustStore(url: retryURL)
        precondition(!retryReopened.autoReceive && retryReopened.lookup(keyID: retried.keyID, host: hostA) == .revoked)
        // A later on by the user is not undone by an off that was never saved.
        precondition(retrying.setAutoReceive(true))
        spaceLeft = false
        precondition(!retrying.setAutoReceive(false))
        spaceLeft = true
        precondition(retrying.setAutoReceive(true) && retrying.autoReceive && !retrying.changedOnDisk)
        retrying.adoptDisk()
        precondition(retrying.autoReceive && AgentTrustStore(url: retryURL).autoReceive)
        // Nothing is written in place of a missing file; an unsaved denial stays
        // and applies to the file when it is restored.
        let beforeGone = try Data(contentsOf: retryURL)
        spaceLeft = false
        precondition(!retrying.setAutoReceive(false))
        precondition(unlink(retryURL.path) == 0)
        spaceLeft = true
        retrying.adoptDisk()
        precondition(retrying.hasUnsavedDenials && access(retryURL.path, F_OK) != 0)
        try AgentTrustStore.writePrivately(beforeGone, retryURL)
        retrying.adoptDisk()
        precondition(!retrying.changedOnDisk && AgentTrustStore(url: retryURL).receiptChoice == .off)
        // One app's unsaved off survives a file without that app's row, and
        // applies when the row comes back.
        let rowURL = directory.appendingPathComponent("row.json")
        var rowWritable = true
        let rows = AgentTrustStore(url: rowURL, write: { bytes, url in
            guard rowWritable else { throw POSIXError(.ENOSPC) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        let rowApp = try rows.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "A", host: hostA)
        let withRow = try Data(contentsOf: rowURL)
        rowWritable = false
        precondition(!rows.setReceiptEnabled(false, for: rowApp.id))
        var withoutRow = try JSONDecoder().decode(AgentTrustStore.File.self, from: withRow)
        withoutRow.clients = []
        try AgentTrustStore.writePrivately(JSONEncoder().encode(withoutRow), rowURL)
        rowWritable = true
        rows.adoptDisk()
        precondition(rows.clients.isEmpty && rows.hasUnsavedDenials)
        try AgentTrustStore.writePrivately(withRow, rowURL)
        rows.adoptDisk()
        precondition(rows.clients.map(\.receiptEnabled) == [false] && !rows.hasUnsavedDenials)
        precondition(AgentTrustStore(url: rowURL).clients.map(\.receiptEnabled) == [false])
        // The same off clicked right after the file vanished is kept too, and
        // nothing is written in its place.
        let rowApp2 = try rows.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "B", host: hostB)
        let withRow2 = try Data(contentsOf: rowURL)
        precondition(unlink(rowURL.path) == 0)
        rows.adoptDisk()
        precondition(!rows.setReceiptEnabled(false, for: rowApp2.id) && rows.hasUnsavedDenials && access(rowURL.path, F_OK) != 0)
        try AgentTrustStore.writePrivately(withRow2, rowURL)
        rows.adoptDisk()
        precondition(rows.clients.first { $0.id == rowApp2.id }?.receiptEnabled == false && !rows.hasUnsavedDenials)
        // Receipt off and a revocation clicked right after the file vanished are
        // kept and apply when it is back; nothing is written in its place.
        precondition(rows.setAutoReceive(true))
        let rowApp3 = try rows.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "C",
                                     host: AgentPairing.registeredHostPrefix + "team.ABCDE12345:com.example.agent-c")
        let beforeVanish = try Data(contentsOf: rowURL)
        precondition(unlink(rowURL.path) == 0)
        rows.adoptDisk()
        precondition(!rows.setAutoReceive(false) && !rows.forget(keyID: rowApp3.keyID) && access(rowURL.path, F_OK) != 0)
        try AgentTrustStore.writePrivately(beforeVanish, rowURL)
        rows.adoptDisk()
        precondition(!rows.autoReceive && rows.lookup(keyID: rowApp3.keyID, host: rowApp3.host) == .revoked && !rows.hasUnsavedDenials)
        // An app's off for a row missing from a readable file is kept as well.
        let rowFile = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: rowURL))
        var lacking = rowFile
        lacking.clients.removeAll { $0.id == rowApp.id }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(lacking), rowURL)
        rows.adoptDisk()
        precondition(rows.setReceiptEnabled(true, for: rowApp2.id))
        precondition(!rows.setReceiptEnabled(false, for: rowApp.id) && rows.hasUnsavedDenials)

        // A denial that could not be saved is applied again on top of the file:
        // revocations are never dropped, so a long list keeps every entry and gains it.
        var fullWritable = true
        let fullURL = directory.appendingPathComponent("full.json")
        let full = AgentTrustStore(url: fullURL, write: { bytes, url in
            guard fullWritable else { throw POSIXError(.EIO) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        let kept = try full.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "K", host: hostA)
        let fullCopy = try Data(contentsOf: fullURL)
        fullWritable = false
        precondition(!full.forget(kept.id) && full.lookup(keyID: kept.keyID, host: hostA) == .revoked)
        var older = try JSONDecoder().decode(AgentTrustStore.File.self, from: fullCopy)
        older.revoked = (0..<64).map { "old-\($0)" }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(older), fullURL)
        fullWritable = true
        full.adoptDisk()
        precondition(full.lookup(keyID: kept.keyID, host: hostA) == .revoked && full.clients.isEmpty)
        let fullAgain = AgentTrustStore(url: fullURL)
        precondition(fullAgain.lookup(keyID: kept.keyID, host: hostA) == .revoked)
        precondition(fullAgain.file.revoked.count == 64 + 1 && fullAgain.file.revoked.contains("old-0")
                     && fullAgain.file.revoked.contains("old-\(64 - 1)") && fullAgain.file.revoked.contains(kept.keyID))

        // A failed write-back is tried again at the next check. Unsaved denials
        // survive an unreadable file and apply to what is read afterwards; an app
        // approved elsewhere in the meantime is kept.
        var writable = true
        let flakyURL = directory.appendingPathComponent("flaky.json")
        let flaky = AgentTrustStore(url: flakyURL, write: { bytes, url in
            guard writable else { throw POSIXError(.EIO) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        let stay = try flaky.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "S", host: hostA)
        let gone = try flaky.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "G", host: hostB)
        precondition(flaky.setAutoReceive(true))
        let elsewhere = try AgentTrustStore(url: directory.appendingPathComponent("elsewhere.json"))
            .trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "E",
                   host: AgentPairing.registeredHostPrefix + "team.ABCDE12345:com.example.agent-e")
        var withElsewhere = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: flakyURL))
        withElsewhere.clients.append(elsewhere)
        writable = false
        precondition(!flaky.setReceiptEnabled(false, for: stay.id) && !flaky.forget(gone.id) && !flaky.setAutoReceive(false))
        try AgentTrustStore.writePrivately(JSONEncoder().encode(withElsewhere), flakyURL)
        flaky.adoptDisk()
        precondition(flaky.changedOnDisk && flaky.clients.map(\.id) == [stay.id, elsewhere.id] && !flaky.autoReceive)
        precondition(chmod(flakyURL.path, 0o644) == 0)
        flaky.adoptDisk()
        precondition(flaky.readFailed && flaky.clients.isEmpty)
        precondition(chmod(flakyURL.path, 0o600) == 0)
        writable = true
        flaky.adoptDisk()
        precondition(!flaky.readFailed && flaky.clients.map(\.id) == [stay.id, elsewhere.id] && !flaky.autoReceive && !flaky.changedOnDisk)
        let flakyAgain = AgentTrustStore(url: flakyURL)
        precondition(flakyAgain.clients.map(\.id) == [stay.id, elsewhere.id] && !flakyAgain.autoReceive)
        precondition(!flakyAgain.clients[0].receiptEnabled && flakyAgain.clients[1].receiptEnabled)
        precondition(flakyAgain.lookup(keyID: gone.keyID, host: hostB) == .revoked)
        // A file that vanishes while a write-back is pending is still noticed.
        let vanishing = AgentTrustStore(url: flakyURL, write: { _, _ in throw POSIXError(.EIO) })
        precondition(!vanishing.forget(elsewhere.id))
        try AgentTrustStore.writePrivately(Data(contentsOf: flakyURL), flakyURL)
        vanishing.adoptDisk()
        precondition(vanishing.changedOnDisk && vanishing.clients.map(\.id) == [stay.id])
        precondition(unlink(flakyURL.path) == 0 && vanishing.changedOnDisk)
        vanishing.adoptDisk()
        precondition(vanishing.clients.isEmpty && !vanishing.autoReceive)

        // A saved revocation survives the file being removed and an older copy
        // (from before the revocation, receipt on) being put back: the key stays
        // revoked, its row does not come back, and the file is written again.
        let restoreURL = directory.appendingPathComponent("restore.json")
        let restoring = AgentTrustStore(url: restoreURL)
        let keptKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let revokedKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let keptRow = try restoring.trust(publicKey: keptKey, label: "K", host: hostA)
        let revokedRow = try restoring.trust(publicKey: revokedKey, label: "R", host: hostB)
        precondition(restoring.setAutoReceive(true))
        let beforeRevoke = try Data(contentsOf: restoreURL)
        precondition(restoring.forget(revokedRow.id) && !restoring.hasUnsavedDenials)
        precondition(unlink(restoreURL.path) == 0)
        restoring.adoptDisk()
        precondition(restoring.clients.isEmpty && restoring.lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)
        try AgentTrustStore.writePrivately(beforeRevoke, restoreURL)
        restoring.adoptDisk()
        precondition(restoring.lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)
        precondition(restoring.clients.map(\.id) == [keptRow.id] && !restoring.changedOnDisk)
        precondition(!restoring.setReceiptEnabled(true, for: revokedRow.id))
        let restoredAgain = AgentTrustStore(url: restoreURL)
        precondition(restoredAgain.lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)
        precondition(restoredAgain.clients.map(\.id) == [keptRow.id])
        // The same when the old copy comes back while this instance holds it in
        // memory (no missing period in between).
        try AgentTrustStore.writePrivately(beforeRevoke, restoreURL)
        restoring.adoptDisk()
        precondition(restoring.lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)
        precondition(AgentTrustStore(url: restoreURL).lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)

        // An instance that does not hold the socket only reads: the old copy stays
        // on disk until it takes the socket over, while the key is revoked for it.
        try AgentTrustStore.writePrivately(beforeRevoke, restoreURL)
        let standbyReader = restoring
        standbyReader.adoptDisk(writeBack: false)
        precondition(standbyReader.lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)
        let untouched = try Data(contentsOf: restoreURL)
        precondition(untouched == beforeRevoke && standbyReader.hasUnsavedDenials)
        standbyReader.adoptDisk()
        precondition(!standbyReader.hasUnsavedDenials && !standbyReader.changedOnDisk)
        precondition(AgentTrustStore(url: restoreURL).lookup(keyID: revokedRow.keyID, host: hostB) == .revoked)

        // Putting a known revocation back is retried when the write fails, so a
        // restart afterwards does not bring the old approval back.
        let restoreRetryURL = directory.appendingPathComponent("retry.json")
        var restoreRetryWritable = true
        let restoreRetrying = AgentTrustStore(url: restoreRetryURL, write: { bytes, url in
            guard restoreRetryWritable else { throw POSIXError(.EIO) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        _ = try restoreRetrying.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "K", host: hostA)
        let restoreRetryRevoked = try restoreRetrying.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "R", host: hostB)
        let restoreRetryBefore = try Data(contentsOf: restoreRetryURL)
        precondition(restoreRetrying.forget(restoreRetryRevoked.id) && !restoreRetrying.hasUnsavedDenials)
        try AgentTrustStore.writePrivately(restoreRetryBefore, restoreRetryURL)
        restoreRetryWritable = false
        restoreRetrying.adoptDisk()
        precondition(restoreRetrying.lookup(keyID: restoreRetryRevoked.keyID, host: hostB) == .revoked)
        precondition(restoreRetrying.hasUnsavedDenials && restoreRetrying.changedOnDisk)
        restoreRetryWritable = true
        restoreRetrying.adoptDisk()
        precondition(!restoreRetrying.hasUnsavedDenials && !restoreRetrying.changedOnDisk)
        precondition(AgentTrustStore(url: restoreRetryURL).lookup(keyID: restoreRetryRevoked.keyID, host: hostB) == .revoked)

        // Merging a list that differs by one entry keeps both the known one and
        // everything on disk.
        let capURL = directory.appendingPathComponent("cap.json")
        let capped = AgentTrustStore(url: capURL)
        for index in 0..<64 { precondition(capped.forget(keyID: "R\(index)")) }
        var shifted = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: capURL))
        shifted.revoked = (1...64).map { "R\($0)" }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(shifted), capURL)
        capped.adoptDisk()
        precondition(!capped.hasUnsavedDenials && !capped.changedOnDisk)
        let cappedAgain = AgentTrustStore(url: capURL)
        for index in 0...64 {
            precondition(cappedAgain.lookup(keyID: "R\(index)", host: hostA) == .revoked)
        }

        // A standby that remembers older revocations takes over a file holding
        // newer ones: the merge keeps every entry once (nothing is ever trimmed, so
        // their order does not matter), and the next revocation is added to them.
        let takeoverURL = directory.appendingPathComponent("takeover.json")
        var olderList = AgentTrustStore.File()
        olderList.revoked = (0..<64).map { "older-\($0)" }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(olderList), takeoverURL)
        let rememberer = AgentTrustStore(url: takeoverURL)
        var newerList = AgentTrustStore.File()
        newerList.revoked = (0..<64).map { "newer-\($0)" }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(newerList), takeoverURL)
        let bothLists = Set(olderList.revoked + newerList.revoked)
        rememberer.adoptDisk(writeBack: false)
        precondition(Set(rememberer.file.revoked) == bothLists && rememberer.file.revoked.count == bothLists.count)
        rememberer.adoptDisk()
        precondition(!rememberer.hasUnsavedDenials && Set(rememberer.file.revoked) == bothLists
                     && rememberer.file.revoked.count == bothLists.count)
        precondition(rememberer.forget(keyID: "latest"))
        let takenOver = AgentTrustStore(url: takeoverURL)
        for keyID in olderList.revoked + newerList.revoked + ["latest"] {
            precondition(takenOver.lookup(keyID: keyID, host: hostA) == .revoked)
        }
        precondition(takenOver.file.revoked.last == "latest")

        // Thousands of revocations: none is ever dropped. With 2,048 already saved,
        // a revocation whose first write fails is saved once writing works, and a
        // restored backup taken before it (with the app's row) does not bring the
        // app back. A file that would pass the read limit is never written.
        let bigList = (0..<2048).map { String(format: "%064d", $0) }
        let bigURL = directory.appendingPathComponent("big.json")
        var bigWritable = true
        let big = AgentTrustStore(url: bigURL, write: { bytes, url in
            guard bigWritable else { throw POSIXError(.EIO) }
            try AgentTrustStore.writePrivately(bytes, url)
        })
        let bigApp = try big.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "C", host: hostA)
        var bigFile = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: bigURL))
        bigFile.revoked = bigList
        try AgentTrustStore.writePrivately(JSONEncoder().encode(bigFile), bigURL)
        big.adoptDisk()
        let bigBackup = try Data(contentsOf: bigURL)
        bigWritable = false
        precondition(!big.forget(bigApp.id) && big.lookup(keyID: bigApp.keyID, host: hostA) == .revoked)
        bigWritable = true
        big.adoptDisk()
        precondition(!big.hasUnsavedDenials && big.clients.isEmpty)
        try AgentTrustStore.writePrivately(bigBackup, bigURL)
        big.adoptDisk()
        precondition(!big.hasUnsavedDenials && big.clients.isEmpty)
        let bigAgain = AgentTrustStore(url: bigURL)
        precondition(bigAgain.clients.isEmpty && bigAgain.file.revoked.count == bigList.count + 1)
        precondition(bigAgain.lookup(keyID: bigApp.keyID, host: hostA) == .revoked)
        for keyID in bigList { precondition(bigAgain.lookup(keyID: keyID, host: hostA) == .revoked) }
        // Near the limit (a file from elsewhere, within 1 KiB of it): a new
        // revocation of an app without a row stays in effect here and pending,
        // and nothing the file held is pushed out for it.
        let smallLimit = 256 * 1024
        let nearLimit = (0..<3900).map { String(format: "%064d", $0) }
        var fullFile = AgentTrustStore.File()
        fullFile.receiptChoice = .auto
        fullFile.revoked = nearLimit
        let limitURL = directory.appendingPathComponent("limit.json")
        try AgentTrustStore.writePrivately(JSONEncoder().encode(fullFile), limitURL)
        let limitBefore = try Data(contentsOf: limitURL)
        precondition(limitBefore.count <= smallLimit && limitBefore.count > smallLimit - AgentTrustStore.flagReserveBytes)
        let atLimit = AgentTrustStore(url: limitURL, maxFileBytes: smallLimit)
        let extraKey = "y" + String(repeating: "0", count: 63)
        precondition(!atLimit.forget(keyID: extraKey) && atLimit.hasUnsavedDenials)
        precondition(atLimit.lookup(keyID: extraKey, host: hostA) == .revoked)
        let limitAfter = try Data(contentsOf: limitURL)
        precondition(limitAfter == limitBefore)

        // An unreadable file is never taken for the last good one: turning receipt
        // on replaces it, keeping every revocation the last readable file held.
        precondition(chmod(limitURL.path, 0o644) == 0)
        atLimit.adoptDisk()
        precondition(atLimit.readFailed)
        precondition(atLimit.setAutoReceive(true) && !atLimit.readFailed && atLimit.autoReceive)
        let replaced = AgentTrustStore(url: limitURL, maxFileBytes: smallLimit)
        precondition(!replaced.readFailed && replaced.autoReceive)
        for keyID in nearLimit { precondition(replaced.lookup(keyID: keyID, host: hostA) == .revoked) }
        precondition(atLimit.hasUnsavedDenials && atLimit.lookup(keyID: extraKey, host: hostA) == .revoked)

        // Saved at a normal size, then revocations pile up through this app's own
        // writes: they stop 1 KiB short of the limit, so turning another app's
        // receipt off afterwards still saves and never pushes the first saved
        // revocation out.
        let growURL = directory.appendingPathComponent("grow.json")
        let growing = AgentTrustStore(url: growURL, maxFileBytes: smallLimit)
        let growApp = try growing.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "G", host: hostA)
        let firstSaved = "k" + String(repeating: "0", count: 63)
        precondition(growing.forget(keyID: firstSaved))
        var grown = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: growURL))
        var growIndex = 0
        while try JSONEncoder().encode(grown).count + 67 <= smallLimit - AgentTrustStore.reserveBytes - 300 {
            grown.revoked.append(String(format: "g%063d", growIndex))
            growIndex += 1
        }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(grown), growURL)
        growing.adoptDisk()
        var growMore = 0
        while growing.forget(keyID: String(format: "h%063d", growMore)) { growMore += 1 }
        precondition(growMore >= 1 && growing.hasUnsavedDenials)
        precondition(growing.setReceiptEnabled(false, for: growApp.id))
        let grownAgain = AgentTrustStore(url: growURL, maxFileBytes: smallLimit)
        precondition(grownAgain.lookup(keyID: firstSaved, host: hostA) == .revoked)
        precondition(grownAgain.clients.count == 1 && !grownAgain.clients[0].receiptEnabled)
        for index in 0..<growMore {
            precondition(grownAgain.lookup(keyID: String(format: "h%063d", index), host: hostA) == .revoked)
        }

        // Two histories that each fit but not together: this instance knows 2,000
        // revocations ending with K, and a restored backup holds 2,000 others plus
        // K's row with receipt on. K stays revoked across a restart.
        let mergeURL = directory.appendingPathComponent("merge-limit.json")
        let merging = AgentTrustStore(url: mergeURL, maxFileBytes: smallLimit)
        let mergeApp = try merging.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "K", host: hostA)
        precondition(merging.setAutoReceive(true))
        var mine = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: mergeURL))
        var theirs = mine
        mine.revoked = (0..<1999).map { String(format: "a%063d", $0) }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(mine), mergeURL)
        merging.adoptDisk()
        precondition(merging.forget(mergeApp.id) && merging.file.revoked.count == 2000)
        theirs.revoked = (0..<2000).map { String(format: "b%063d", $0) }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(theirs), mergeURL)
        merging.adoptDisk()
        // What did not fit on disk stays revoked here and pending.
        precondition(merging.clients.isEmpty && merging.hasUnsavedDenials && !merging.changedOnDisk)
        precondition(merging.lookup(keyID: String(format: "a%063d", 0), host: hostA) == .revoked)
        // Two more restores in a row: first a copy without K's row (so K need not
        // be written), then the copy with K's row. K is never trusted again.
        var earlier = theirs
        earlier.clients = []
        earlier.revoked = (0..<2000).map { String(format: "c%063d", $0) }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(earlier), mergeURL)
        merging.adoptDisk()
        precondition(merging.clients.isEmpty && merging.lookup(keyID: mergeApp.keyID, host: hostA) == .revoked)
        precondition(AgentTrustStore(url: mergeURL, maxFileBytes: smallLimit).lookup(keyID: mergeApp.keyID, host: hostA) == .revoked)
        precondition(AgentTrustStore(url: mergeURL, maxFileBytes: smallLimit).clients.isEmpty)
        try AgentTrustStore.writePrivately(JSONEncoder().encode(theirs), mergeURL)
        merging.adoptDisk()
        precondition(merging.clients.isEmpty && merging.lookup(keyID: mergeApp.keyID, host: hostA) == .revoked)
        let mergedAgain = AgentTrustStore(url: mergeURL, maxFileBytes: smallLimit)
        precondition(mergedAgain.clients.isEmpty && mergedAgain.lookup(keyID: mergeApp.keyID, host: hostA) == .revoked)
        for keyID in theirs.revoked { precondition(mergedAgain.lookup(keyID: keyID, host: hostA) == .revoked) }
        for prefix in ["a", "b", "c"] {
            precondition(merging.lookup(keyID: String(format: "\(prefix)%063d", 0), host: hostA) == .revoked)
        }
        let mergedBytes = try Data(contentsOf: mergeURL)
        precondition(mergedBytes.count <= smallLimit)

        // A file from elsewhere exactly at the limit: turning one app's receipt
        // off (one byte more) is still saved, by leaving out its oldest
        // revocation of an app that has no row; the newest stay.
        let capURL2 = directory.appendingPathComponent("at-cap.json")
        let capStore = AgentTrustStore(url: capURL2, maxFileBytes: smallLimit)
        let capApp = try capStore.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "A", host: hostA)
        var capFile = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: capURL2))
        var capIndex = 0
        while try JSONEncoder().encode(capFile).count + 67 <= smallLimit {
            capFile.revoked.append(String(format: "r%063d", capIndex))
            capIndex += 1
        }
        let rest = try smallLimit - JSONEncoder().encode(capFile).count
        if rest >= 4 {
            capFile.revoked.append(String(repeating: "p", count: rest - 3))
        } else {
            let last = capFile.revoked.removeLast()
            capFile.revoked.append(last + String(repeating: "p", count: rest))
        }
        let capBytes = try JSONEncoder().encode(capFile)
        precondition(capBytes.count == smallLimit)
        try AgentTrustStore.writePrivately(capBytes, capURL2)
        capStore.adoptDisk()
        precondition(capStore.setReceiptEnabled(false, for: capApp.id) && !capStore.hasUnsavedDenials)
        let capAgain = AgentTrustStore(url: capURL2, maxFileBytes: smallLimit)
        precondition(capAgain.clients.count == 1 && !capAgain.clients[0].receiptEnabled)
        precondition(capAgain.lookup(keyID: capFile.revoked.last!, host: hostA) == .revoked)
        precondition(capAgain.lookup(keyID: capFile.revoked[0], host: hostA) == .unknown)
        // Revoking the app with a row at the limit is saved too.
        precondition(capStore.forget(capApp.id))
        let capRevoked = AgentTrustStore(url: capURL2, maxFileBytes: smallLimit)
        precondition(capRevoked.clients.isEmpty && capRevoked.lookup(keyID: capApp.keyID, host: hostA) == .revoked)

        // At the limit less the reserve (a restored copy from elsewhere): the
        // user's revocation of an app with no row in it is still saved, but a new
        // approval, which would make the file larger, is refused and the file
        // stays as it was.
        let softURL = directory.appendingPathComponent("soft.json")
        let softStore = AgentTrustStore(url: softURL, maxFileBytes: smallLimit)
        _ = try softStore.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "S", host: hostA)
        var softFile = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: softURL))
        var softIndex = 0
        while try JSONEncoder().encode(softFile).count <= smallLimit - AgentTrustStore.reserveBytes + 200 {
            softFile.revoked.append(String(format: "s%063d", softIndex))
            softIndex += 1
        }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(softFile), softURL)
        softStore.adoptDisk()
        let missingRow = "m" + String(repeating: "0", count: 63)
        precondition(softStore.forget(keyID: missingRow) && !softStore.hasUnsavedDenials)
        let softSaved = AgentTrustStore(url: softURL, maxFileBytes: smallLimit)
        precondition(softSaved.lookup(keyID: missingRow, host: hostA) == .revoked)
        let softBytes = try Data(contentsOf: softURL)
        var approvalRefused = false
        do {
            _ = try softStore.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation, label: "N", host: hostB)
        } catch {
            approvalRefused = (error as? AgentTrustStore.Failure) == .unwritable
        }
        precondition(approvalRefused && softStore.clients.count == 1)
        let softAfter = try Data(contentsOf: softURL)
        precondition(softAfter == softBytes)

        // Approving and revoking apps again and again stops below the limit less
        // the reserve: every revocation is saved and the first one stays.
        let cycleURL = directory.appendingPathComponent("cycle.json")
        let cycling = AgentTrustStore(url: cycleURL, maxFileBytes: smallLimit)
        let firstCycled = "q" + String(repeating: "0", count: 63)
        precondition(cycling.forget(keyID: firstCycled))
        var cycleFile = try JSONDecoder().decode(AgentTrustStore.File.self, from: Data(contentsOf: cycleURL))
        var cycleIndex = 0
        while try JSONEncoder().encode(cycleFile).count + 67 <= smallLimit - AgentTrustStore.reserveBytes - 2000 {
            cycleFile.revoked.append(String(format: "c%063d", cycleIndex))
            cycleIndex += 1
        }
        try AgentTrustStore.writePrivately(JSONEncoder().encode(cycleFile), cycleURL)
        cycling.adoptDisk()
        var cycledKeys: [String] = []
        while cycledKeys.count < 200,
              let cycled = try? cycling.trust(publicKey: P256.Signing.PrivateKey().publicKey.x963Representation,
                                              label: "R", host: hostB) {
            precondition(cycling.forget(cycled.id))
            cycledKeys.append(cycled.keyID)
        }
        precondition(!cycledKeys.isEmpty && cycledKeys.count < 200 && !cycling.hasUnsavedDenials)
        let cycledAgain = AgentTrustStore(url: cycleURL, maxFileBytes: smallLimit)
        precondition(cycledAgain.lookup(keyID: firstCycled, host: hostA) == .revoked && cycledAgain.clients.isEmpty)
        for keyID in cycledKeys { precondition(cycledAgain.lookup(keyID: keyID, host: hostB) == .revoked) }
        let cycleBytes = try Data(contentsOf: cycleURL)
        precondition(cycleBytes.count <= smallLimit - AgentTrustStore.reserveBytes)

        // A restored copy within 1 KiB of the limit that predates a saved
        // revocation: the revocation is written back, since it was saved before.
        let nearRestoreURL = directory.appendingPathComponent("restore-near.json")
        let nearRestoring = AgentTrustStore(url: nearRestoreURL, maxFileBytes: smallLimit)
        let savedBefore = "v" + String(repeating: "0", count: 63)
        precondition(nearRestoring.forget(keyID: savedBefore))
        var restoredCopy = AgentTrustStore.File()
        restoredCopy.receiptChoice = .auto
        var restoredIndex = 0
        while try JSONEncoder().encode(restoredCopy).count + 67 <= smallLimit - 200 {
            restoredCopy.revoked.append(String(format: "w%063d", restoredIndex))
            restoredIndex += 1
        }
        let restoredBytes = try JSONEncoder().encode(restoredCopy)
        precondition(restoredBytes.count > smallLimit - AgentTrustStore.flagReserveBytes)
        try AgentTrustStore.writePrivately(restoredBytes, nearRestoreURL)
        nearRestoring.adoptDisk()
        precondition(!nearRestoring.hasUnsavedDenials)
        let nearRestoredAgain = AgentTrustStore(url: nearRestoreURL, maxFileBytes: smallLimit)
        precondition(nearRestoredAgain.lookup(keyID: savedBefore, host: hostA) == .revoked)
        for keyID in restoredCopy.revoked { precondition(nearRestoredAgain.lookup(keyID: keyID, host: hostA) == .revoked) }

        // Reconnect policy shared with the helper.
        precondition(AgentReconnect.next(after: "receiving_only", attempt: 3) == .done)
        precondition(AgentReconnect.next(after: "ready", attempt: 0) == .done)
        precondition(AgentReconnect.next(after: "revoked", attempt: 0) == .stop)
        precondition(AgentReconnect.next(after: "upgrade_required", attempt: 0) == .stop)
        for status in ["locked", "disabled", "other_agent", "approval_required"] {
            precondition(AgentReconnect.next(after: status, attempt: 5) == .waitForSignal)
        }
        precondition(AgentReconnect.next(after: "app_unavailable", attempt: 0) == .retry(after: 2))
        precondition(AgentReconnect.next(after: "unavailable", attempt: 2) == .retry(after: 8))
        precondition(AgentReconnect.delay(attempt: 7) == 256 && AgentReconnect.delay(attempt: 8) == 300
                     && AgentReconnect.delay(attempt: 1000) == 300)
        precondition(abs(AgentReconnect.jittered(10, unit: 0) - 8) < 1e-9 && abs(AgentReconnect.jittered(10, unit: 1) - 12) < 1e-9)
        precondition(AgentPairing.readyNotification(appID: "com.example.app", uid: 501) == "com.example.app.agent.ready.501")
        print("agent trust store tests passed")
    }
}
