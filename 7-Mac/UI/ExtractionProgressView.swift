//
//  ExtractionProgressView.swift
//  7-Mac
//
//  A compact progress window shown when extracting archives without opening
//  the main window. Modelled on the Finder's own copy window: one row per
//  job, rows leave as they finish, and the window goes with the last one.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExtractionProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        let jobs = model.progressJobs
        // What the Finder keeps on screen: work still to do, and anything
        // that went wrong. A clean finish or a cancel just leaves.
        let rows = jobs.filter { !$0.isFinished || $0.state == .failed || $0.finishedWithSkips }
        let isActive = model.hasActiveProgressJobs

        // One scroll view at every count, sized to its rows up to a cap:
        // switching between a plain list and a fixed-height scroll view
        // shrank the window when a fifth job arrived, and rebuilt the rows.
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, job in
                    if index > 0 {
                        Divider()
                    }
                    // Only one OK answers Return, as only one alert would.
                    ExtractionProgressRow(job: job,
                                          isDefault: job.id == rows.first(where: \.isFinished)?.id)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 400)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 420)
        // The title bar is hidden like the Finder's, but the title still
        // names the window in the Window menu and Mission Control.
        .navigationTitle(title(jobs: jobs, isActive: isActive))
        .background {
            // Esc, which the Finder's window has no button for either.
            Button("Cancel All") {
                if isActive { model.cancelProgressJobs() } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(item: $model.progressPasswordPrompt) { PasswordSheet(prompt: $0) }
        .onAppear {
            model.setProgressWindowOpen(true)
        }
        .onDisappear {
            model.setProgressWindowOpen(false)
        }
        .onChange(of: rows.isEmpty, initial: true) {
            if rows.isEmpty {
                dismiss()
            }
        }
    }

    /// The static scene title said "Extracting" even over a list of failures.
    private func title(jobs: [Job], isActive: Bool) -> String {
        if isActive {
            guard jobs.count > 1 else { return String(localized: "Extracting") }
            let current = min(jobs.count(where: \.isFinished) + 1, jobs.count)
            return String(localized: "Extracting \(current) of \(jobs.count)")
        }
        if jobs.contains(where: { $0.state == .failed }) {
            return String(localized: "Extraction Failed")
        }
        if jobs.contains(where: \.finishedWithSkips) {
            return String(localized: "Extraction Finished with Warnings")
        }
        return String(localized: "Extracting")
    }
}

/// One Finder-style row: the archive's icon, what is happening and where,
/// a bar with its stop button beside it, and how far along it is.
///
/// Not `JobRow`: the main window's queue keeps finished jobs and shows
/// speed and the current file; this window follows the Finder instead.
private struct ExtractionProgressRow: View {
    @Environment(AppModel.self) private var model
    let job: Job
    let isDefault: Bool

    var body: some View {
        if job.isFinished {
            problem
        } else {
            progress
        }
    }

