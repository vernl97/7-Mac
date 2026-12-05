//
//  AppModel.swift
//  7-Mac
//
//  What the windows talk to: settings, the queue, and the two questions a
//  job can ask a person.
//

import AppKit
import Foundation
import Observation
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel: JobInteraction {
    /// One instance, because there is one queue.
    ///
    /// The app delegate needs it before any window exists — a `.7z`
    /// double-clicked from the Finder arrives at `application(_:open:)`
    /// during launch — so passing it down from the scene is not an option.
    static let shared = AppModel()

    let preferences: Preferences
    let queue: JobQueue

    /// Non-nil while a password sheet is up in the main window.
    var mainPasswordPrompt: PasswordPrompt?
    /// Non-nil while a password sheet is up in the extraction progress window.
    var progressPasswordPrompt: PasswordPrompt?
    /// Non-nil while the compress sheet is up.
    var compressionDraft: CompressionDraft?
    /// Files and folders gathered in the main window's "create archive"
    /// area, waiting for the person to say they have them all.
    private(set) var stagedItems: [URL] = []
    /// Archives gathered in the main window's "extract" area, waiting for
    /// the person to start the extraction.
    private(set) var stagedArchives: [URL] = []

    /// A window to open once there is a way to open one.
    enum WindowRequest: Equatable {
        case main
        case progress
        case browser(BrowserTarget)
        case checksums(ChecksumTarget)
    }

    /// SwiftUI only hands out `openWindow` inside a scene, and archives
    /// arrive from the Finder before any window exists — so the menu bar
    /// installs it, and anything that came in earlier waits here.
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private(set) var pendingWindows: [WindowRequest] = []
    /// Whether anything has asked for a window since launch. If a Finder
    /// "Open With" only asked for a browser, the main window stays shut.
    @ObservationIgnored private(set) var hasRequestedWindow = false
    @ObservationIgnored private(set) var isMainWindowOpen = false
    @ObservationIgnored private(set) var isProgressWindowOpen = false
    @ObservationIgnored private(set) var shouldTerminateAfterProgress = false
    @ObservationIgnored var hasOtherOpenWindows: (() -> Bool)?
    @ObservationIgnored var onRequestTerminate: () -> Void = {
        Task { @MainActor in
            if let app = NSApp { app.terminate(nil) }
        }
    }
    /// IDs of jobs currently tracked by the small extraction progress window.
    private(set) var progressJobIDs: [UUID] = []
    /// Non-nil while a test report sheet is up in the main window.
    var shownTestReport: TestReport?

    init(preferences: Preferences? = nil) {
        let preferences = preferences ?? Preferences()
        self.preferences = preferences
        queue = JobQueue(preferences: preferences)
        queue.interaction = self
        queue.onEnqueue = { [weak self] jobs in
            let browserExtractions = jobs.filter {
                if case .extractEntries = $0.request { return true }
                return false
            }
            if !browserExtractions.isEmpty {
                self?.presentInProgressWindow(browserExtractions)
            }
        }
        queue.onIdle = { [weak self] in
            self?.handleQueueIdle()
        }
    }

    // MARK: - Taking work in

    /// Decides what a set of dropped or opened items means.
    ///
    /// Everything recognisable as an archive extracts; anything else — a
    /// folder, a document, a mixed selection — goes to the compress sheet.
    func accept(_ urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        guard !urls.isEmpty else { return }

        if urls.allSatisfy(ArchiveNaming.looksLikeArchive) {
            extract(urls, inProgressWindow: true, terminateWhenDone: true)
        } else {
            beginCompression(of: urls)
        }
    }

    /// A drop on the main window outside the "create archive" area. Nothing
    /// starts on a drop: archives join the "extract" list and anything else
    /// joins the "create archive" one, each waiting for its button.
    func acceptDrop(_ urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        stageArchives(urls.filter(ArchiveNaming.looksLikeArchive))
        stage(urls.filter { !ArchiveNaming.looksLikeArchive($0) })
    }

    /// Files opened from the Finder: the Dock icon, a double-click, "Open
    /// With". Unlike a drop, what this means is a preference.
    func open(_ urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        if preferences.openAction == .browse,
           !urls.isEmpty, urls.allSatisfy({ !ArchiveNaming.isDirectory($0) }) {
            browse(urls)
        } else {
            accept(urls)
        }
    }

    /// An item chosen from the Finder's 7-Mac menu. Unlike `open`, the
    /// person has already said what they want: no preference applies.
    func perform(_ request: FinderHandoff) async {
        let urls = request.urls
        guard !urls.isEmpty, await reachFolders(around: urls) else { return }
        switch request.action {
        case .extract:
            extract(urls, inProgressWindow: true, terminateWhenDone: true)
        case .browse:
            browse(urls)
        case .test:
            show(.main)
            test(urls)
        case .compress:
            beginCompression(of: urls)
        case .checksums:
            show(.checksums(ChecksumTarget(urls: urls)))
        }
    }

    /// The Finder menu hands over paths, not files: nothing came with them
    /// that opens the sandbox. What does is a grant for the folder they are
    /// in — remembered, so each folder (or any folder above it) asks once.
    /// The same grant lets an extraction or a new archive land beside them.
    private func reachFolders(around urls: [URL]) async -> Bool {
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            if FolderAccess.shared.prepare(folder) { continue }
            NSApp.activate()
            let message = String(localized: "7zzUI needs your permission to use the folder “\(folder.lastPathComponent)”. Choose it, or a folder that contains it — your home folder, for instance — and 7zzUI will not ask again for anything inside.")
            guard await askWritableFolder(message: message, suggesting: folder) != nil else { return false }
            guard FolderAccess.shared.prepare(folder) else {
                let alert = NSAlert()
                alert.messageText = String(localized: "That folder does not contain “\(folder.lastPathComponent)”.")
                alert.informativeText = String(localized: "Choose the folder itself, or one of the folders it is in.")
                alert.runModal()
                return false
            }
        }
        return true
    }

    func browse(_ urls: [URL]) {
        for url in urls { show(.browser(BrowserTarget(url: url))) }
    }

    // MARK: - Windows

    func show(_ request: WindowRequest) {
        hasRequestedWindow = true
        if request != .progress {
            shouldTerminateAfterProgress = false
        }
        pendingWindows.append(request)
        drainPendingWindows()
    }

    /// For a request that will open its own window once it has finished
    /// asking — folder access, say — so launch leaves the main window shut.
    func expectWindow() {
        hasRequestedWindow = true
    }

    /// Called from the menu bar, which exists from launch on.
    func install(_ action: OpenWindowAction) {
        guard openWindow == nil else { return }
        openWindow = action
        // Not from inside the scene update that handed the action over.
        Task { @MainActor in self.drainPendingWindows() }
    }

    func setMainWindowOpen(_ open: Bool) {
        isMainWindowOpen = open
        if open {
            shouldTerminateAfterProgress = false
        }
    }

    var hasOtherVisibleWindows: Bool {
        if let override = hasOtherOpenWindows { return override() }
        if isMainWindowOpen { return true }
        guard let app = NSApp else { return false }
        return app.windows.contains { window in
            guard window.isVisible, window.canBecomeMain else { return false }
            if let id = window.identifier?.rawValue,
               id == WindowID.progress || id.hasPrefix("\(WindowID.progress)-") {
                return false
            }
            return true
        }
    }

    private func handleQueueIdle() {
        // Closing the progress window mid-run hides it, it does not cancel.
        // A failure would otherwise finish unseen, possibly with no window
        // left at all, so bring the window back to say so.
        if !isProgressWindowOpen && hasProgressProblems {
            show(.progress)
        }
        terminateAfterProgressIfReady()
    }

    private func terminateAfterProgressIfReady() {
        guard shouldTerminateAfterProgress else { return }
        guard !queue.isBusy, !hasActiveProgressJobs, !hasProgressProblems else { return }
        shouldTerminateAfterProgress = false
        guard !hasOtherVisibleWindows else { return }
        onRequestTerminate()
    }

    #if DEBUG
    func seedProgressPreview(_ jobs: [Job]) {
        queue.seedForPreview(jobs)
        progressJobIDs = jobs.map(\.id)
    }
    #endif

    func setProgressWindowOpen(_ open: Bool) {
        isProgressWindowOpen = open
        if !open && !hasActiveProgressJobs {
            progressJobIDs = []
            terminateAfterProgressIfReady()
        }
    }

    var progressJobs: [Job] {
        let jobsByID = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return progressJobIDs.compactMap { jobsByID[$0] }
    }

    /// The progress window's "Cancel All": only its own jobs, not whatever
    /// the main window has queued.
    func cancelProgressJobs() {
        let jobs = progressJobs
        // Waiting ones first: cancelling the running job is asynchronous,
        // and the queue would otherwise start the next one in the meantime.
        for job in jobs where job.state == .waiting { job.cancel() }
        for job in jobs where job.state == .running { job.cancel() }
    }

    /// A finished row's ⓧ in the progress window: it has been seen, so it
    /// stops holding the window open (and stops blocking the quit after a
    /// Finder extraction).
    func dismissProgressJob(_ job: Job) {
        progressJobIDs.removeAll { $0 == job.id }
        terminateAfterProgressIfReady()
    }

    var hasActiveProgressJobs: Bool {
        progressJobs.contains { !$0.isFinished }
    }

    var hasProgressProblems: Bool {
        progressJobs.contains { $0.state == .failed || $0.finishedWithSkips }
    }

    func presentInProgressWindow(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        if !isProgressWindowOpen || (!hasActiveProgressJobs && !hasProgressProblems) {
            progressJobIDs = jobs.map(\.id)
        } else {
            progressJobIDs.append(contentsOf: jobs.map(\.id))
        }
        show(.progress)
    }

    private func drainPendingWindows() {
        guard let openWindow else { return }
        let requests = pendingWindows
        pendingWindows = []
        for request in requests {
            switch request {
            case .main: openWindow(id: WindowID.main)
            case .progress: openWindow(id: WindowID.progress)
            case .browser(let target): openWindow(id: WindowID.browser, value: target)
            case .checksums(let target): openWindow(id: WindowID.checksums, value: target)
            }
        }
    }

    func extract(_ urls: [URL], inProgressWindow: Bool? = nil, terminateWhenDone: Bool = false) {
        guard !urls.isEmpty else { return }
        if terminateWhenDone && !hasOtherVisibleWindows {
            shouldTerminateAfterProgress = true
        }
        let jobs = queue.enqueue(urls.map { .extract(archive: $0) })
        if inProgressWindow ?? !isMainWindowOpen {
            presentInProgressWindow(jobs)
        }
    }

    func beginCompression(of urls: [URL]) {
        guard !urls.isEmpty else { return }
        show(.main)
        compressionDraft = CompressionDraft(sources: urls, preferences: preferences)
    }

    func startCompression(_ draft: CompressionDraft) {
        preferences.profileID = draft.profileID
        preferences.defaultFormat = draft.formatName
        queue.enqueue([.compress(draft.request)])
        compressionDraft = nil
        // Only once the archive is on its way: cancelling the sheet keeps
        // the gathered items for another try.
        if draft.sources == stagedItems { stagedItems = [] }
    }

    // MARK: - Gathering items for an archive

    /// Adds dropped items to the ones waiting to be archived, once each.
    func stage(_ urls: [URL]) {
        stagedItems = Self.appending(urls, to: stagedItems)
    }

    func unstage(_ url: URL) {
        stagedItems.removeAll { $0 == url }
    }

    func clearStaged() {
        stagedItems = []
    }

    func compressStaged() {
        beginCompression(of: stagedItems)
    }

    // MARK: - Gathering archives to extract

    /// Adds dropped archives to the ones waiting to be extracted, once each.
    func stageArchives(_ urls: [URL]) {
        stagedArchives = Self.appending(urls, to: stagedArchives)
    }

    func unstageArchive(_ url: URL) {
        stagedArchives.removeAll { $0 == url }
    }

    func clearStagedArchives() {
        stagedArchives = []
    }

    func extractStaged() {
        extract(stagedArchives, inProgressWindow: false)
        stagedArchives = []
    }

    /// `list` and then each file URL in `urls` it does not hold yet.
    private static func appending(_ urls: [URL], to list: [URL]) -> [URL] {
        var list = list
        var seen = Set(list.map(\.standardizedFileURL))
        for url in urls where url.isFileURL {
            if seen.insert(url.standardizedFileURL).inserted { list.append(url) }
        }
        return list
    }

    // MARK: - Panels

    func chooseArchivesToExtract() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to extract.")
        panel.prompt = String(localized: "Extract")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        // Explicit choice, so no extension filter: if the engine can open it,
        // it gets extracted.
        extract(panel.urls)
    }

    func chooseArchivesToBrowse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to look inside.")
        panel.prompt = String(localized: "Open")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        browse(panel.urls)
    }

    func chooseArchivesToTest() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to test. Nothing is written: every entry is decoded and checked.")
        panel.prompt = String(localized: "Test")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        test(panel.urls)
    }

    func test(_ urls: [URL]) {
        queue.enqueue(urls.map { .test(archive: $0) })
    }

    func chooseItemsForChecksums() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files or folders to checksum.")
        panel.prompt = String(localized: "Checksum")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        show(.checksums(ChecksumTarget(urls: panel.urls)))
    }

    func chooseItemsToCompress() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files and folders to compress.")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        beginCompression(of: panel.urls)
    }

    /// The main window's right target, clicked rather than dropped on.
    func chooseItemsToStage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files and folders to add to the archive.")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        stage(panel.urls)
    }

    /// The main window's left target, clicked rather than dropped on.
    func chooseArchivesToStage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to extract.")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        // Explicit choice, so no extension filter, as for the toolbar.
        stageArchives(panel.urls)
    }

    // MARK: - JobInteraction

    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? {
        let useProgressWindow = isProgressWindowOpen || (queue.runningJob.map { progressJobIDs.contains($0.id) } ?? false)
        if useProgressWindow {
            if !isProgressWindowOpen { show(.progress) }
        } else if !isMainWindowOpen {
            show(.main)
        }
        if let app = NSApp { app.activate() }
        // Cancelling the job must close the sheet: jobs run one at a time, so
        // a sheet nobody dismisses would hold the whole queue. `cancel()` is
        // idempotent, which keeps the continuation to a single resume however
        // the sheet and the cancellation race.
        let holder = PromptHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = PasswordPrompt(archiveName: archive.lastPathComponent,
                                            incorrect: incorrect,
                                            offersKeychain: offersKeychain && preferences.offersKeychain) { [weak self] answer in
                    if useProgressWindow {
                        self?.progressPasswordPrompt = nil
                    } else {
                        self?.mainPasswordPrompt = nil
                    }
                    continuation.resume(returning: answer)
                }
                holder.prompt = prompt
                if useProgressWindow {
                    progressPasswordPrompt = prompt
                } else {
                    mainPasswordPrompt = prompt
                }
                // Cancelled before the sheet existed: the handler found no
                // prompt to close, so close it here.
                if Task.isCancelled { prompt.cancel() }
            }
        } onCancel: {
            Task { @MainActor in holder.prompt?.cancel() }
        }
    }

    func askWritableFolder(message: String, suggesting: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = String(localized: "Use This Folder")
        if let suggesting { panel.directoryURL = suggesting }

        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        FolderAccess.shared.grant(chosen)
        return chosen
    }
}

