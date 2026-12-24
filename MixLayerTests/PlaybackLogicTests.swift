import XCTest
@testable import MixLayer

final class PlaybackLogicTests: XCTestCase {
    func testSameNameInDifferentFoldersResumesIndependently() {
        let a = PlaybackFile.key(URL(fileURLWithPath: "/first/song.mp3"))
        let b = PlaybackFile.key(URL(fileURLWithPath: "/second/song.mp3"))
        var positions = [a: 27.0]
        positions[b] = 76
        XCTAssertEqual(ResumePosition.start(saved: positions[a], duration: 240), 27)
        XCTAssertEqual(ResumePosition.start(saved: positions[b], duration: 240), 76)
        positions[a] = nil
        XCTAssertEqual(positions[b], 76)
    }

    func testLegacyPositionAndSelectionOnlyMigrateForUniqueFiles() {
        let first = URL(fileURLWithPath: "/first/song.mp3")
        let second = URL(fileURLWithPath: "/second/song.mp3")
        let other = URL(fileURLWithPath: "/first/other.mp3")
        var positions = ["song.mp3": 35.0, "other.mp3": 12]
        var selection: String? = "file:song.mp3"
        PlaybackFile.migrate([first, second, other], positions: &positions, selection: &selection)
        XCTAssertNil(selection)
        XCTAssertEqual(positions, [PlaybackFile.key(other): 12])
        selection = "file:other.mp3"
        PlaybackFile.migrate([first, other], positions: &positions, selection: &selection)
        XCTAssertEqual(selection, "file:" + PlaybackFile.key(other))
        XCTAssertNil(positions[PlaybackFile.key(first)])
    }

    func testDocumentsKeySurvivesContainerChange() {
        let old = URL(fileURLWithPath: "/old/Documents")
        let new = URL(fileURLWithPath: "/new/Documents")
        XCTAssertEqual(PlaybackFile.key(old.appendingPathComponent("song.mp3"), documents: old),
                       PlaybackFile.key(new.appendingPathComponent("song.mp3"), documents: new))
    }

    // MARK: Volume stepping

    func testVolumeStepsByOneUpToTenThenByFive() {
        XCTAssertEqual(VolumeStep.stepped(from: 0, up: true), 1)
        XCTAssertEqual(VolumeStep.stepped(from: 9, up: true), 10)
        XCTAssertEqual(VolumeStep.stepped(from: 10, up: true), 15)
        XCTAssertEqual(VolumeStep.stepped(from: 15, up: false), 10)
        XCTAssertEqual(VolumeStep.stepped(from: 10, up: false), 9)
        XCTAssertEqual(VolumeStep.stepped(from: 1, up: false), 0)
    }

    func testVolumeStepSnapsDraggedValuesAndClamps() {
        XCTAssertEqual(VolumeStep.stepped(from: 37, up: true), 40)
        XCTAssertEqual(VolumeStep.stepped(from: 37, up: false), 30)
        XCTAssertEqual(VolumeStep.stepped(from: 100, up: true), 100)
        XCTAssertEqual(VolumeStep.stepped(from: 0, up: false), 0)
    }

    // MARK: Queue

