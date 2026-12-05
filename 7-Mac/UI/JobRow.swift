//
//  JobRow.swift
//  7-Mac
//
//  A job in the main window's list, as the Name cell: what it is, a small
//  bar while it runs and a way to stop it. The Size and Kind columns say
//  how much and what is happening, so the row stays one line, like a
//  file being copied in a Finder list.
//

import AppKit
import SwiftUI

struct JobRow: View {
    let job: Job

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(job.title)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            if job.state == .running {
                ProgressView(value: job.fractionCompleted)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .frame(width: 80)
                    .accessibilityLabel(job.title)
            }

            if !job.isFinished {
                Button("Cancel", systemImage: "xmark.circle.fill") { job.cancel() }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
        }
        .help(job.skippedDetail ?? (job.currentPath.isEmpty ? job.statusLine : job.currentPath))
    }

    private var icon: String {
        switch job.state {
        case .waiting:   "clock"
        case .running:   job.isTest ? "checkmark.shield" : (job.isExtraction ? "arrow.down.document" : "archivebox")
        case .finished where job.testReport?.isHealthy == false: "exclamationmark.shield.fill"
        case .finished where job.finishedWithSkips: "exclamationmark.circle.fill"
        case .finished:  job.isTest ? "checkmark.shield.fill" : "checkmark.circle.fill"
        case .failed:    "exclamationmark.triangle.fill"
        case .cancelled: "slash.circle"
        }
    }

    private var tint: Color {
        switch job.state {
        case .finished where job.testReport?.isHealthy == false: .orange
        case .finished where job.finishedWithSkips: .orange
        case .finished: .green
        case .failed:   .red
        case .running:  .accentColor
        default:        .secondary
        }
    }
}
