import Foundation
import CryptoKit

/// Order of the discs for lock-screen next/previous. Every disc loops on its own, so there is
/// no play-all or shuffle; next/previous just walks the carousel and wraps at the ends.
enum PlaybackQueue {
    static func nextIndex(after current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return 0 }
        return (current + 1) % count
    }

    static func previousIndex(before current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return 0 }
        return current == 0 ? count - 1 : current - 1
    }
}

/// Volume stepping for the − and + buttons: 1% steps up to 10%, 5% steps above.
enum VolumeStep {
    static func stepped(from percent: Int, up: Bool) -> Int {
        let step = up ? (percent < 10 ? 1 : 5) : (percent <= 10 ? 1 : 5)
        let snapped = Int((Double(percent) / Double(step)).rounded()) * step
        return min(max(snapped + (up ? step : -step), 0), 100)
    }
}

/// Disc rotation as a pure function of time, so the spin can ease up when playback
/// starts and spin down when it pauses without per-frame state.
struct DiscSpin: Equatable {
    static let degreesPerSecond = 360.0 / 2.6
    static let ramp: TimeInterval = 0.6

    var start: Date
    var baseAngle: Double
    var isSpinning: Bool

    static let resting = DiscSpin(start: .distantPast, baseAngle: 0, isSpinning: false)

    func angle(at date: Date) -> Double {
        let elapsed = max(0, date.timeIntervalSince(start))
        let speed = Self.degreesPerSecond
        let ramp = Self.ramp

        if isSpinning {
            let travelled = elapsed < ramp
                ? speed * elapsed * elapsed / (2 * ramp)
                : speed * (elapsed - ramp / 2)
            return baseAngle + travelled
        } else {
            let travelled = elapsed < ramp
                ? speed * (elapsed - elapsed * elapsed / (2 * ramp))
                : speed * ramp / 2
            return baseAngle + travelled
        }
    }

    func transitioned(toSpinning spinning: Bool, at date: Date) -> DiscSpin {
        guard spinning != isSpinning else { return self }
        let current = angle(at: date).truncatingRemainder(dividingBy: 360)
        return DiscSpin(start: date, baseAngle: current, isSpinning: spinning)
    }
}

/// Geometry of the volume ring: a 270° arc that starts at 7:30 and ends at 4:30, clockwise.
enum VolumeDial {
    static let sweep = 270.0
    static let startAngle = -135.0

    /// Percent for a touch at (dx, dy) from the ring's center (y grows downward).
    /// Angles past either end clamp to 0 or 100.
    static func percent(dx: Double, dy: Double) -> Int {
        let angle = atan2(dx, -dy) * 180 / .pi // 0 at 12 o'clock, clockwise positive
        let clamped = min(max(angle, startAngle), startAngle + sweep)
        return Int(((clamped - startAngle) / sweep * 100).rounded())
    }

    /// Angle in degrees from 12 o'clock, clockwise, for a percent.
    static func angle(forPercent percent: Int) -> Double {
        startAngle + sweep * Double(min(max(percent, 0), 100)) / 100
    }
}

/// Where a file starts when you come back to it. Very early and nearly finished positions start
/// from the top, so a file you barely started (or let reach its end) doesn't resume awkwardly.
enum ResumePosition {
    static let minimum: TimeInterval = 5
    static let tailMargin: TimeInterval = 5

    static func start(saved: TimeInterval?, duration: TimeInterval) -> TimeInterval {
        guard let saved, saved.isFinite, saved >= minimum else { return 0 }
        guard duration > 0 else { return saved }
        return saved < duration - tailMargin ? saved : 0
    }
}

/// One of your files. Its place is saved under an id kept with its bookmark, so the place follows
/// the file when it's moved or renamed, and waits while the file can't be reached.
struct SavedFile: Codable {
    var id = UUID().uuidString
    /// Nil once a different file has taken over the location it leads to.
    var bookmark: Data?
    /// Found in Duet's own folder rather than picked, so it's listed only while it's in there.
    var isFolderFile = false
    /// Where it was last seen, as `PlaybackFile` keys.
    var locationKeys: [String] = []
    /// File number and length when last read, to tell this file from another one with its old name.
    var fileNumber: UInt64?
    var length: Double?
    /// False until a place saved under its path or name by an earlier version has moved to the id.
    var hasOldPlaceMoved = false
    /// Where it is now. Not stored.
    var url: URL?

    private enum CodingKeys: String, CodingKey {
        case id, bookmark, isFolderFile, locationKeys, fileNumber, length, hasOldPlaceMoved
    }

    /// Whether two lengths can't belong to the same recording. Unknown lengths prove nothing.
    static func isOtherRecording(_ known: Double?, _ length: Double) -> Bool {
        guard let known, known > 0, length > 0 else { return false }
        return abs(known - length) > max(1, known / 100)
    }
}

/// App container paths change on update. Keep that part out of the identity,
/// and do not store external folder names in preferences.
enum PlaybackFile {
    static func key(_ url: URL, documents: URL = .documentsDirectory) -> String {
        key(path: url.standardizedFileURL.path, documents: documents)
    }

    /// Keys for the location stored in a bookmark, which can be read even when the file can't.
    /// The same path is spelled with or without /private depending on whether the file was there.
    static func keys(bookmark: Data) -> [String] {
        guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path else { return [] }
        let short = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        return [key(path: short), key(path: "/private" + short)]
    }

    private static func key(path: String, documents: URL = .documentsDirectory) -> String {
        let root = documents.standardizedFileURL.path + "/"
        let identity = path.hasPrefix(root) ? "documents/" + path.dropFirst(root.count) : "external" + path
        return "v2/" + Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }

    /// Legacy keys are bare filenames. Never guess which of two copies was playing, or whether it was
    /// one that can't be reached now: `missing` has their names, nil where even that is unknown.
    static func migrate(_ urls: [URL], missing: [String?] = [], positions: inout [String: Double], selection: inout String?) {
        guard !missing.contains(nil) else { return }
        let byName = Dictionary(grouping: urls, by: \.lastPathComponent)
        for (name, matches) in byName where !missing.contains(name) {
            let saved = positions.removeValue(forKey: name)
            let selected = selection == "file:" + name
            guard saved != nil || selected else { continue }
            guard matches.count == 1, let url = matches.first else {
                if selected { selection = nil }
                continue
            }
            let id = key(url)
            if let saved, positions[id] == nil { positions[id] = saved }
            if selected { selection = "file:" + id }
        }
    }

    /// Moves what was saved under a file's location to its id.
    static func move(_ keys: [String], to id: String, positions: inout [String: Double], selection: inout String?) {
        for key in keys {
            if selection == "file:" + key { selection = "file:" + id }
            if positions[id] == nil { positions[id] = positions.removeValue(forKey: key) }
        }
    }
}