/// Hands the prompt to a cancellation handler, which cannot see inside the
/// continuation that creates it. Only touched on the main actor.
private nonisolated final class PromptHolder: @unchecked Sendable {
    var prompt: PasswordPrompt?
}

/// A sheet's worth of state, with exactly one way out.
@MainActor @Observable
final class PasswordPrompt: Identifiable {
    let id = UUID()
    let archiveName: String
    let incorrect: Bool
    let offersKeychain: Bool

    var password = ""
    var remember = false

    private var finish: ((PasswordAnswer?) -> Void)?

    init(archiveName: String, incorrect: Bool, offersKeychain: Bool,
         finish: @escaping (PasswordAnswer?) -> Void) {
        self.archiveName = archiveName
        self.incorrect = incorrect
        self.offersKeychain = offersKeychain
        self.finish = finish
    }

    /// Resumes the waiting job. Idempotent, because a sheet can be dismissed
    /// in more ways than it has buttons and resuming twice is a crash.
    func submit() {
        let answer = PasswordAnswer(password: password, remember: remember && offersKeychain)
        complete(password.isEmpty ? nil : answer)
    }

    func cancel() { complete(nil) }

    private func complete(_ answer: PasswordAnswer?) {
        guard let finish else { return }
        self.finish = nil
        finish(answer)
    }
}

