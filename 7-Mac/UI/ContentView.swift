//
//  ContentView.swift
//  7-Mac
//
//  The one window. Empty, it is a single place to drop things on. Once
//  something is gathered it becomes one list: archives to extract, items to
//  compress, and the queue — each section with its own actions. Nothing
//  starts until its button is pressed.
//
//  While a drag is over the window it splits in two, so the person picks
//  extract or compress by where they let go instead of by which of two
//  permanent panes they aimed at.
//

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
        .toolbar {
            ToolbarItemGroup {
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
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Test Archive…") { model.chooseArchivesToTest() }
                    Button("Checksums…") { model.chooseItemsForChecksums() }
                }
            }
        }
        .sheet(item: $model.mainPasswordPrompt) { PasswordSheet(prompt: $0) }
        .sheet(item: $model.compressionDraft) { CompressSheet(draft: $0) }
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
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    var body: some View {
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
            if isActive {
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
            } else {
                shape.strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
    }
}

// MARK: - Empty

/// Nothing gathered, nothing queued: one quiet invitation to drop.
private struct EmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "archivebox")
                .font(.system(size: 48, weight: .ultraLight))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Drop files here")
                    .font(.title2.weight(.semibold))
                Text("Archives are gathered to extract, anything else to compress. Nothing starts until you say so.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 340)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Choose Archives…") { model.chooseArchivesToStage() }
                    .help("Click to choose archives to extract")
                Button("Choose Files…") { model.chooseItemsToStage() }
                    .help("Click to choose files and folders to archive")
            }
            .stagingButtonStyle()
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - List

/// What is gathered and what is running, as sections of one list.
private struct MainList: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<URL> = []

    var body: some View {
        List(selection: $selection) {
            if !model.stagedArchives.isEmpty {
                Section {
                    ForEach(model.stagedArchives, id: \.self) { url in
                        StagedItemRow(url: url) { model.unstageArchive(url) }
                    }
                } header: {
                    SectionHeader("To Extract", symbol: "arrow.down.document") {
                        Text("^[\(model.stagedArchives.count) archive](inflect: true)")
                    } actions: {
                        Button("Clear") { model.clearStagedArchives() }
                        Button("Start Extraction") { model.extractStaged() }
                            .stagingButtonStyle(prominent: true)
                    }
                }
            }

            if !model.stagedItems.isEmpty {
                Section {
                    ForEach(model.stagedItems, id: \.self) { url in
                        StagedItemRow(url: url) { model.unstage(url) }
                    }
                } header: {
                    SectionHeader("To Compress", symbol: "archivebox") {
                        Text("^[\(model.stagedItems.count) item](inflect: true)")
                    } actions: {
                        Button("Clear") { model.clearStaged() }
                        Button("Create Archive…") { model.compressStaged() }
                            .stagingButtonStyle(prominent: true)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }

            if !model.queue.jobs.isEmpty {
                Section {
                    // Rows tagged by job id, not URL: the queue is not
                    // selectable, only what is gathered is.
                    ForEach(model.queue.jobs) { job in
                        JobRow(job: job)
                            .contextMenu { jobMenu(job) }
                    }
                } header: {
                    SectionHeader("Activity", symbol: "clock") {
                        EmptyView()
                    } actions: {
                        Button("Clear Finished") { model.queue.clearFinished() }
                            .disabled(!model.queue.hasFinishedJobs)
                    }
                }
            }
        }
        .listStyle(.inset)
        .onDeleteCommand { remove(selection) }
        .onChange(of: model.stagedArchives + model.stagedItems) { _, urls in
            selection.formIntersection(urls)
        }
    }

    @ViewBuilder
    private func jobMenu(_ job: Job) -> some View {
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

    private func remove(_ urls: Set<URL>) {
        for url in urls {
            if model.stagedArchives.contains(url) { model.unstageArchive(url) }
            if model.stagedItems.contains(url) { model.unstage(url) }
        }
        selection.subtract(urls)
    }
}

private struct SectionHeader<Detail: View, Actions: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    @ViewBuilder let detail: Detail
    @ViewBuilder let actions: Actions

    init(_ title: LocalizedStringKey, symbol: String,
         @ViewBuilder detail: () -> Detail, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.symbol = symbol
        self.detail = detail()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(.primary)
            detail
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            actions
                .buttonStyle(.borderless)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.vertical, 4)
    }
}

private struct StagedItemRow: View {
    let url: URL
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 20, height: 20)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Remove", systemImage: "xmark.circle.fill", action: remove)
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .help(url.path(percentEncoded: false))
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Button("Remove", action: remove)
        }
    }
}

private extension View {
    /// Liquid Glass where there is any; before macOS 26, the bordered style
    /// the same bar would have had there.
    @ViewBuilder
    func stagingButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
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
    return ContentView()
        .environment(model)
        .frame(width: 720, height: 520)
}
#endif
