//
//  SettingsView.swift
//  7-Mac
//

import AppKit
import FinderSync
import SwiftUI
import SevenZipKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    /// Asked again whenever the app comes back to the front: the switch
    /// lives in System Settings, and that is where the person just was.
    @State private var finderMenuEnabled = FIFinderSyncController.isExtensionEnabled
    @State private var showsPermissions = false
    @State private var isDefaultApp = DefaultArchiveApp.isDefault

    var body: some View {
        @Bindable var preferences = model.preferences

        // Tabs, as in every Mac app's settings window: one page of eight
        // sections read as a long form rather than as settings, and the
        // toolbar tabs are what the system draws for a Settings scene.
        TabView {
            general(preferences: $preferences)
                .tabItem { Label("General", systemImage: "gearshape") }
            extracting(preferences: $preferences)
                .tabItem { Label("Extract", systemImage: "arrow.down.doc") }
            compressing(preferences: $preferences)
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
            passwords(preferences: $preferences)
                .tabItem { Label("Passwords", systemImage: "key") }
        }
        .frame(width: 500)
        .sheet(isPresented: $showsPermissions) {
            PermissionsView()
                .environment(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            finderMenuEnabled = FIFinderSyncController.isExtensionEnabled
            isDefaultApp = DefaultArchiveApp.isDefault
        }
    }

    private func general(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                // A menu row like the pickers below it: a segmented control
                // in a grouped form never filled its row and left a gap.
                Picker("Appearance", selection: preferences.appearance) {
                    ForEach(AppearanceChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
            }

            Section {
                LabeledContent("Default app") {
                    HStack {
                        Text(isDefaultApp ? "7-Mac" : "Another app")
                            .foregroundStyle(.secondary)
                        if !isDefaultApp {
                            Button("Use 7-Mac") {
                                Task {
                                    await DefaultArchiveApp.makeDefault()
                                    isDefaultApp = DefaultArchiveApp.isDefault
                                }
                            }
                        }
                    }
                }
                Picker("Open from Finder", selection: preferences.openAction) {
                    ForEach(OpenAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
            } header: {
                Text("Opening")
            } footer: {
                Text("Items dropped on the window are gathered to extract or compress. File › Open… always shows contents.")
            }

            Section {
                LabeledContent("Finder menu") {
                    HStack {
                        Text(finderMenuEnabled ? "On" : "Off")
                            .foregroundStyle(.secondary)
                        Button(finderMenuEnabled ? "Manage…" : "Turn On…") {
                            FIFinderSyncController.showExtensionManagementInterface()
                        }
                    }
                }
            } header: {
                Text("Finder")
            } footer: {
                Text("Adds 7-Mac to the right-click menu in the Finder. Turn it on in System Settings › Login Items & Extensions.")
            }

            Section {
                Button("Check Permissions…") { showsPermissions = true }
            } header: {
                Text("Permissions")
            } footer: {
                Text("7-Mac can only write to folders you have allowed.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func extracting(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                Picker("Put files", selection: preferences.destinationPolicy) {
                    ForEach(DestinationPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                if preferences.wrappedValue.destinationPolicy == .fixedFolder {
                    LabeledContent("Folder") {
                        HStack(spacing: 8) {
                            Text(preferences.wrappedValue.fixedDestination?.lastPathComponent ?? String(localized: "Not chosen"))
                                .foregroundStyle(preferences.wrappedValue.fixedDestination == nil ? .secondary : .primary)
                            Button("Choose…") { chooseFixedFolder() }
                        }
                    }
                }
                Picker("If file exists", selection: preferences.overwritePolicy) {
                    ForEach(SZKOverwritePolicy.offered, id: \.rawValue) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Toggle("Show in Finder", isOn: preferences.revealWhenDone)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func compressing(preferences: Bindable<Preferences>) -> some View {
        let excludes = preferences.wrappedValue.excludesSystemFiles
        let storesLinks = preferences.wrappedValue.storesSymbolicLinks
        return Form {
            Section {
                Toggle("Skip system files", isOn: preferences.excludesSystemFiles)
            }

            if excludes {
                Section {
                    // Label hidden: as a leading label it squeezed the names
                    // into a right-aligned column beside it.
                    TextField("Names", text: Binding(
                        get: { preferences.wrappedValue.excludedNames.joined(separator: ", ").replacingOccurrences(of: "\r", with: "\\r") },
                        set: { preferences.wrappedValue.excludedNames = Self.names(from: $0) }),
                              axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...4)
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            preferences.wrappedValue.excludedNames = Preferences.defaultExcludedNames
                        }
                    }
                } header: {
                    Text("Skipped names")
                } footer: {
                    Text("Separate with commas. `*` and `?` work as in the Terminal.")
                }
            }

            Section {
                Toggle("Keep symbolic links", isOn: preferences.storesSymbolicLinks)
                Toggle("Keep hard links", isOn: preferences.storesHardLinks)
            } footer: {
                (storesLinks
                     ? Text("Links are stored as links.")
                     : Text("Links are replaced by what they point to."))
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func passwords(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                Toggle("Offer to save in Keychain",
                       isOn: preferences.offersKeychain)
            } footer: {
                Text("A password is saved only if you tick the box in the prompt. Turning this off also ignores saved passwords. They are tied to the archive's path, so moving the file forgets it.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    /// `a, b ,, c` → `["a", "b", "c"]`. `Icon\r`, the Finder's custom icon
    /// file, is written as `Icon\r` here and stored with its real carriage
    /// return.
    static func names(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\r", with: "\r") }
            .filter { !$0.isEmpty }
    }

    private func chooseFixedFolder() {
        Task {
            if let folder = await model.askWritableFolder(
                message: String(localized: "Choose the folder extractions should go into."), suggesting: nil) {
                model.preferences.fixedDestination = folder
            }
        }
    }
}

#if DEBUG
#Preview {
    let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
    return SettingsView()
        .environment(AppModel(preferences: prefs))
}
#endif