/// What the compress sheet edits.
@MainActor @Observable
final class CompressionDraft: Identifiable {
    let id = UUID()
    let sources: [URL]

    var formatName: String {
        didSet { profile.format = formatName }
    }
    /// The profile the settings came from, and the settings themselves —
    /// which the Advanced section may have moved away from it.
    private(set) var profileID: UUID
    var profile: CompressionProfile
    var output: URL
    var password = ""
    var encryptsHeader = false
    /// Bytes per volume; 0 for one file.
    var volumeSize: UInt64 = 0
    /// Set when the save panel confirmed replacing the file at `output`.
    var replacesExisting = false

    let preferences: Preferences

    init(sources: [URL], preferences: Preferences) {
        self.sources = sources
        self.preferences = preferences
        var profile = preferences.profile(withID: preferences.profileID)
        profileID = profile.id

        let folder = ArchiveNaming.commonParent(of: sources)
            ?? URL.downloadsDirectory
        let name = ArchiveNaming.suggestedArchiveName(for: sources)
        let candidates = Self.formats(for: sources)
        let chosen = candidates.contains(preferences.defaultFormat)
            ? preferences.defaultFormat
            : (candidates.first ?? "7z")
        formatName = chosen
        profile.format = chosen
        self.profile = profile
        output = ArchiveNaming.unique(
            folder.appending(component: "\(name).\(Self.fileExtension(for: chosen))"))
    }

