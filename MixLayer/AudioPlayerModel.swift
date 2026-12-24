import AVFoundation
import Foundation
import MediaPlayer
import UIKit

@MainActor
final class AudioPlayerModel: NSObject, ObservableObject {
    @Published private(set) var soundTracks: [AudioTrack] = []
    @Published private(set) var fileTracks: [AudioTrack] = []
    @Published private(set) var currentTrack: AudioTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var playbackTime: TimeInterval = 0
    @Published private(set) var playbackDuration: TimeInterval = 0
    @Published private(set) var isLoadingFiles = false
    /// False until something has played this session, so the UI can say "Ready" instead of "Paused".
    @Published private(set) var hasStartedPlayback = false
    @Published private(set) var audioProblem: String?
    @Published private(set) var fileImportProblem: String?

    /// Volume as a whole percent, 0...100.
    @Published var volumePercent: Int = 30 {
        didSet {
            let clamped = min(max(volumePercent, 0), 100)
            guard clamped == volumePercent else {
                volumePercent = clamped
                return
            }
            player?.volume = Float(volumePercent) / 100
            defaults.set(volumePercent, forKey: Keys.volume)
        }
    }

    /// Every disc in carousel order: sounds (Noise, Rain, Forest, Ocean), then your files.
    var discTracks: [AudioTrack] { soundTracks + fileTracks }

    private enum Keys {
        static let volume = "volumePercent"
        static let savedFiles = "savedFiles"
        /// The list as earlier versions stored it: bookmarks only.
        static let fileBookmarks = "fileBookmarks"
        static let lastSelection = "lastSelection"
        static let filePositions = "filePositions"
        static let hiddenFolderFiles = "hiddenFolderFiles"
    }

    private let supportedExtensions = Set(["aac", "aif", "aiff", "caf", "flac", "m4a", "m4b", "mp3", "wav"])
    private let metadataCache = AudioMetadataCache()
    private let defaults: UserDefaults
    private var player: AVAudioPlayer?
    /// Everything in Your files, including files that can't be reached right now.
    private var savedFiles: [SavedFile] = []
    private var securityScopedURLs: Set<URL> = []
    private var resumeAfterInterruption = false
    private var isObservingAudioSession = false
    private var notificationTokens: [NSObjectProtocol] = []
    private var progressTimer: Timer?

