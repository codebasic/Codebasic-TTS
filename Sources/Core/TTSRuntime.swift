import Darwin
import Foundation

/// Compiled into both ends of the local MCP connection.
enum TTSRuntime {
    #if TTS_FIXTURE_HOME
    // Integration fixtures only: never the installed app's identity.
    static let productionAppID = "com.codebasic.tts.fixture.receiver"
    #else
    static let productionAppID = "com.seongjoo.SelectedTextTTS"
    #endif
    // Three builds, each with its own identity, data folder and sockets:
    //   product — the installed app.
    //   preview — agent workspace only; synthesis, accounts and system hooks are off.
    //   review  — the whole app for trying a change beside the installed one. Only the
    //             system-wide hooks (Services, global hotkeys) are left to the product.
    #if TTS_LOCAL_PREVIEW
    static let isPreview = true
    static let isReview = false
    static let appID = productionAppID + ".preview"
    static let displayName = "Codebasic TTS Preview"
    static let mcpServerName = "codebasic-tts-agent-preview"
    #elseif TTS_LOCAL_REVIEW
    static let isPreview = false
    static let isReview = true
    static let appID = productionAppID + ".review"
    static let displayName = "Codebasic TTS Review"
    static let mcpServerName = "codebasic-tts-agent-review"
    #else
    static let isPreview = false
    static let isReview = false
    static let appID = productionAppID
    static let displayName = "Codebasic TTS"
    static let mcpServerName = "codebasic-tts-agent"
    #endif
    static let helperID = appID + ".agent-helper"
    /// Services and global hotkeys are per-user singletons, so only the product claims them.
    #if TTS_FIXTURE_HOME
    static let registersSystemIntegration = false
    #else
    static let registersSystemIntegration = !isPreview && !isReview
    #endif

    #if TTS_FIXTURE_HOME
    /// Fixture builds keep every per-user file under the fixture's own home.
    /// `NSHomeDirectory()` ignores `HOME`, so the fixture passes it explicitly.
    /// Only fixture builds read this variable; the product never reads a path
    /// from the environment.
    static let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TTS_TEST_HOME"]!, isDirectory: true)
    #else
    /// The account's home from the user database, as the helper reads it.
    /// `NSHomeDirectory()` follows `CFFIXED_USER_HOME`, an environment variable.
    static let home: URL = {
        // The helper finds no key directory without it either; no environment
        // fallback, so the app and the helper never disagree on the folder.
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else {
            preconditionFailure("no home directory for this account")
        }
        return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
    }()
    #endif

    static func applicationSupport(home: URL = TTSRuntime.home) -> URL {
        home.appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(displayName, isDirectory: true)
    }

    static var socketDirectory: String { socketDirectory(uid: getuid()) }

    static func socketDirectory(uid: uid_t) -> String {
        let prefix = isPreview ? "codebasic-tts-preview-mcp" : isReview ? "codebasic-tts-review-mcp" : "codebasic-tts-mcp"
        #if TTS_FIXTURE_HOME
        // Relative to the fixture's working directory: inside its root, and short
        // enough for sockaddr_un in a deeply nested checkout.
        return "\(prefix)-\(uid)"
        #else
        return "/private/tmp/\(prefix)-\(uid)"
        #endif
    }
}