    // MARK: Profiles

    /// Starts over from `id`'s settings. A saved profile carries its own
    /// format, which then becomes the draft's — when this selection can
    /// take it.
    func choose(_ id: UUID) {
        let chosen = preferences.profile(withID: id)
        profileID = chosen.id
        let format = chosen.isBuiltIn ? formatName : chosen.format
        profile = chosen
        if availableFormats.contains(format), format != formatName {
            formatName = format
            formatChanged()
        }
        profile.format = formatName
    }

    /// Whether the settings still match the profile they started from.
    var isModified: Bool {
        var base = preferences.profile(withID: profileID)
        base.format = formatName
        return base != profile
    }

    func saveProfile(named name: String) {
        let saved = preferences.save(profile, as: name)
        profileID = saved.id
        profile = saved
    }

    var memory: MemoryEstimate? { MemoryEstimate(profile) }

    /// Methods this format can use; empty when it has only one.
    var availableMethods: [CompressionMethod] { CompressionMethod.offered(for: formatName) }

    /// The writable formats that make sense for this selection.
    ///
    /// `gzip`, `bzip2` and `xz` hold exactly one file — the engine answers
    /// `SZKErrorUnsupported` for a folder — so they are only offered when the
    /// selection is a single file.
    static func formats(for sources: [URL]) -> [String] {
        let singleFile = sources.count == 1 && !ArchiveNaming.isDirectory(sources[0])
        let singleMemberOnly: Set<String> = ["gzip", "bzip2", "xz"]
        let order = ["7z", "zip", "tar", "gzip", "bzip2", "xz", "wim"]
        return SevenZip.writableFormats
            .map(\.name)
            .filter { singleFile || !singleMemberOnly.contains($0) }
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    var availableFormats: [String] { Self.formats(for: sources) }

    /// Only 7z and zip take a password; only 7z can also hide the entry list.
    var supportsPassword: Bool { formatName == "7z" || formatName == "zip" }
    var supportsHeaderEncryption: Bool { formatName == "7z" }

    static func fileExtension(for formatName: String) -> String {
        switch formatName {
        case "gzip":  "gz"
        case "bzip2": "bz2"
        default:      formatName
        }
    }

    /// Keeps the output name in step with the chosen format.
    func formatChanged() {
        let stem = ArchiveNaming.stem(of: output)
        output = ArchiveNaming.unique(
            output.deletingLastPathComponent()
                .appending(component: "\(stem).\(Self.fileExtension(for: formatName))"))
        if !supportsPassword { password = "" }
        if !supportsHeaderEncryption { encryptsHeader = false }
        // A method one format has and the next does not falls back to the
        // new format's default, as does its dictionary.
        if let method = profile.method, !availableMethods.contains(method) {
            profile.method = nil
            profile.dictionary = nil
        }
        if formatName != "7z" { profile.solid = .automatic }
    }

    /// Whether the job will have to stop and ask before it can write here.
    /// Saying so in the sheet is better than a panel appearing later.
    var needsPermission: Bool {
        !FolderAccess.shared.prepare(output.deletingLastPathComponent())
    }

    var request: CompressionRequest {
        CompressionRequest(sources: sources,
                           output: output,
                           formatName: formatName,
                           profile: profile,
                           password: password.isEmpty ? nil : password,
                           encryptsHeader: encryptsHeader && supportsHeaderEncryption,
                           volumeSize: volumeSize,
                           excludedNames: preferences.creationExclusions,
                           storesSymbolicLinks: preferences.storesSymbolicLinks,
                           storesHardLinks: preferences.storesHardLinks,
                           replacesExisting: replacesExisting)
    }
}
