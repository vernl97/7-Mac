//
//  MainList.swift
//  7zzUI
//
//  The main window once something is gathered: archives to extract,
//  items to compress and the queue in one Finder-style list, with the
//  buttons that start them in a bar along the bottom.
//

import AppKit
import QuickLook
import SwiftUI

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
struct MainList: View {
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
