//
//  ExtractionProgressView.swift
//  7-Mac
//
//  A compact progress window shown when extracting archives without opening
//  the main window.
//

import SwiftUI

struct ExtractionProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        let jobs = model.progressJobs
        let isActive = model.hasActiveProgressJobs
        let hasProblems = model.hasProgressProblems

        VStack(spacing: 0) {
            // One scroll view at every count, sized to its rows up to a cap:
            // switching between a plain list and a fixed-height scroll view
            // shrank the window when a fifth job arrived, and rebuilt the rows.
            ScrollView {
                jobList(jobs)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)

            if isActive {
                footer {
                    Button(jobs.count(where: { !$0.isFinished }) > 1 ? "Cancel All" : "Cancel") {
                        model.cancelProgressJobs()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            } else if hasProblems {
                footer {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 380)
        .navigationTitle(title(jobs: jobs, isActive: isActive))
        .sheet(item: $model.progressPasswordPrompt) { PasswordSheet(prompt: $0) }
        .onAppear {
            model.setProgressWindowOpen(true)
        }
        .onDisappear {
            model.setProgressWindowOpen(false)
        }
        // Closing the instant the last job succeeds made a quick extraction
        // a flicker. The pause lets the checkmark register; a job arriving
        // meanwhile changes the id and cancels it.
        .task(id: !isActive && !hasProblems) {
            guard !isActive && !hasProblems else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            dismiss()
        }
        .onChange(of: jobs.isEmpty) {
            if jobs.isEmpty {
                dismiss()
            }
        }
    }

    private func footer(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Spacer()
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func jobList(_ jobs: [Job]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
                if index > 0 {
                    Divider()
                }
                JobRow(job: job)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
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
#endif