    /// Where each of your files was last left, keyed by the file's id.
    private var filePositions: [String: Double] = [:]
    private var ticksSinceSave = 0
    /// Audio files in Duet's own folder (On My iPhone › Duet) that you removed from the list.
    private var hiddenFolderFiles: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        filePositions = defaults.dictionary(forKey: Keys.filePositions) as? [String: Double] ?? [:]
        hiddenFolderFiles = Set(defaults.stringArray(forKey: Keys.hiddenFolderFiles) ?? [])
        if defaults.object(forKey: Keys.volume) != nil {
            volumePercent = defaults.integer(forKey: Keys.volume)
        }
        restoreSavedFiles()
    }

    // MARK: - Startup

    func bootstrapLibrary() async {
        startObservingAudioSession()
        configureAudioSession()
        soundTracks = SoundCategory.allCases.flatMap { category in
            SoundCatalog.sounds.filter { $0.category == category }.compactMap { sound in
                sound.url.map { AudioTrack.builtIn(sound, url: $0) }
            }
        }
        await reloadFileTracks()
        restoreLastSelection()
    }

    func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            audioProblem = nil
            logAudioRoute(prefix: "configured")
        } catch {
            audioProblem = "Audio setup failed. Restart Duet."
            print("Duet audio setup failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Your files

    func importFiles(urls: [URL]) {
        var added: [URL] = []
        let listed = Set(savedFiles.filter { !$0.isFolderFile && isReachable($0) }.compactMap(\.url))

        for url in urls where supportedExtensions.contains(url.pathExtension.lowercased()) {
            guard !listed.contains(url) else { continue }

            if securityScopedURLs.contains(url) || url.startAccessingSecurityScopedResource() {
                securityScopedURLs.insert(url)
                added.append(url)
            } else if FileManager.default.isReadableFile(atPath: url.path) {
                added.append(url)
            }
        }

        guard !added.isEmpty else {
            fileImportProblem = urls.isEmpty ? nil : "Those files couldn't be opened. Try picking them again."
            return
        }

        fileImportProblem = nil
        for url in added where isInDuetFolder(url) {
            hiddenFolderFiles.remove(url.lastPathComponent)
        }
        for (url, index) in zip(added, addSavedFiles(at: added, isFolderFile: false)) {
            savedFiles[index].isFolderFile = false
            savedFiles[index].bookmark = (try? url.bookmarkData()) ?? savedFiles[index].bookmark
        }
        saveHiddenFolderFiles()
        saveFiles()

        Task {
            await reloadFileTracks()
        }
    }

    func removeFile(_ track: AudioTrack) {
        filePositions[track.playbackKey] = nil
        defaults.set(filePositions, forKey: Keys.filePositions)
        if isInDuetFolder(track.url) {
            hiddenFolderFiles.insert(track.url.lastPathComponent)
            saveHiddenFolderFiles()
        }
        // The player still has the old location of a file that was moved while playing.
        let wasCurrent = currentTrack == track || currentTrack?.playbackKey == track.playbackKey
        fileTracks.removeAll { $0 == track }
        savedFiles.removeAll { $0.id == track.playbackKey || $0.url == track.url }
        if securityScopedURLs.remove(track.url) != nil {
            track.url.stopAccessingSecurityScopedResource()
        }
        saveFiles()

        if wasCurrent {
            unloadCurrentTrack()
        }
    }

    /// Also forgets the files that can't be reached right now.
    func removeAllFiles() {
        if currentTrack?.source == .file {
            unloadCurrentTrack()
        }
        for url in securityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        securityScopedURLs = []
        for track in fileTracks where isInDuetFolder(track.url) {
            hiddenFolderFiles.insert(track.url.lastPathComponent)
        }
        saveHiddenFolderFiles()
        filePositions = [:]
        defaults.set(filePositions, forKey: Keys.filePositions)
        savedFiles = []
        fileTracks = []
        saveFiles()
    }

    /// Re-reads your files, including anything dropped into Duet's folder since the last look.
    func refreshFiles() {
        Task { await reloadFileTracks() }
    }

    private func reloadFileTracks() async {
        isLoadingFiles = true
        await findSavedFiles()
        addSavedFiles(at: folderFileURLs(), isFolderFile: true)
        await makeMissingBookmarks()
        settleSharedLocations()
        moveOldPlaces()

        let references = savedFiles
            .filter { !$0.isFolderFile || $0.url.map(isInDuetFolder) == true }
            .compactMap(audioFileReference(for:))
            .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        let tracks = await loadTracks(from: references)
        fileTracks = recognize(tracks)
        saveFiles()
        refreshCurrentTrack()
        isLoadingFiles = false
    }

    // MARK: Keeping track of your files

    private func isReachable(_ file: SavedFile) -> Bool {
        audioFileReference(for: file) != nil
    }

    private func location(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    /// Follows the bookmarks of files that aren't where they were. One that leads nowhere now is
    /// kept and tried again at the next look; only removing a file forgets it.
    private func findSavedFiles() async {
        let bookmarks = savedFiles.filter { !isReachable($0) }.compactMap { file in file.bookmark.map { (file.id, $0) } }
        guard !bookmarks.isEmpty else { return }
        // A cloud provider can be slow to answer.
        let found = await Task.detached {
            bookmarks.compactMap { id, bookmark -> (String, URL, Bool)? in
                var isStale = false
                let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
                return url.map { (id, $0, isStale) }
            }
        }.value

        for (id, url, isStale) in found {
            guard let index = savedFiles.firstIndex(where: { $0.id == id }), !isReachable(savedFiles[index]) else { continue }
            if !securityScopedURLs.contains(url), url.startAccessingSecurityScopedResource() {
                securityScopedURLs.insert(url)
            }
            savedFiles[index].url = url
            if isStale, let bookmark = try? url.bookmarkData() {
                savedFiles[index].bookmark = bookmark
            }
        }
    }

    /// The entry for the file at each URL: the one already there, a missing one last seen there, or a new one.
    @discardableResult
    private func addSavedFiles(at urls: [URL], isFolderFile: Bool) -> [Int] {
        var indexAtLocation: [String: Int] = [:]
        var missingIndexForKey: [String: Int] = [:]
        for index in savedFiles.indices.reversed() {
            if let url = savedFiles[index].url, isReachable(savedFiles[index]) {
                indexAtLocation[location(url)] = index
            } else {
                for key in savedFiles[index].locationKeys { missingIndexForKey[key] = index }
            }
        }

        return urls.map { url in
            let place = location(url)
            if let index = indexAtLocation[place] { return index }
            let key = PlaybackFile.key(url)
            var index = savedFiles.count
            if let missing = missingIndexForKey[key], !isReachable(savedFiles[missing]) {
                index = missing
                savedFiles[index].url = url
                savedFiles[index].bookmark = (try? url.bookmarkData()) ?? savedFiles[index].bookmark
            } else {
                savedFiles.append(SavedFile(isFolderFile: isFolderFile, locationKeys: [key], url: url))
            }
            indexAtLocation[place] = index
            return index
        }
    }

    /// Off the main thread, since a folder full of new files needs many.
    private func makeMissingBookmarks() async {
        let urls = savedFiles.filter { $0.bookmark == nil }.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let bookmarks = await Task.detached {
            Dictionary(urls.map { ($0, try? $0.bookmarkData()) }, uniquingKeysWith: { first, _ in first })
        }.value
        for index in savedFiles.indices where savedFiles[index].bookmark == nil {
            savedFiles[index].bookmark = savedFiles[index].url.flatMap { bookmarks[$0] ?? nil }
        }
    }

    /// A bookmark looks at the old location before it looks for the file itself, so two entries can
    /// lead to one file. The entry that knows the file keeps it; the other waits for its own file.
    private func settleSharedLocations() {
        let reachable = savedFiles.filter(isReachable)
        for files in Dictionary(grouping: reachable, by: { location($0.url!) }).values where files.count > 1 {
            let number = fileNumber(of: files[0].url!)
            let owner = files.first { $0.fileNumber == number } ?? files[0]
            for other in files where other.id != owner.id {
                if other.fileNumber == nil || other.fileNumber == number {
                    // The same file listed twice.
                    if filePositions[owner.id] == nil { filePositions[owner.id] = filePositions[other.id] }
                    if !other.isFolderFile, let index = savedFiles.firstIndex(where: { $0.id == owner.id }) {
                        // Picked where it is now, so it's listed outside Duet's folder too.
                        savedFiles[index].isFolderFile = false
                        savedFiles[index].bookmark = other.bookmark ?? savedFiles[index].bookmark
                    }
                    savedFiles.removeAll { $0.id == other.id }
                } else {
                    detach(other.id)
                }
            }
        }
    }

    /// Keeps a file's id and place, but stops looking for it where a different file is now.
    private func detach(_ id: String) {
        guard let index = savedFiles.firstIndex(where: { $0.id == id }) else { return }
        savedFiles[index].bookmark = nil
        savedFiles[index].locationKeys = []
        savedFiles[index].url = nil
    }

    /// Earlier versions saved places and the last selection under a file's path, or its bare name.
    private func moveOldPlaces() {
        guard savedFiles.contains(where: { !$0.hasOldPlaceMoved }) else { return }
        saveFiles() // The ids first, so a place never ends up under an id that wasn't stored.
        var selection = defaults.string(forKey: Keys.lastSelection)
        let previous = selection
        let oldPositions = filePositions

        let found = savedFiles.filter(isReachable).compactMap(\.url)
        let missing = savedFiles.filter { !$0.hasOldPlaceMoved && !isReachable($0) }.map { file in
            file.bookmark.flatMap { URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: $0)?.name }
        }
        PlaybackFile.migrate(found, missing: missing, positions: &filePositions, selection: &selection)

        let occupied = Set(found.map { PlaybackFile.key($0) })
        for (index, file) in savedFiles.enumerated() where !file.hasOldPlaceMoved && isReachable(file) {
            guard let url = file.url else { continue }
            let keys = [PlaybackFile.key(url)] + file.locationKeys.filter { !occupied.contains($0) }
            PlaybackFile.move(keys, to: file.id, positions: &filePositions, selection: &selection)
            let name = url.lastPathComponent
            savedFiles[index].hasOldPlaceMoved = filePositions[name] == nil && selection != "file:" + name
        }
        if selection != previous { defaults.set(selection, forKey: Keys.lastSelection) }
        if oldPositions != filePositions { defaults.set(filePositions, forKey: Keys.filePositions) }
    }

    /// Matches the files that were just read to their entries, and notes what they look like for next
    /// time. Names can be swapped or passed along, so every file is matched before any entry gives up
    /// its location. A file that was removed while loading is left out.
    private func recognize(_ tracks: [AudioTrack]) -> [AudioTrack] {
        let entryAtURL = Dictionary(savedFiles.indices.compactMap { index in
            savedFiles[index].url.map { ($0, index) }
        }, uniquingKeysWith: { first, _ in first })
        let files = tracks.compactMap { track in
            entryAtURL[track.url].map { (track: track, here: $0, number: fileNumber(of: track.url)) }
        }

        // Still the file it was: the entry here is its own.
        var owners = files.map { $0.number != nil && savedFiles[$0.here].fileNumber == $0.number ? $0.here : nil }
        var taken = Set(owners.compactMap { $0 })

        // A file another entry knows by its number: moved, renamed, or picked again after going missing.
        let entriesByNumber = Dictionary(grouping: savedFiles.indices, by: { savedFiles[$0].fileNumber })
        for (index, file) in files.enumerated() where owners[index] == nil && file.number != nil && file.track.duration > 0 {
            let entry = savedFiles[file.here]
            guard entry.length != nil || filePositions[entry.id] == nil else { continue }
            owners[index] = entriesByNumber[file.number]?.first {
                !taken.contains($0) && savedFiles[$0].length != nil
                    && !SavedFile.isOtherRecording(savedFiles[$0].length, file.track.duration)
            }
            if let owner = owners[index] { taken.insert(owner) }
        }

        // Otherwise it's the recording that was here, saved again, or another one with its name.
        // The place stays with the one that moved away.
        for (index, file) in files.enumerated() where owners[index] == nil {
            let entry = savedFiles[file.here]
            if taken.contains(file.here) || SavedFile.isOtherRecording(entry.length, file.track.duration) {
                savedFiles.append(SavedFile(isFolderFile: entry.isFolderFile, hasOldPlaceMoved: true, url: file.track.url))
                owners[index] = savedFiles.count - 1
            } else {
                owners[index] = file.here
            }
            taken.insert(owners[index]!)
        }

        // A replaced file that was selected stays selected.
        let selection = defaults.string(forKey: Keys.lastSelection)
        for (file, owner) in zip(files, owners) where owner != file.here && !taken.contains(file.here) {
            if selection == "file:" + savedFiles[file.here].id {
                defaults.set("file:" + savedFiles[owner!].id, forKey: Keys.lastSelection)
            }
        }

        let before = savedFiles
        var unused = Set<String>()
        for file in files where !taken.contains(file.here) {
            // An entry made for a file that turned out to have one already isn't needed.
            if before[file.here].length == nil { unused.insert(before[file.here].id) } else { detach(before[file.here].id) }
        }
        let recognized = zip(files, owners).map { file, owner in
            let owner = owner!, key = PlaybackFile.key(file.track.url), known = before[owner]
            if owner != file.here || known.bookmark == nil || !known.locationKeys.contains(key)
                || (known.fileNumber != nil && known.fileNumber != file.number) {
                savedFiles[owner].bookmark = (try? file.track.url.bookmarkData()) ?? before[file.here].bookmark
                savedFiles[owner].isFolderFile = before[file.here].isFolderFile
                savedFiles[owner].url = file.track.url
            }
            savedFiles[owner].locationKeys = [key]
            if file.track.duration > 0 {
                savedFiles[owner].fileNumber = file.number ?? known.fileNumber
                savedFiles[owner].length = file.track.duration
            }
            var track = file.track
            track.playbackKey = known.id
            return track
        }
        savedFiles.removeAll { unused.contains($0.id) }
        return recognized
    }

    /// Keeps the selected disc on its own file when that was moved or replaced. One that's loaded to
    /// play is left alone: the player still has the file it opened.
    private func refreshCurrentTrack() {
        guard player == nil, let current = currentTrack, !current.isSound,
              let track = fileTracks.first(where: { $0.playbackKey == current.playbackKey }) ?? fileTracks.first(where: { $0 == current }),
              track != current || track.playbackKey != current.playbackKey || track.duration != current.duration else { return }
        currentTrack = track
        playbackTime = startPosition(for: track, duration: track.duration)
        playbackDuration = track.duration
    }

    private func fileNumber(of url: URL) -> UInt64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    // MARK: Duet's own folder

    /// On My iPhone › Duet. Audio files placed here (Files app, Finder, AirDrop "Save to Files")
    /// show up in Your files without picking them.
    private var duetFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func folderFileURLs() -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: duetFolder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )) ?? []
        return contents.filter {
            supportedExtensions.contains($0.pathExtension.lowercased()) && !hiddenFolderFiles.contains($0.lastPathComponent)
        }
    }

    private func isInDuetFolder(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().deletingLastPathComponent().path == duetFolder.resolvingSymlinksInPath().path
    }

    private func saveHiddenFolderFiles() {
        defaults.set(Array(hiddenFolderFiles).sorted(), forKey: Keys.hiddenFolderFiles)
    }

    private func saveFiles() {
        guard let data = try? JSONEncoder().encode(savedFiles) else { return }
        defaults.set(data, forKey: Keys.savedFiles)
        defaults.removeObject(forKey: Keys.fileBookmarks)
    }

    private func restoreSavedFiles() {
        if let data = defaults.data(forKey: Keys.savedFiles) {
            // One damaged entry must not cost the others.
            let entries = (try? JSONSerialization.jsonObject(with: data) as? [Any]) ?? []
            savedFiles = entries.compactMap { entry in
                guard JSONSerialization.isValidJSONObject(entry), let data = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
                return try? JSONDecoder().decode(SavedFile.self, from: data)
            }
        } else if let bookmarks = defaults.array(forKey: Keys.fileBookmarks) as? [Data] {
            savedFiles = bookmarks.map { SavedFile(bookmark: $0, locationKeys: PlaybackFile.keys(bookmark: $0)) }
        }
    }

    // MARK: - Playback

    func play(track: AudioTrack) {
        saveCurrentPosition()
        configureAudioSession()

        do {
            try AVAudioSession.sharedInstance().setActive(true)
            let nextPlayer = try AVAudioPlayer(contentsOf: track.url)
            nextPlayer.delegate = self
            nextPlayer.volume = Float(volumePercent) / 100
            // Every disc, built-in or yours, loops on its own until you change it.
            nextPlayer.numberOfLoops = -1
            nextPlayer.prepareToPlay()
            let start = startPosition(for: track, duration: nextPlayer.duration)
            nextPlayer.currentTime = start
            nextPlayer.play()

            player?.stop()
            player = nextPlayer
            currentTrack = track
            playbackTime = start
            playbackDuration = nextPlayer.duration
            isPlaying = true
            hasStartedPlayback = true
            rememberSelection(track)
            UIApplication.shared.beginReceivingRemoteControlEvents()
            configureRemoteCommands()
            updateNowPlayingInfo()
            startProgressTimer()
            logAudioRoute(prefix: "playing \(track.title)")
        } catch {
            audioProblem = "\(track.title) couldn't play. It may have moved."
            print("Duet playback failed: \(error.localizedDescription)")
        }
    }

    /// Loads a track into the player without starting it (swiping the carousel while paused).
    func select(track: AudioTrack) {
        guard track != currentTrack else { return }
        saveCurrentPosition()
        player?.stop()
        player = nil
        isPlaying = false
        hasStartedPlayback = false
        currentTrack = track
        playbackTime = startPosition(for: track, duration: track.duration)
        playbackDuration = track.duration
        stopProgressTimer()
        rememberSelection(track)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func togglePlayback() {
        guard let player else {
            if let track = currentTrack ?? soundTracks.first {
                play(track: track)
            }
            return
        }

        if player.isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func playNext() {
        let queue = discTracks
        if let index = PlaybackQueue.nextIndex(after: currentTrack.flatMap { queue.firstIndex(of: $0) }, count: queue.count) {
            play(track: queue[index])
        }
    }

    func playPrevious() {
        let queue = discTracks
        if let index = PlaybackQueue.previousIndex(before: currentTrack.flatMap { queue.firstIndex(of: $0) }, count: queue.count) {
            play(track: queue[index])
        }
    }

    private func pause() {
        player?.pause()
        saveCurrentPosition()
        isPlaying = false
        stopProgressTimer()
        updateNowPlayingInfo()
    }

    private func resume() {
        configureAudioSession()
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
        isPlaying = player?.isPlaying ?? false
        startProgressTimer()
        updateNowPlayingInfo()
    }

    private func unloadCurrentTrack() {
        player?.stop()
        player = nil
        isPlaying = false
        currentTrack = nil
        playbackTime = 0
        playbackDuration = 0
        stopProgressTimer()
        defaults.removeObject(forKey: Keys.lastSelection)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Discs loop forever, so this only fires if decoding stops early.
    private func trackFinished() {
        isPlaying = false
        stopProgressTimer()
        updateNowPlayingInfo()
    }

    // MARK: - Position in your files

    /// Jumps within the current file. Works before playback starts too: the file then starts there.
    func seek(to time: TimeInterval) {
        guard let track = currentTrack, !track.isSound else { return }
        let duration = playbackDuration > 0 ? playbackDuration : track.duration
        guard duration > 0 else { return }
        let clamped = min(max(time, 0), max(duration - 0.5, 0))
        player?.currentTime = clamped
        playbackTime = clamped
        filePositions[track.playbackKey] = clamped
        defaults.set(filePositions, forKey: Keys.filePositions)
        updateNowPlayingInfo()
    }

    /// Saves where the current file is, so coming back to it resumes there. Built-in sounds
    /// always start fresh. A file that hasn't been loaded to play, or has no known length, has
    /// no new place to save.
    func saveCurrentPosition() {
        ticksSinceSave = 0
        guard let track = currentTrack, !track.isSound, let player, player.duration > 0 else { return }
        filePositions[track.playbackKey] = player.currentTime
        defaults.set(filePositions, forKey: Keys.filePositions)
    }

    private func startPosition(for track: AudioTrack, duration: TimeInterval) -> TimeInterval {
        guard !track.isSound else { return 0 }
        return ResumePosition.start(saved: filePositions[track.playbackKey], duration: duration)
    }

    // MARK: - Remembering the last selection

    private func rememberSelection(_ track: AudioTrack) {
        let value = track.soundID.map { "sound:\($0)" } ?? "file:\(track.playbackKey)"
        defaults.set(value, forKey: Keys.lastSelection)
    }

    /// Shows the last disc in the player without starting playback.
    private func restoreLastSelection() {
        let value = defaults.string(forKey: Keys.lastSelection) ?? ""
        if value.hasPrefix("sound:") {
            let id = String(value.dropFirst(6))
            currentTrack = soundTracks.first { $0.soundID == id }
        } else if value.hasPrefix("file:") {
            let key = String(value.dropFirst(5))
            currentTrack = fileTracks.first { $0.playbackKey == key }
        }
        currentTrack = currentTrack ?? soundTracks.first
        playbackDuration = currentTrack?.duration ?? 0
        if let currentTrack {
            playbackTime = startPosition(for: currentTrack, duration: playbackDuration)
        }
    }

    // MARK: - Metadata

    private func loadTracks(from files: [AudioFileReference]) async -> [AudioTrack] {
        var tracks: [AudioTrack] = []
        var cacheChanged = false

        for file in files {
            let cachedMetadata = metadataCache.snapshot(
                for: file.url,
                fileSize: file.fileSize,
                modificationDate: file.modificationDate
            )

            let track = await AudioTrack.load(
                url: file.url,
                playbackKey: file.id,
                source: .file,
                cachedMetadata: cachedMetadata
            )

            if cachedMetadata == nil, track.isMetadataComplete {
                metadataCache.store(
                    track.metadataSnapshot,
                    for: file.url,
                    fileSize: file.fileSize,
                    modificationDate: file.modificationDate
                )
                cacheChanged = true
            }

            tracks.append(track)
        }

        if cacheChanged {
            metadataCache.save()
        }

        return tracks
    }

    private func audioFileReference(for file: SavedFile) -> AudioFileReference? {
        guard let url = file.url else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

        do {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile != false else {
                return nil
            }

            return AudioFileReference(
                id: file.id,
                url: url,
                fileSize: Int64(values.fileSize ?? 0),
                modificationDate: values.contentModificationDate
            )
        } catch {
            return nil
        }
    }

    // MARK: - System integration

    private func configureRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true

        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == false {
                    self?.togglePlayback()
                }
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true {
                    self?.togglePlayback()
                }
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePlayback()
            }
            return .success
        }

        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playNext()
            }
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playPrevious()
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTrack.title,
            MPMediaItemPropertyArtist: currentTrack.isSound ? "Duet" : currentTrack.artistDisplay,
            MPMediaItemPropertyAlbumTitle: currentTrack.albumDisplay,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]

        if let player {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
        }

        if let artwork = currentTrack.artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in
                artwork
            }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func startProgressTimer() {
        stopProgressTimer()

        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else {
                    return
                }

                self.playbackTime = player.currentTime
                self.playbackDuration = player.duration
                self.ticksSinceSave += 1
                if self.ticksSinceSave >= 10 { // every ~5 s
                    self.saveCurrentPosition()
                }
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func logAudioRoute(prefix: String) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
            .map { "\($0.portName) [\($0.portType.rawValue)]" }
            .joined(separator: ", ")
        print("Duet audio \(prefix). category=\(session.category.rawValue) options=\(session.categoryOptions.rawValue) outputs=\(outputs)")
    }

    private func startObservingAudioSession() {
        guard !isObservingAudioSession else {
            return
        }

        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        let interruptionToken = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in
                self?.handleInterruption(typeValue: typeValue, optionValue: optionValue)
            }
        }

        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.logAudioRoute(prefix: "route changed")
            }
        }

        notificationTokens = [interruptionToken, routeToken]
        isObservingAudioSession = true
    }

    private func handleInterruption(typeValue: UInt?, optionValue: UInt?) {
        let type = typeValue.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        let options = AVAudioSession.InterruptionOptions(rawValue: optionValue ?? 0)

        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            isPlaying = false
            stopProgressTimer()
            print("Duet interruption began")
        case .ended:
            print("Duet interruption ended. shouldResume=\(options.contains(.shouldResume))")
            if resumeAfterInterruption, options.contains(.shouldResume) {
                resume()
            }
            resumeAfterInterruption = false
        case .none:
            print("Duet interruption unknown")
        @unknown default:
            print("Duet interruption future type")
        }
    }
}

private struct AudioFileReference {
    let id: String
    let url: URL
    let fileSize: Int64
    let modificationDate: Date?
}

extension AudioPlayerModel: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.trackFinished()
        }
    }
}
