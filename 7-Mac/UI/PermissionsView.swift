//
//  PermissionsView.swift
//  7-Mac
//
//  The sheet behind Settings › Check Permissions…: what the system currently
//  allows, and what to do about anything that is not right.
//

import AppKit
import FinderSync
import SwiftUI

struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var finder: [PermissionCheck] = []
    @State private var folders: [PermissionCheck] = []
    @State private var confirmsForgetAll = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Finder") {
                    ForEach(finder) { row($0) }
                }
                Section {
                    if folders.isEmpty {
                        Text("No folders allowed yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(folders) { row($0) }
                    HStack {
                        Button("Allow a Folder…") { allowFolder() }
                        Spacer()
                        Button("Forget All Folders", role: .destructive) {
                            confirmsForgetAll = true
                        }
                        .disabled(FolderAccess.shared.grantedFolders.isEmpty)
                    }
                } header: {
                    Text("Folders")
                } footer: {
                    Text("Folders protected by macOS itself, such as the Photos library, stay closed to every app whatever you allow here. 7-Mac skips them and says so.")
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(minWidth: 520, idealWidth: 520, minHeight: 380, idealHeight: 520)
        .confirmationDialog("Forget all allowed folders?", isPresented: $confirmsForgetAll) {
            Button("Forget All Folders", role: .destructive) {
                FolderAccess.shared.forgetEverything()
                refresh()
            }
        } message: {
            Text("7-Mac will ask again the next time it needs to write to them.")
        }
        .onAppear(perform: refresh)
        // The user changes these in System Settings, so re-check on return
        // instead of offering a manual refresh button.
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                refresh()
            }
        }
    }

    private func row(_ check: PermissionCheck) -> some View {
        LabeledContent {
            switch check.action {
            case .manageFinderExtension:
                Button(check.status == .ok ? "Manage…" : "Turn On…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                .controlSize(.small)
            case .forget(let folder):
                Button("Remove", role: .destructive) {
                    FolderAccess.shared.forget(folder)
                    refresh()
                }
                .controlSize(.small)
            case nil:
                EmptyView()
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Healthy rows stay quiet; only problems get an icon. The fixed
                // slot keeps titles aligned either way.
                Image(systemName: symbol(check.status))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint(check.status))
                    .opacity(check.status == .ok ? 0 : 1)
                    .frame(width: 20)
                    .accessibilityLabel(label(check.status))
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(check.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func refresh() {
        finder = PermissionReport.finderChecks()
        folders = PermissionReport.folderChecks()
    }

    private func allowFolder() {
        Task {
            _ = await model.askWritableFolder(
                message: String(localized: "Choose a folder 7-Mac may use without asking. Everything inside it is included: your home folder covers almost everything."),
                suggesting: PermissionReport.realHome)
            refresh()
        }
    }

    private func symbol(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok:      "checkmark.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    private func tint(_ status: PermissionCheck.Status) -> Color {
        switch status {
        case .ok:      .green
        case .warning: .orange
        case .problem: .red
        }
    }

    private func label(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok:      String(localized: "OK")
        case .warning: String(localized: "Needs attention")
        case .problem: String(localized: "Not working")
        }
    }
}

#if DEBUG
#Preview {
    let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
    return PermissionsView()
        .environment(AppModel(preferences: prefs))
}
#endif
