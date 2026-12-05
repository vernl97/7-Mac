//
//  FinderMenu.swift
//  7-MacFinder
//
//  The 7-Mac submenu in the Finder's contextual menu.
//
//  This extension does no work of its own: it decides which items make sense
//  for the selection, and hands the choice to the app. The engine stays in the
//  app, where the queue, the password sheet and the folder grants already are.
//

import AppKit
import FinderSync
import OSLog

final class FinderMenu: FIFinderSync {
    /// The bundle that carries this extension: `7zzUI.app/Contents/PlugIns/…`.
    private let appURL = Bundle.main.bundleURL
        .deletingLastPathComponent()   // PlugIns
        .deletingLastPathComponent()   // Contents
        .deletingLastPathComponent()   // 7zzUI.app

    override init() {
        super.init()
        // The whole file system, so the menu is there wherever the Finder is.
        // "/" alone stops at the boot volume; other disks are added as they
        // come and go.
        updateDirectories()
        FinderMenuHeartbeat.beat(always: true)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.updateDirectories()
            }
        }
    }

    private func updateDirectories() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                             options: [.skipHiddenVolumes]) ?? []
        FIFinderSyncController.default().directoryURLs = Set(volumes + [URL(filePath: "/")])
    }

    // MARK: - Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let items = FIFinderSyncController.default().selectedItemURLs(), !items.isEmpty
        else { return nil }
        FinderMenuHeartbeat.beat()

        let submenu = NSMenu(title: "7zzUI")
        if items.allSatisfy(Self.looksLikeArchive) {
            submenu.addItem(item(String(localized: "Extract"), #selector(extract)))
            submenu.addItem(item(String(localized: "Open Without Extracting"), #selector(browse)))
            submenu.addItem(item(String(localized: "Test Archive"), #selector(test)))
            submenu.addItem(.separator())
        }
        submenu.addItem(item(String(localized: "Compress…"), #selector(compress)))
        submenu.addItem(item(String(localized: "Checksums…"), #selector(checksums)))

        let root = NSMenuItem(title: "7zzUI", action: nil, keyEquivalent: "")
        root.image = symbolImage("archivebox")
        root.submenu = submenu
        let menu = NSMenu(title: "")
        menu.addItem(root)
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// FinderSync serializes menu item images as TIFF over XPC without preserving
    /// `isTemplate`, so a plain template SF Symbol rasterizes black even in Dark Mode.
    /// Applying a `.labelColor` palette resolves it for the current appearance first.
    private func symbolImage(_ name: String) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [.labelColor])
        return image.withSymbolConfiguration(config) ?? image
    }

    @objc private func extract(_ sender: NSMenuItem) { send(.extract) }
    @objc private func browse(_ sender: NSMenuItem) { send(.browse) }
    @objc private func test(_ sender: NSMenuItem) { send(.test) }
    @objc private func compress(_ sender: NSMenuItem) { send(.compress) }
    @objc private func checksums(_ sender: NSMenuItem) { send(.checksums) }

    // MARK: - Handing over

    private let log = Logger(subsystem: "com.lahloh.7zzUI", category: "finder")

    private func send(_ action: FinderAction) {
        guard let items = FIFinderSyncController.default().selectedItemURLs(), !items.isEmpty
        else { return }
        let request: URL
        do {
            request = try FinderHandoff.post(action, for: items)
        } catch {
            log.error("could not leave the request for the app: \(error.localizedDescription, privacy: .public)")
            return
        }
        // Not the files themselves: this process cannot read them, and Launch
        // Services will not pass on what the sender has no access to.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([request], withApplicationAt: appURL,
                                configuration: configuration) { [log] _, error in
            if let error {
                log.error("could not open 7zzUI: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The same rule the app applies to a drop, by extension only: the menu is
    /// built while the Finder waits, so nothing here may touch the file.
    static func looksLikeArchive(_ url: URL) -> Bool {
        !url.hasDirectoryPath && ArchiveExtensions.matches(url.lastPathComponent)
    }
}
