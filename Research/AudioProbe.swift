import AVFoundation
import Foundation

enum ProbeFailure: Error, CustomStringConvertible {
    case check(String)

    var description: String {
        switch self {
        case .check(let message): message
        }
    }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw ProbeFailure.check(message) }
}

/// A standalone API experiment. This is deliberately not an application audio engine.
@main
@MainActor
struct AudioProbe {
    static func main() async throws {
        let paths = CommandLine.arguments.dropFirst()
        try require(!paths.isEmpty, "Provide generated fixture paths")

        for path in paths {
            let url = URL(fileURLWithPath: path)
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let metadata = try await asset.load(.commonMetadata)
            try require(duration.isFinite && duration > 0, "Invalid asset duration")

            let file = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
                throw ProbeFailure.check("Cannot allocate decode buffer")
            }
            try file.read(into: buffer)
            try require(buffer.frameLength > 0, "No decoded PCM frames")

            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = 0 // Exercise the playback pipeline without changing system volume or making sound.
            try require(player.prepareToPlay(), "prepareToPlay failed")
            try require(player.play(), "play failed")
            try await Task.sleep(for: .milliseconds(250))
            try require(player.isPlaying && player.currentTime > 0.05, "Playback clock did not advance")

            player.pause()
            let pausedTime = player.currentTime
            try await Task.sleep(for: .milliseconds(120))
            try require(!player.isPlaying && abs(player.currentTime - pausedTime) < 0.03, "Pause failed")

            let midpoint = player.duration / 2
            player.currentTime = midpoint
            try require(abs(player.currentTime - midpoint) < 0.1, "Seek failed")
            try require(player.play(), "Resume failed")
            try await Task.sleep(for: .milliseconds(180))
            try require(player.currentTime > midpoint + 0.03, "Seek/resume clock did not advance")

            player.currentTime = max(0, player.duration - 0.15)
            try require(player.play(), "End-of-file resume failed")
            try await Task.sleep(for: .milliseconds(600))
            try require(!player.isPlaying, "Player did not stop at end of file")
            player.stop()
            print("PASS \(url.lastPathComponent): duration=\(String(format: "%.3f", duration))s, PCM=\(buffer.frameLength) frames, tags=\(metadata.count), start/pause/seek/resume/EOF")
        }

        let invalid = URL(fileURLWithPath: paths.first!).deletingLastPathComponent()
            .appendingPathComponent("invalid.m4a")
        try Data("This is not an audio file".utf8).write(to: invalid)
        do {
            _ = try AVAudioPlayer(contentsOf: invalid)
            throw ProbeFailure.check("Invalid audio was unexpectedly accepted")
        } catch let failure as ProbeFailure {
            throw failure
        } catch {
            print("PASS invalid.m4a: rejected with a recoverable error")
        }
    }
}