    func testNextWrapsToStart() {
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 1, count: 4), 2)
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 3, count: 4), 0)
    }

    func testPreviousWrapsToEnd() {
        XCTAssertEqual(PlaybackQueue.previousIndex(before: 2, count: 4), 1)
        XCTAssertEqual(PlaybackQueue.previousIndex(before: 0, count: 3), 2)
    }

    func testEmptyAndUnknownCurrent() {
        XCTAssertNil(PlaybackQueue.nextIndex(after: nil, count: 0))
        XCTAssertEqual(PlaybackQueue.nextIndex(after: nil, count: 3), 0)
        XCTAssertEqual(PlaybackQueue.nextIndex(after: 7, count: 3), 0)
        XCTAssertNil(PlaybackQueue.previousIndex(before: 1, count: 0))
    }

    // MARK: Volume dial

    func testDialEndsAndMiddle() {
        XCTAssertEqual(VolumeDial.percent(dx: 0, dy: -100), 50)      // 12 o'clock
        XCTAssertEqual(VolumeDial.percent(dx: -70.7, dy: 70.7), 0)   // 7:30
        XCTAssertEqual(VolumeDial.percent(dx: 70.7, dy: 70.7), 100)  // 4:30
    }

    func testDialClampsBelowTheGap() {
        XCTAssertEqual(VolumeDial.percent(dx: -1, dy: 100), 0)
        XCTAssertEqual(VolumeDial.percent(dx: 1, dy: 100), 100)
    }

    func testDialAngleRoundTrips() {
        for p in [0, 1, 25, 65, 100] {
            let a = VolumeDial.angle(forPercent: p) * .pi / 180
            XCTAssertEqual(VolumeDial.percent(dx: sin(a) * 100, dy: -cos(a) * 100), p)
        }
    }

    // MARK: Resume position

    func testResumesFromSavedPosition() {
        XCTAssertEqual(ResumePosition.start(saved: 72, duration: 288), 72)
    }

    func testStartsOverWhenBarelyStartedOrNearlyDone() {
        XCTAssertEqual(ResumePosition.start(saved: 3, duration: 288), 0)
        XCTAssertEqual(ResumePosition.start(saved: 285, duration: 288), 0)
        XCTAssertEqual(ResumePosition.start(saved: nil, duration: 288), 0)
        XCTAssertEqual(ResumePosition.start(saved: .nan, duration: 288), 0)
    }

    // MARK: Disc spin

    func testSpinIsContinuousWhenPausing() {
        let start = Date(timeIntervalSince1970: 1_000)
        let playing = DiscSpin(start: start, baseAngle: 0, isSpinning: true)
        let pauseAt = start.addingTimeInterval(5)
        let before = playing.angle(at: pauseAt).truncatingRemainder(dividingBy: 360)

        let paused = playing.transitioned(toSpinning: false, at: pauseAt)
        XCTAssertEqual(paused.angle(at: pauseAt), before, accuracy: 0.0001)
    }

    func testSpinDownSettlesAndStops() {
        let start = Date(timeIntervalSince1970: 1_000)
        let paused = DiscSpin(start: start, baseAngle: 90, isSpinning: false)
        let settled = paused.angle(at: start.addingTimeInterval(DiscSpin.ramp))
        XCTAssertEqual(paused.angle(at: start.addingTimeInterval(10)), settled, accuracy: 0.0001)
        XCTAssertGreaterThan(settled, 90)
    }

    func testSpinReachesFullSpeedAfterRamp() {
        let start = Date(timeIntervalSince1970: 1_000)
        let spin = DiscSpin(start: start, baseAngle: 0, isSpinning: true)
        let a = spin.angle(at: start.addingTimeInterval(2))
        let b = spin.angle(at: start.addingTimeInterval(3))
        XCTAssertEqual(b - a, DiscSpin.degreesPerSecond, accuracy: 0.0001)
    }
}

