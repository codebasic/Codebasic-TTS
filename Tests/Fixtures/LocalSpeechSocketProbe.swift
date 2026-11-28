import Darwin
import Foundation

/// LocalSpeechGate (same source file) needs an AppState; this one never synthesizes.
@MainActor final class AppState {
    enum Phase { case idle, synthesizing }
    enum PlaybackMode { case tts, explain }
    var phase: Phase = .idle
    var playbackMode: PlaybackMode = .explain
    var isBusy: Bool { phase != .idle }
    var explaining = false
    var normalizing = false
    func synthesize(_ text: String, displayText: String? = nil, preserveLiteral: Bool = false) { preconditionFailure("no synthesis in the fixture") }
}

/// The real LocalSpeechSocket with a stub handler: nothing is synthesized or played.
@main enum LocalSpeechSocketProbe {
    static func main() {
        let socket = LocalSpeechSocket(handler: { _, _ in "accepted" })
        guard socket.start() else { print("socket-unavailable"); exit(3) }
        print("ready"); fflush(stdout)
        Thread.detachNewThread {
            while let line = readLine(), line != "quit" {}
            DispatchQueue.main.async { socket.stop(); exit(0) }
        }
        dispatchMain()
    }
}
