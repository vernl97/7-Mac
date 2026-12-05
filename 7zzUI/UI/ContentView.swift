//
//  ContentView.swift
//  7zzUI
//
//  The one window. Empty, it is a single place to drop things on. Once
//  something is gathered it becomes one Finder-style list: archives to
//  extract, items to compress, and the queue, with the buttons that start
//  things in a bar along the bottom. Nothing starts until one is pressed.
//
//  While a drag is over the window it splits in two, so the person picks
//  extract or compress by where they let go instead of by which of two
//  permanent panes they aimed at.
//

import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropSide: DropSide?
    @State private var width: CGFloat = 0
    @State private var showsWelcome = false

    private var isEmpty: Bool {
        model.stagedArchives.isEmpty && model.stagedItems.isEmpty && model.queue.jobs.isEmpty
    }

    var body: some View {
        @Bindable var model = model

        Group {
            if isEmpty { EmptyState() } else { MainList() }
        }
        .frame(minWidth: 520, minHeight: 400)
        .overlay {
            if let dropSide {
                DropOverlay(side: dropSide)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dropSide)
        .animation(reduceMotion ? nil : .default, value: isEmpty)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Item providers rather than `dropDestination(for:)`: a Finder drag
        // arrives as `public.file-url` plus a sandbox extension for each
        // item, and this is the path that hands both over intact. One
        // delegate for the whole window, choosing by location, because
        // nested targets that appear mid-drag hand `isTargeted` back and
        // forth and flicker.
        .onDrop(of: [.fileURL], delegate: WindowDropDelegate(width: width, side: $dropSide, model: model))
        .navigationSubtitle(subtitle)
        // Nothing gathered: the title would only name the app over an empty
        // window, as a blank Finder window has none. It comes back with the
        // count under it, which is what it is there to carry. The window
        // keeps its name for the Window menu and Mission Control.
        .hidesTitle(subtitle.isEmpty)
        .hidesToolbarBackground(isEmpty)
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible)
            }
            // Named, not left automatic: without the title the automatic
            // placement slides up against the traffic lights.
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Open…", systemImage: "folder") {
                    model.chooseArchivesToBrowse()
                }
                .help("Look inside an archive")
                Button("Extract…", systemImage: "arrow.down.document") {
                    model.chooseArchivesToExtract()
                }
                .help("Extract")
                Button("Compress…", systemImage: "archivebox") {
                    model.chooseItemsToCompress()
                }
                .help("Compress")
                Menu("More", systemImage: "ellipsis") {
                    Button("Test Archive…") { model.chooseArchivesToTest() }
                    Button("Checksums…") { model.chooseItemsForChecksums() }
                }
            }
        }
        .sheet(item: $model.mainPasswordPrompt) { PasswordSheet(prompt: $0) }
        // The system save panel, not a SwiftUI sheet: see CompressPanel.
        .background(CompressPanelPresenter(draft: model.compressionDraft, model: model))
        .sheet(item: $model.shownTestReport) { report in
            TestReportView(report: report) { model.shownTestReport = nil }
        }
        // The first time the window opens, however the app was launched.
        .sheet(isPresented: $showsWelcome) { WelcomeView() }
        .onAppear {
            model.setMainWindowOpen(true)
            showsWelcome = !model.preferences.hasShownWelcome
        }
        .onDisappear {
            model.setMainWindowOpen(false)
        }
    }

    /// What is gathered, under the title, the way the Finder puts a
    /// folder's item count there.
    private var subtitle: String {
        var parts: [String] = []
        if !model.stagedArchives.isEmpty {
            parts.append(String(AttributedString(localized: "^[\(model.stagedArchives.count) archive](inflect: true)").characters))
        }
        if !model.stagedItems.isEmpty {
            parts.append(String(AttributedString(localized: "^[\(model.stagedItems.count) item](inflect: true)").characters))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Dropping

private enum DropSide {
    /// Archives are gathered to extract; anything else, which cannot be
    /// extracted, is set aside to compress — what a drop always did.
    case extract
    /// Everything, archives included, goes into a new archive.
    case compress
}

private struct WindowDropDelegate: DropDelegate {
    let width: CGFloat
    @Binding var side: DropSide?
    let model: AppModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        side = side(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let current = side(at: info.location)
        if side != current { side = current }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        side = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let target = side(at: info.location)
        side = nil
        let providers = info.itemProviders(for: [.fileURL])
        Task {
            let urls = await fileURLs(from: providers)
            switch target {
            case .extract:  model.acceptDrop(urls)
            case .compress: model.stage(urls)
            }
        }
        return true
    }

    private func side(at location: CGPoint) -> DropSide {
        location.x < width / 2 ? .extract : .compress
    }
}

/// The window, split in two under a drag.
private struct DropOverlay: View {
    let side: DropSide

    var body: some View {
        HStack(spacing: 12) {
            DropChoice(title: "Extract", subtitle: "Gather archives to extract",
                       symbol: "arrow.down.document", isActive: side == .extract)
            DropChoice(title: "Compress", subtitle: "Gather into a new archive",
                       symbol: "archivebox", isActive: side == .compress)
        }
        .padding(16)
        .background(.regularMaterial)
        .accessibilityHidden(true)
    }
}

private struct DropChoice: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let symbol: String
    let isActive: Bool

    /// The two targets are a drop boundary, the one frame here that has a
    /// job. On macOS 26 and later their corners follow the window's, which
    /// macOS 27 made tighter, instead of a radius of our own.
    var body: some View {
        if #available(macOS 26, *) {
            framed(in: ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: false))
        } else {
            framed(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func framed<S: Shape>(in shape: S) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isActive ? Color.accentColor.opacity(0.12) : .clear, in: shape)
        .overlay {
            // A stroke inset by half its width, as `strokeBorder` would
            // draw it: the concentric shape cannot be inset itself.
            if isActive {
                shape.stroke(Color.accentColor, lineWidth: 2)
                    .padding(1)
            } else {
                shape.stroke(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .padding(0.75)
            }
        }
    }
}

// MARK: - Empty

/// Nothing gathered, nothing queued: one quiet invitation to drop.
private struct EmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Laid out by hand: `ContentUnavailableView` keeps a fixed gap
        // between icon and title that read as too loose without a
        // description under it.
        VStack(spacing: 6) {
            Image(systemName: "archivebox")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("Drop files here")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack {
                Button("Choose Archives…") { model.chooseArchivesToStage() }
                    .help("Click to choose archives to extract")
                Button("Choose Files…") { model.chooseItemsToStage() }
                    .help("Click to choose files and folders to archive")
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - List

/// One row of the main window's table: something gathered, or a job.
private enum MainRow: Identifiable {
    case archive(URL)
    case item(URL)
    case job(Job)

    enum ID: Hashable {
        case archive(URL)
        case item(URL)
        case job(UUID)
    }

    var id: ID {
        switch self {
        case .archive(let url): .archive(url)
        case .item(let url):    .item(url)
        case .job(let job):     .job(job.id)
        }
    }
}

private struct StagedFileMetadata {
    let size: String
    let kind: String
    let icon: NSImage

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedTypeDescriptionKey])
        // The Finder shows no size for a folder until asked to work it out.
        if values?.isDirectory != true, let bytes = values?.fileSize {
            size = Display.bytes(UInt64(bytes))
        } else {
            size = "--"
        }
        kind = values?.localizedTypeDescription ?? ""
        icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }
}