/// Runs the real player model on small silent recordings in a scratch folder.
@MainActor
final class YourFilesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var root: URL!
    private var suite = ""

    override func setUp() async throws {
        suite = "YourFilesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try allowReading(folder, true)
        }
        try FileManager.default.removeItem(at: root)
        for url in try FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasPrefix(suite) {
            try FileManager.default.removeItem(at: url)
        }
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Out of reach

    func testFileOutOfReachAtOneLaunchComesBackWithItsPlace() async throws {
        let cloud = try recording("cloud/book.wav", seconds: 60)
        let local = try recording("local/song.wav", seconds: 40)
        try saveAsReleasedVersion([(cloud, 30), (local, 20)], selected: cloud)

        try allowReading(root.appendingPathComponent("cloud"), false)
        let away = await launch()
        XCTAssertEqual(names(away), ["song.wav"])
        // Changing the list meanwhile must not drop the missing file either.
        away.importFiles(urls: [try recording("local/other.wav", seconds: 10)])
        await settle(away)
        away.removeFile(try track(away, "other.wav"))

        try allowReading(root.appendingPathComponent("cloud"), true)
        let back = await launch()
        XCTAssertEqual(names(back), ["book.wav", "song.wav"])
        XCTAssertEqual(back.currentTrack?.url.lastPathComponent, "book.wav")
        XCTAssertEqual(try place(back, "book.wav"), 30)
        XCTAssertEqual(try place(back, "song.wav"), 20)
    }

    func testFileComesBackWithoutRelaunching() async throws {
        let cloud = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(cloud, 30)])
        try allowReading(root.appendingPathComponent("cloud"), false)
        let model = await launch()
        XCTAssertEqual(names(model), [])
        try allowReading(root.appendingPathComponent("cloud"), true)
        model.refreshFiles()
        await settle(model)
        XCTAssertEqual(try place(model, "book.wav"), 30)
    }

    func testPickingAMissingFileAgainKeepsOneEntryAndItsPlace() async throws {
        let cloud = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(cloud, 30)])
        try allowReading(root.appendingPathComponent("cloud"), false)
        let model = await launch()
        try allowReading(root.appendingPathComponent("cloud"), true)
        model.importFiles(urls: [cloud])
        await settle(model)
        XCTAssertEqual(try place(model, "book.wav"), 30)
        let next = await launch()
        XCTAssertEqual(names(next), ["book.wav"])
        XCTAssertEqual(try place(next, "book.wav"), 30)
    }

    func testRemovedFilesStayRemoved() async throws {
        let one = try recording("cloud/one.wav", seconds: 60)
        let two = try recording("local/two.wav", seconds: 60)
        try saveAsReleasedVersion([(one, 30), (two, 20)])
        let first = await launch()
        first.removeFile(try track(first, "two.wav"))
        let second = await launch()
        XCTAssertEqual(names(second), ["one.wav"])

        // Remove all also clears a file that can't be reached right now.
        try allowReading(root.appendingPathComponent("cloud"), false)
        let away = await launch()
        away.removeAllFiles()
        try allowReading(root.appendingPathComponent("cloud"), true)
        let last = await launch()
        XCTAssertEqual(names(last), [])
    }

    // MARK: Moved and renamed

    func testMovedAndRenamedFilesKeepTheirPlaces() async throws {
        let book = try recording("inbox/book.wav", seconds: 60)
        let song = try recording("inbox/song.wav", seconds: 40)
        try saveAsReleasedVersion([(book, 30), (song, 20)], selected: book)

        // Moved before the first launch of this version.
        try move(book, to: "finished/book.wav")
        let first = await launch()
        XCTAssertEqual(first.currentTrack?.url.lastPathComponent, "book.wav")
        XCTAssertEqual(try place(first, "book.wav"), 30)
        XCTAssertEqual(try place(first, "song.wav"), 20)

        // And again afterwards, with a new name, both between launches and while open.
        try move(root.appendingPathComponent("finished/book.wav"), to: "finished/Book One.wav")
        let second = await launch()
        XCTAssertEqual(names(second), ["Book One.wav", "song.wav"])
        XCTAssertEqual(try place(second, "Book One.wav"), 30)
        try move(song, to: "finished/song.wav")
        second.refreshFiles()
        await settle(second)
        XCTAssertEqual(try place(second, "song.wav"), 20)
    }

    func testNewFileWithAMovedFilesOldNameDoesNotGetItsPlace() async throws {
        let book = try recording("inbox/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)])
        _ = await launch()

        try move(book, to: "finished/book.wav")
        try recording("inbox/book.wav", seconds: 90)
        let model = await launch()
        let new = try XCTUnwrap(model.fileTracks.first)
        XCTAssertEqual(new.duration, 90, accuracy: 0.1)
        XCTAssertEqual(try place(model, "book.wav"), 0)
        model.seek(to: 70)

        // Both have their own place once the moved one is picked again, and after a relaunch.
        model.importFiles(urls: [root.appendingPathComponent("finished/book.wav")])
        await settle(model)
        for player in [model, await launch()] {
            XCTAssertEqual(places(player), [60: 30, 90: 70])
        }

        // Removing the new one doesn't bring anything back or touch the other.
        let again = await launch()
        again.removeFile(try XCTUnwrap(again.fileTracks.first { $0.duration > 80 }))
        let last = await launch()
        XCTAssertEqual(places(last), [60: 30])
    }

    func testRenumberedFilesKeepTheirOwnPlaces() async throws {
        for (folder, lengths) in [("equal", [60, 60, 60]), ("different", [60, 80, 100])] {
            let chapters = try (0..<3).map {
                try recording("\(folder)/0\($0 + 1).wav", seconds: lengths[$0], sample: UInt8(101 + $0))
            }
            defaults.removeObject(forKey: "savedFiles")
            try saveAsReleasedVersion([(chapters[0], 10), (chapters[1], 20), (chapters[2], 30)])
            _ = await launch()
            for number in [3, 2, 1] {
                try move(root.appendingPathComponent("\(folder)/0\(number).wav"), to: "\(folder)/0\(number + 1).wav")
            }
            let model = await launch()
            XCTAssertEqual(try placesByRecording(model), [101: 10, 102: 20], folder)
            // Nothing leads to the last one's new name until it's picked, but its place has waited.
            model.importFiles(urls: [root.appendingPathComponent("\(folder)/04.wav")])
            await settle(model)
            for player in [model, await launch()] {
                XCTAssertEqual(try placesByRecording(player), [101: 10, 102: 20, 103: 30], folder)
            }
        }
    }

    func testRenumberedFilesInDuetsFolderKeepTheirOwnPlaces() async throws {
        func file(_ number: Int) -> URL { .documentsDirectory.appendingPathComponent("\(suite)-0\(number).wav") }
        for number in 1...3 {
            let drop = try recording("drop/\(number).wav", seconds: 60, sample: UInt8(100 + number))
            try FileManager.default.moveItem(at: drop, to: file(number))
        }
        let model = await launch()
        for number in 1...3 {
            model.select(track: try track(model, file(number).lastPathComponent))
            model.seek(to: Double(number * 10))
        }
        for number in [3, 2, 1] { try FileManager.default.moveItem(at: file(number), to: file(number + 1)) }
        model.refreshFiles()
        await settle(model)
        for player in [model, await launch()] {
            XCTAssertEqual(try placesByRecording(player), [101: 10, 102: 20, 103: 30])
        }
    }

    func testFilesThatSwapNamesKeepTheirOwnPlaces() async throws {
        for (folder, lengths) in [("equal", [60, 60]), ("different", [60, 80])] {
            let one = try recording("\(folder)/01.wav", seconds: lengths[0], sample: 101)
            let two = try recording("\(folder)/02.wav", seconds: lengths[1], sample: 102)
            defaults.removeObject(forKey: "savedFiles")
            try saveAsReleasedVersion([(one, 10), (two, 20)])
            let open = await launch()
            let spare = root.appendingPathComponent("\(folder)/spare.wav")
            try FileManager.default.moveItem(at: one, to: spare)
            try FileManager.default.moveItem(at: two, to: one)
            try FileManager.default.moveItem(at: spare, to: two)
            open.refreshFiles()
            await settle(open)
            for player in [open, await launch(), await launch()] {
                XCTAssertEqual(try placesByRecording(player), [101: 10, 102: 20], folder)
            }
        }
    }

    func testSwappedFileThatCannotBeReadYetGetsItsOwnPlaceLater() async throws {
        let one = try recording("inbox/01.wav", seconds: 60, sample: 101)
        let two = try recording("inbox/02.wav", seconds: 80, sample: 102)
        try saveAsReleasedVersion([(one, 10), (two, 20)])
        _ = await launch()
        let spare = root.appendingPathComponent("inbox/spare.wav")
        try FileManager.default.moveItem(at: one, to: spare)
        try FileManager.default.moveItem(at: two, to: one)
        try FileManager.default.moveItem(at: spare, to: two)
        try allowReading(one, false)
        let locked = await launch()
        XCTAssertEqual(try place(locked, "01.wav"), 0)
        XCTAssertEqual(try place(locked, "02.wav"), 10)
        try allowReading(one, true)
        let model = await launch()
        XCTAssertEqual(try placesByRecording(model), [101: 10, 102: 20])
    }

    func testSelectedFileReplacedWhileOpenKeepsItsPlaceForItself() async throws {
        let show = try recording("inbox/show.wav", seconds: 60)
        try saveAsReleasedVersion([(show, 30)], selected: show)
        let model = await launch()
        XCTAssertEqual(model.playbackTime, 30)
        try move(show, to: "finished/show.wav")
        try recording("inbox/show.wav", seconds: 200)
        model.refreshFiles()
        await settle(model)
        XCTAssertEqual(model.playbackTime, 0)
        XCTAssertEqual(model.playbackDuration, 200, accuracy: 0.1)
        model.togglePlayback()
        XCTAssertLessThan(model.playbackTime, 5)
        model.seek(to: 150)
        model.togglePlayback()
        model.importFiles(urls: [root.appendingPathComponent("finished/show.wav")])
        await settle(model)
        let next = await launch()
        XCTAssertEqual(places(next).mapValues { $0.rounded(.down) }, [60: 30, 200: 150])
    }

    func testSelectedFileMovedWhileOpenStillPlaysFromItsPlace() async throws {
        let show = try recording("inbox/show.wav", seconds: 60)
        try saveAsReleasedVersion([(show, 30)], selected: show)
        let model = await launch()
        try move(show, to: "finished/show.wav")
        model.refreshFiles()
        await settle(model)
        model.togglePlayback()
        XCTAssertNil(model.audioProblem)
        XCTAssertTrue(model.isPlaying)
        XCTAssertGreaterThanOrEqual(model.playbackTime, 30)
        model.togglePlayback()
    }

    func testLoadedFileKeepsPlayingWhenAnotherTakesItsName() async throws {
        let show = try recording("inbox/show.wav", seconds: 60)
        try saveAsReleasedVersion([(show, 30)], selected: show)
        let model = await launch()
        model.togglePlayback()
        try move(show, to: "finished/show.wav")
        try recording("inbox/show.wav", seconds: 200)
        model.refreshFiles()
        await settle(model)
        XCTAssertTrue(model.isPlaying)
        XCTAssertEqual(model.playbackDuration, 60, accuracy: 0.1)
        model.seek(to: 45)
        model.togglePlayback()
        model.importFiles(urls: [root.appendingPathComponent("finished/show.wav")])
        await settle(model)
        let next = await launch()
        XCTAssertEqual(places(next).mapValues { $0.rounded(.down) }, [60: 45, 200: 0])
    }

    /// The work must not grow with the square of the list: 300 files once held the app for seconds.
    func testManyFilesDoNotHoldUpTheApp() async throws {
        let one = try recording("one.wav", seconds: 1)
        var picked: [URL] = []
        for number in 0..<300 {
            try FileManager.default.copyItem(at: one, to: .documentsDirectory.appendingPathComponent("\(suite)-\(number).wav"))
            picked.append(root.appendingPathComponent("picked-\(number).wav"))
            try FileManager.default.copyItem(at: one, to: picked[number])
        }
        var model = AudioPlayerModel(defaults: defaults)
        let firstLaunch = await longestHold { await model.bootstrapLibrary() }
        XCTAssertEqual(model.fileTracks.count, 300)
        let refresh = await longestHold { model.refreshFiles(); await settle(model) }
        let picking = await longestHold { model.importFiles(urls: picked); await settle(model) }
        XCTAssertEqual(model.fileTracks.count, 600)
        let nextLaunch = await longestHold {
            model = AudioPlayerModel(defaults: defaults)
            await model.bootstrapLibrary()
        }
        XCTAssertEqual(model.fileTracks.count, 600)
        for hold in [firstLaunch, refresh, picking, nextLaunch] { XCTAssertLessThan(hold, .seconds(1)) }
    }

    func testSameRecordingSavedAgainInPlaceKeepsItsPlace() async throws {
        let book = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)])
        _ = await launch()
        try FileManager.default.removeItem(at: book)
        try recording("cloud/book.wav", seconds: 60)
        let model = await launch()
        XCTAssertEqual(try place(model, "book.wav"), 30)
    }

    func testTwoPickedFilesWithTheSameNameKeepTheirOwnPlaces() async throws {
        let one = try recording("one/song.wav", seconds: 60)
        let two = try recording("two/song.wav", seconds: 90)
        try saveAsReleasedVersion([(one, 30), (two, 70)])
        let first = await launch()
        XCTAssertEqual(places(first), [60: 30, 90: 70])
        try move(one, to: "three/song.wav")
        let second = await launch()
        XCTAssertEqual(places(second), [60: 30, 90: 70])
    }

    func testFileInDuetsFolderKeepsItsPlaceWhenRenamed() async throws {
        let name = suite + "-a.wav", newName = suite + "-b.wav"
        let file = URL.documentsDirectory.appendingPathComponent(name)
        try FileManager.default.moveItem(at: try recording("drop/a.wav", seconds: 60), to: file)
        defaults.set([PlaybackFile.key(file): 30.0], forKey: "filePositions")
        let first = await launch()
        XCTAssertEqual(try place(first, name), 30)

        try FileManager.default.moveItem(at: file, to: URL.documentsDirectory.appendingPathComponent(newName))
        let second = await launch()
        XCTAssertEqual(names(second), [newName])
        XCTAssertEqual(try place(second, newName), 30)

        // Moved out of the folder it leaves the list, as before; removed, it stays removed.
        try move(URL.documentsDirectory.appendingPathComponent(newName), to: "elsewhere/b.wav")
        let third = await launch()
        XCTAssertEqual(names(third), [])
        try FileManager.default.moveItem(at: root.appendingPathComponent("elsewhere/b.wav"), to: file)
        let fourth = await launch()
        XCTAssertEqual(try place(fourth, name), 30)
        fourth.removeFile(try track(fourth, name))
        let last = await launch()
        XCTAssertEqual(names(last), [])
    }

    /// An update can change the path of Duet's own container, which bookmarks may not survive.
    func testFileInDuetsFolderKeepsItsPlaceWhenItsBookmarkStopsWorking() async throws {
        let name = suite + "-a.wav"
        let file = URL.documentsDirectory.appendingPathComponent(name)
        try FileManager.default.moveItem(at: try recording("drop/a.wav", seconds: 60), to: file)
        let first = await launch()
        first.select(track: try track(first, name))
        first.seek(to: 30)

        let data = try XCTUnwrap(defaults.data(forKey: "savedFiles"))
        var files = try JSONDecoder().decode([SavedFile].self, from: data)
        files[0].bookmark = Data("gone".utf8)
        defaults.set(try JSONEncoder().encode(files), forKey: "savedFiles")
        let second = await launch()
        XCTAssertEqual(second.currentTrack?.url.lastPathComponent, name)
        XCTAssertEqual(second.playbackTime, 30)

        // The bookmark was renewed, so a rename still works.
        try FileManager.default.moveItem(at: file, to: URL.documentsDirectory.appendingPathComponent(suite + "-b.wav"))
        let third = await launch()
        XCTAssertEqual(third.playbackTime, 30)
    }

    func testSameFileListedTwiceBecomesOneAndStaysRemoved() async throws {
        let book = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)])
        defaults.set([try book.bookmarkData(), try book.bookmarkData()], forKey: "fileBookmarks")
        let first = await launch()
        XCTAssertEqual(try place(first, "book.wav"), 30)
        first.removeFile(try track(first, "book.wav"))
        let second = await launch()
        XCTAssertEqual(names(second), [])
    }

    func testOldPlaceSavedWhileTheFileWasAwayIsFound() async throws {
        // The released version spelled the path /private/var/... when the file wasn't there.
        let absent = URL(fileURLWithPath: "/private/tmp/\(suite).wav")
        let key = PlaybackFile.key(absent)
        try FileManager.default.moveItem(at: try recording("drop/a.wav", seconds: 60), to: absent)
        defer { try? FileManager.default.removeItem(at: absent) }
        XCTAssertNotEqual(PlaybackFile.key(absent), key)
        try saveAsReleasedVersion([(absent, nil)])
        defaults.set([key: 30.0], forKey: "filePositions")
        let model = await launch()
        XCTAssertEqual(try place(model, absent.lastPathComponent), 30)
    }

    func testPlaybackResumesAndSavesAfterAMove() async throws {
        let book = try recording("inbox/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)])
        try move(book, to: "finished/book.wav")
        let model = await launch()
        model.play(track: try track(model, "book.wav"))
        XCTAssertNil(model.audioProblem)
        XCTAssertGreaterThanOrEqual(model.playbackTime, 30)
        try await Task.sleep(for: .milliseconds(400))
        model.togglePlayback()
        let next = await launch()
        XCTAssertEqual(next.currentTrack?.url.lastPathComponent, "book.wav")
        XCTAssertGreaterThan(next.playbackTime, 30)
        XCTAssertLessThan(next.playbackTime, 35)
    }

    func testOldNameOnlyPlaceIsNotGivenAwayWhileItsOwnerMayBeOutOfReach() async throws {
        let one = try recording("cloud/song.wav", seconds: 60)
        let two = try recording("local/song.wav", seconds: 90)
        try saveAsReleasedVersion([(one, nil), (two, nil)])
        defaults.set(["song.wav": 30.0], forKey: "filePositions")
        try allowReading(root.appendingPathComponent("cloud"), false)
        let model = await launch()
        XCTAssertEqual(try place(model, "song.wav"), 0)
        XCTAssertEqual((defaults.dictionary(forKey: "filePositions") as? [String: Double])?["song.wav"], 30)
    }

    // MARK: Unknown length

    func testFileFirstReadWhileLockedGetsItsLengthLater() async throws {
        let book = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)])
        try allowReading(book, false)
        let locked = await launch()
        let unread = try track(locked, "book.wav")
        XCTAssertEqual(unread.duration, 0)
        // The released version cached that failed read.
        let cache = AudioMetadataCache()
        let details = try unread.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        cache.store(unread.metadataSnapshot, for: unread.url, fileSize: Int64(details.fileSize ?? 0), modificationDate: details.contentModificationDate)
        cache.save()
        try allowReading(book, true)
        let model = await launch()
        XCTAssertEqual(try track(model, "book.wav").duration, 60, accuracy: 0.1)
        XCTAssertEqual(try place(model, "book.wav"), 30)
    }

    func testUnknownLengthNeverErasesASavedPlace() async throws {
        let book = try recording("cloud/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)], selected: book)
        try allowReading(book, false)
        let locked = await launch()
        XCTAssertEqual(locked.currentTrack?.url.lastPathComponent, "book.wav")
        locked.seek(to: 0)
        XCTAssertEqual(locked.playbackTime, 30)
        locked.saveCurrentPosition()
        locked.select(track: try XCTUnwrap(locked.soundTracks.first))
        try allowReading(book, true)
        let model = await launch()
        XCTAssertEqual(try place(model, "book.wav"), 30)
        model.seek(to: 45)
        let next = await launch()
        XCTAssertEqual(try place(next, "book.wav"), 45)
    }

    func testFileMovedOutOfDuetsFolderAndPickedThereIsListed() async throws {
        let talk = try recording("talk.wav", seconds: 60)
        let inFolder = URL.documentsDirectory.appendingPathComponent(suite + "-talk.wav")
        try FileManager.default.moveItem(at: talk, to: inFolder)
        let model = await launch()
        _ = try place(model, inFolder.lastPathComponent)
        model.seek(to: 30)
        try move(inFolder, to: "cloud/talk.wav")
        model.importFiles(urls: [root.appendingPathComponent("cloud/talk.wav")])
        await settle(model)
        XCTAssertEqual(names(model), ["talk.wav"])
        let next = await launch()
        XCTAssertEqual(names(next), ["talk.wav"])
        XCTAssertEqual(try place(next, "talk.wav"), 30)
    }

    func testSelectionFollowsAReplacedFile() async throws {
        let book = try recording("a/book.wav", seconds: 60)
        try saveAsReleasedVersion([(book, 30)], selected: book)
        _ = await launch()
        try FileManager.default.removeItem(at: book)
        try recording("a/book.wav", seconds: 90)
        for _ in 0..<2 {
            let model = await launch()
            XCTAssertEqual(model.currentTrack?.url.lastPathComponent, "book.wav")
        }
    }

    func testRemovingAMovedFileStopsIt() async throws {
        let one = try recording("inbox/one.wav", seconds: 60)
        try saveAsReleasedVersion([(one, 10)], selected: one)
        let model = await launch()
        model.togglePlayback()
        XCTAssertTrue(model.isPlaying)
        try move(one, to: "z/one.wav")
        model.refreshFiles()
        await settle(model)
        model.removeFile(try track(model, "one.wav"))
        XCTAssertFalse(model.isPlaying)
        XCTAssertEqual(names(model), [])
    }

    func testOneDamagedEntryDoesNotEmptyTheList() async throws {
        let one = try recording("a/one.wav", seconds: 60), two = try recording("a/two.wav", seconds: 40)
        try saveAsReleasedVersion([(one, 30), (two, 20)])
        _ = await launch()
        let data = try XCTUnwrap(defaults.data(forKey: "savedFiles"))
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        entries.append(["id": 7])
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: "savedFiles")
        let next = await launch()
        XCTAssertEqual(names(next), ["one.wav", "two.wav"])
        XCTAssertEqual(try place(next, "one.wav"), 30)
    }

    // MARK: Helpers

    private func launch() async -> AudioPlayerModel {
        let model = AudioPlayerModel(defaults: defaults)
        await model.bootstrapLibrary()
        return model
    }

    /// Waits for a re-read of the list that was just asked for.
    private func settle(_ model: AudioPlayerModel) async {
        await Task.yield()
        repeat { try? await Task.sleep(for: .milliseconds(20)) } while model.isLoadingFiles
    }

    /// The list and places exactly as the released version stores them.
    private func saveAsReleasedVersion(_ files: [(url: URL, place: Double?)], selected: URL? = nil) throws {
        defaults.set(try files.map { try $0.url.bookmarkData() }, forKey: "fileBookmarks")
        defaults.set(Dictionary(uniqueKeysWithValues: files.compactMap { file in
            file.place.map { (PlaybackFile.key(file.url), $0) }
        }), forKey: "filePositions")
        if let selected { defaults.set("file:" + PlaybackFile.key(selected), forKey: "lastSelection") }
    }

    private func names(_ model: AudioPlayerModel) -> [String] {
        model.fileTracks.map(\.url.lastPathComponent)
    }

    private func track(_ model: AudioPlayerModel, _ name: String) throws -> AudioTrack {
        try XCTUnwrap(model.fileTracks.first { $0.url.lastPathComponent == name }, name)
    }

    /// Where a file opens when you go to its disc.
    private func place(_ model: AudioPlayerModel, _ name: String) throws -> Double {
        place(model, try track(model, name))
    }

    private func place(_ model: AudioPlayerModel, _ track: AudioTrack) -> Double {
        model.select(track: track)
        return model.playbackTime
    }

    /// Length to place for every listed file.
    private func places(_ model: AudioPlayerModel) -> [Int: Double] {
        Dictionary(model.fileTracks.map { (Int($0.duration.rounded()), place(model, $0)) }, uniquingKeysWith: { _, new in new })
    }

    /// Which recording, by its sample value, to place for every listed file.
    private func placesByRecording(_ model: AudioPlayerModel) throws -> [UInt8: Double] {
        Dictionary(try model.fileTracks.map { (try XCTUnwrap(Data(contentsOf: $0.url).last), place(model, $0)) }, uniquingKeysWith: { _, new in new })
    }

    /// The longest time anything else on the main thread had to wait during `work`.
    private func longestHold(during work: () async -> Void) async -> Duration {
        let clock = ContinuousClock()
        var longest = Duration.zero
        let watch = Task { @MainActor in
            var last = clock.now
            while true {
                let isLast = Task.isCancelled
                try? await Task.sleep(for: .milliseconds(2))
                longest = max(longest, clock.now - last)
                last = clock.now
                if isLast { return }
            }
        }
        await Task.yield()
        await work()
        watch.cancel()
        await watch.value
        return longest
    }

    private func move(_ url: URL, to path: String) throws {
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: target)
    }

    private func allowReading(_ url: URL, _ allowed: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: allowed ? 0o755 : 0], ofItemAtPath: url.path)
    }

    /// A silent mono 8-bit WAV, 8000 samples a second. A `sample` other than 128 is just as silent
    /// and tells recordings apart.
    @discardableResult
    private func recording(_ path: String, seconds: Int, sample: UInt8 = 128) throws -> URL {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let samples = Data(repeating: sample, count: seconds * 8000)
        var data = Data("RIFF".utf8) + bytes(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        data += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(8000)) + bytes(UInt16(1)) + bytes(UInt16(8))
        data += Data("data".utf8) + bytes(UInt32(samples.count)) + samples
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }
}
