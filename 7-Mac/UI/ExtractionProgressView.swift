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

        VStack(spacing: 0) {
            if model.progressJobs.count <= 4 {
                jobList
            } else {
                ScrollView {
                    jobList
                }
                .frame(height: 260)
            }

            if !model.hasActiveProgressJobs && model.hasProgressProblems {
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .frame(width: 380)
        .sheet(item: $model.progressPasswordPrompt) { PasswordSheet(prompt: $0) }
        .onAppear {
            model.setProgressWindowOpen(true)
            dismissIfFinishedCleanly()
        }
        .onDisappear {
            model.setProgressWindowOpen(false)
        }
        .onChange(of: model.hasActiveProgressJobs) {
            dismissIfFinishedCleanly()
        }
        .onChange(of: model.progressJobs.isEmpty) {
            if model.progressJobs.isEmpty {
                dismiss()
            }
        }
    }

    private var jobList: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.progressJobs.enumerated()), id: \.element.id) { index, job in
                if index > 0 {
                    Divider()
                }
                JobRow(job: job)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
    }

    private func dismissIfFinishedCleanly() {
        if !model.hasActiveProgressJobs && !model.hasProgressProblems {
            dismiss()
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