    private var progress: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 10) {
                    ProgressView(value: job.fractionCompleted)
                        .progressViewStyle(.linear)
                        .accessibilityLabel(headline)

                    Button("Cancel", systemImage: "xmark.circle.fill") { job.cancel() }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }

                Text(detail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// A failure, or a finish with skipped entries, the way the Finder's
    /// window reports one: the item's icon with a warning badge, plain
    /// sentences rather than red text, and an OK to put it away.
    private var problem: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 32, height: 32)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 14))
                        .offset(x: 3, y: 3)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(problemMessage)
                    .fixedSize(horizontal: false, vertical: true)

                Text(problemReason)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(job.skippedDetail ?? "")

                HStack {
                    Spacer()
                    Button("OK") { model.dismissProgressJob(job) }
                        .keyboardShortcut(isDefault ? .defaultAction : nil)
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var isSelection: Bool {
        if case .extractEntries(let selection) = job.request { return selection.indexes != nil }
        return false
    }

    private var problemMessage: String {
        if job.state == .failed {
            return isSelection
                ? String(localized: "\(job.title) couldn’t be extracted.")
                : String(localized: "“\(job.title)” couldn’t be extracted.")
        }
        return isSelection
            ? String(localized: "Not all of \(job.title) could be extracted.")
            : String(localized: "Not all of “\(job.title)” could be extracted.")
    }

    /// The engine's reason for a failure; for skips, which entries and why.
    private var problemReason: String {
        if job.state == .failed { return job.statusLine }
        return job.skippedDetail ?? job.statusLine
    }

    /// "Extracting “Photos.zip” to “Downloads”", the way the Finder says
    /// "Copying … to …". The folder is only known once the job has started.
    private var headline: String {
        guard let folder = job.destinationFolder?.lastPathComponent else {
            return isSelection
                ? String(localized: "Extracting \(job.title)")
                : String(localized: "Extracting “\(job.title)”")
        }
        return isSelection
            ? String(localized: "Extracting \(job.title) to “\(folder)”")
            : String(localized: "Extracting “\(job.title)” to “\(folder)”")
    }

    /// "48 MB of 120 MB – about 10 seconds left": the Finder's line, without
    /// the speed and current file the main window's rows add.
    private var detail: String {
        guard job.state == .running, job.note == nil, job.totalBytes > 0 else {
            return job.statusLine
        }
        let amount = String(localized: "\(Display.bytes(job.completedBytes)) of \(Display.bytes(job.totalBytes))")
        guard let secondsRemaining = job.secondsRemaining else { return amount }
        return "\(amount) – \(Display.remaining(secondsRemaining))"
    }

    private var icon: NSImage {
        switch job.request {
        case .extract(let archive):
            return NSWorkspace.shared.icon(forFile: archive.path(percentEncoded: false))
        case .extractEntries(let selection):
            let type = UTType(filenameExtension: (selection.archiveName as NSString).pathExtension)
            return NSWorkspace.shared.icon(for: type ?? .archive)
        default:
            return NSWorkspace.shared.icon(for: .archive)
        }
    }
}

#if DEBUG
@MainActor
private func makePreviewModel(configure: () -> [Job]) -> AppModel {
    let suite = "Preview-\(UUID().uuidString)"
    let prefs = Preferences(defaults: UserDefaults(suiteName: suite)!)
    let model = AppModel(preferences: prefs)
    model.seedProgressPreview(configure())
    return model
}

#Preview("Extracting") {
    let model = makePreviewModel {
        let job = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
        job.begin()
        job.totalBytes = 120_000_000
        job.completedBytes = 48_000_000
        job.currentPath = "Sources/Engine/ArchiveCore.cpp"
        job.destinationFolder = URL(filePath: "/tmp/Downloads")
        return [job]
    }
    ExtractionProgressView()
        .environment(model)
}

#Preview("Multiple Jobs") {
    let model = makePreviewModel {
        let done = Job(.extract(archive: URL(filePath: "/tmp/Assets.zip")))
        done.begin()
        done.finish(ArchiveOutcome(files: 42, folders: 5, bytes: 18_400_000),
                    at: URL(filePath: "/tmp/Assets"))

        let running = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
        running.begin()
        running.totalBytes = 120_000_000
        running.completedBytes = 48_000_000
        running.currentPath = "Sources/Engine/ArchiveCore.cpp"
        running.destinationFolder = URL(filePath: "/tmp/Downloads")

        let waiting = Job(.extract(archive: URL(filePath: "/tmp/Logs.tar.xz")))

        return [done, running, waiting]
    }
    ExtractionProgressView()
        .environment(model)
}

#Preview("Failed") {
    let model = makePreviewModel {
        let failed = Job(.extract(archive: URL(filePath: "/tmp/CorruptArchive.7z")))
        failed.begin()
        failed.fail(NSError(domain: NSCocoaErrorDomain,
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "The archive is damaged."]))
        return [failed]
    }
    ExtractionProgressView()
        .environment(model)
}
#Preview("Skipped Entries") {
    let model = makePreviewModel {
        let job = Job(.extract(archive: URL(filePath: "/tmp/Photos.zip")))
        job.begin()
        let skipped = NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [
            NSFilePathErrorKey: "/tmp/Photos/IMG_0042.HEIC",
            NSLocalizedDescriptionKey: "Data error",
        ])
        job.finish(ArchiveOutcome(files: 41, bytes: 92_000_000, entryErrors: [skipped]),
                   at: URL(filePath: "/tmp/Photos"))
        return [job]
    }
    ExtractionProgressView()
        .environment(model)
}
#endif