/// What is gathered and what is running, as sections of one Finder-style
/// list: Name, Size and Kind, small icons, no buttons on the rows. Space
/// previews, a double-click opens, Delete removes — as in the Finder.
private struct MainList: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<MainRow.ID> = []
    @State private var previewURL: URL?
    @State private var metadataCache: [URL: StagedFileMetadata] = [:]

    var body: some View {
        Table(of: MainRow.self, selection: $selection) {
            TableColumn("Name") { row in
                switch row {
                case .archive(let url), .item(let url):
                    FileNameCell(url: url, icon: metadata(for: url).icon)
                case .job(let job):
                    JobRow(job: job)
                }
            }
            .width(min: 200, ideal: 340)

            TableColumn("Size") { row in
                Text(size(of: row))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)

            TableColumn("Kind") { row in
                Text(kind(of: row))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .width(min: 100, ideal: 200)
        } rows: {
            if !model.stagedArchives.isEmpty {
                Section {
                    ForEach(model.stagedArchives, id: \.self) { TableRow(MainRow.archive($0)) }
                } header: {
                    Text("To Extract")
                }
            }
            if !model.stagedItems.isEmpty {
                Section {
                    ForEach(model.stagedItems, id: \.self) { TableRow(MainRow.item($0)) }
                } header: {
                    Text("To Compress")
                }
            }
            if !model.queue.jobs.isEmpty {
                Section {
                    ForEach(model.queue.jobs) { TableRow(MainRow.job($0)) }
                } header: {
                    Text("Activity")
                }
            }
        }
        .finderTableStyle()
        .contextMenu(forSelectionType: MainRow.ID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            open(ids)
        }
        .onKeyPress(.space) {
            if previewURL != nil {
                previewURL = nil
                return .handled
            }
            guard let url = selectedFiles.first else { return .ignored }
            previewURL = url
            return .handled
        }
        .quickLookPreview($previewURL, in: selectedFiles)
        .onDeleteCommand { remove(selection) }
        .onAppear { syncMetadataCache() }
        .onChange(of: stagedURLs) { _, _ in
            syncMetadataCache()
        }
        .onChange(of: validIDs) { _, ids in
            selection.formIntersection(ids)
        }
        .edgeBar(.bottom) {
            ActionBar()
        }
    }

    private var stagedURLs: [URL] {
        model.stagedArchives + model.stagedItems
    }

    private func metadata(for url: URL) -> StagedFileMetadata {
        metadataCache[url] ?? StagedFileMetadata(url: url)
    }

    private func syncMetadataCache() {
        let active = Set(stagedURLs)
        metadataCache = metadataCache.filter { active.contains($0.key) }
        for url in active where metadataCache[url] == nil {
            metadataCache[url] = StagedFileMetadata(url: url)
        }
    }

    private var validIDs: Set<MainRow.ID> {
        Set(model.stagedArchives.map { .archive($0) }
            + model.stagedItems.map { .item($0) }
            + model.queue.jobs.map { .job($0.id) })
    }

    /// Selected files and folders, in list order, for Quick Look.
    private var selectedFiles: [URL] {
        (model.stagedArchives.filter { selection.contains(.archive($0)) })
            + (model.stagedItems.filter { selection.contains(.item($0)) })
    }

    private func job(_ id: UUID) -> Job? {
        model.queue.jobs.first { $0.id == id }
    }

    // MARK: Columns

    private func size(of row: MainRow) -> String {
        switch row {
        case .archive(let url), .item(let url):
            return metadata(for: url).size
        case .job(let job):
            // As the Finder does mid-copy: the Kind column has the progress.
            guard let outcome = job.outcome else { return "--" }
            return Display.bytes(job.isExtraction ? outcome.bytes : outcome.archiveSize)
        }
    }

    /// The Finder's Kind for a file; for a job, what it is doing or did.
    private func kind(of row: MainRow) -> String {
        switch row {
        case .archive(let url), .item(let url):
            return metadata(for: url).kind
        case .job(let job):
            return job.statusLine
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func menu(for ids: Set<MainRow.ID>) -> some View {
        let files = files(in: ids)
        if !files.isEmpty {
            if files.contains(where: ArchiveNaming.looksLikeArchive) {
                Button("Show Contents") { model.browse(files.filter(ArchiveNaming.looksLikeArchive)) }
            }
            Button("Quick Look") { previewURL = files.first }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
            Divider()
            Button("Remove") { remove(ids) }
        } else if ids.count == 1, case .job(let id) = ids.first, let job = job(id) {
            jobMenu(job)
        }
    }

    @ViewBuilder
    private func jobMenu(_ job: Job) -> some View {
        if !job.isFinished {
            Button("Cancel") { job.cancel() }
        }
        if let report = job.testReport {
            Button("Show Report") { model.shownTestReport = report }
        }
        if let archive = job.browsableArchive {
            Button("Show Contents") { model.browse([archive]) }
            if !job.isTest {
                Button("Test") { model.test([archive]) }
            }
        }
        if job.resultURL != nil {
            Button("Show in Finder") { job.revealResult() }
        }
    }

    /// Double-click or Return. Archives open in a browser and anything else
    /// is shown in the Finder; a finished job shows what it made.
    private func open(_ ids: Set<MainRow.ID>) {
        let files = files(in: ids)
        let archives = files.filter(ArchiveNaming.looksLikeArchive)
        let others = files.filter { !ArchiveNaming.looksLikeArchive($0) }
        if !archives.isEmpty { model.browse(archives) }
        if !others.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(others) }

        for case .job(let id) in ids {
            guard let job = job(id) else { continue }
            if let report = job.testReport {
                model.shownTestReport = report
            } else if job.resultURL != nil {
                job.revealResult()
            } else if let archive = job.browsableArchive {
                model.browse([archive])
            }
        }
    }

    /// Delete: gathered items leave the list; jobs still to finish stop.
    private func remove(_ ids: Set<MainRow.ID>) {
        for id in ids {
            switch id {
            case .archive(let url): model.unstageArchive(url)
            case .item(let url):    model.unstage(url)
            case .job(let id):      job(id)?.cancel()
            }
        }
        selection.subtract(ids.filter {
            if case .job = $0 { return false }
            return true
        })
    }

    private func files(in ids: Set<MainRow.ID>) -> [URL] {
        ids.compactMap {
            switch $0 {
            case .archive(let url), .item(let url): url
            case .job: nil
            }
        }
    }
}

/// The bottom bar: clearing on the left, starting on the right, one
/// default button — where a Mac window keeps the button that commits.
/// The list scrolls under it: see `edgeBar`.
private struct ActionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasArchives = !model.stagedArchives.isEmpty
        let hasItems = !model.stagedItems.isEmpty

        HStack(spacing: 8) {
            if hasArchives || hasItems {
                Button("Clear") {
                    model.clearStagedArchives()
                    model.clearStaged()
                }
            }
            if model.queue.hasFinishedJobs {
                Button("Clear Finished") { model.queue.clearFinished() }
            }
            Spacer(minLength: 8)
            if hasArchives {
                Button("Start Extraction") { model.extractStaged() }
                    // Return starts whichever is alone; with both
                    // gathered, it is the archive, which asks first.
                    .keyboardShortcut(hasItems ? nil : .defaultAction)
            }
            if hasItems {
                Button("Create Archive…") { model.compressStaged() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct FileNameCell: View {
    let url: URL
    let icon: NSImage

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 16, height: 16)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(url.path(percentEncoded: false))
    }
}

#if DEBUG
#Preview {
    let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
    prefs.hasShownWelcome = true
    let model = AppModel(preferences: prefs)
    return ContentView()
        .environment(model)
        .frame(width: 720, height: 520)
}

#Preview("Gathered") {
    let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
    prefs.hasShownWelcome = true
    let model = AppModel(preferences: prefs)
    model.stageArchives([URL(filePath: "/tmp/Photos 2026.zip"), URL(filePath: "/tmp/Backup.7z")])
    model.stage([URL(filePath: "/System/Library/CoreServices/Finder.app"), URL(filePath: "/etc/hosts")])
    let running = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
    running.begin()
    running.totalBytes = 120_000_000
    running.completedBytes = 48_000_000
    let done = Job(.extract(archive: URL(filePath: "/tmp/Assets.zip")))
    done.begin()
    done.finish(ArchiveOutcome(files: 42, folders: 5, bytes: 18_400_000), at: URL(filePath: "/tmp/Assets"))
    model.queue.seedForPreview([done, running])
    return ContentView()
        .environment(model)
        .frame(width: 720, height: 520)
}
#endif
