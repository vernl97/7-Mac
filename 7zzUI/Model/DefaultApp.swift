//
//  DefaultApp.swift
//  7zzUI
//
//  Whether double-clicking an archive in the Finder opens 7zzUI, and making
//  it so. Asked once on the first launch, and again from Settings › Opening.
//

import AppKit
import UniformTypeIdentifiers

/// One row of the "open with" list: a format people double-click, and the
/// Info.plist types that make it up (a `.tgz` is its own type, apart from `.gz`).
struct ArchiveFormatChoice: Identifiable, Sendable {
    /// Format names are proper names and are not translated.
    let name: String
    let typeIdentifiers: [String]

    var id: String { name }
    var contentTypes: [UTType] { typeIdentifiers.compactMap(UTType.init) }
}

@MainActor
enum DefaultArchiveApp {
    /// Only the formats people actually double-click. macOS asks for consent
    /// once per type that another app owns and has no batch API, so handing
    /// over all ~26 declared types meant a wall of dialogs, some for types
    /// nobody opens by hand (Audible books, segmented archives, disc images
    /// that should keep mounting). Everything else stays declared in
    /// Info.plist, so Open With still lists 7zzUI for it.
    static let formats: [ArchiveFormatChoice] = {
        let declared = declaredTypeIdentifiers
        let candidates: [(String, [String])] = [
            ("ZIP", ["public.zip-archive"]),
            ("7-Zip", ["org.7-zip.7-zip-archive"]),
            ("RAR", ["com.rarlab.rar-archive"]),
            ("TAR", ["public.tar-archive"]),
            ("gzip", ["org.gnu.gnu-zip-archive", "org.gnu.gnu-zip-tar-archive"]),
            ("bzip2", ["public.bzip2-archive", "public.tar-bzip2-archive"]),
            ("xz", ["org.tukaani.xz-archive", "org.tukaani.tar-xz-archive"]),
        ]
        // Filtered by what Info.plist declares: setting a default for an
        // undeclared type would hand it to an app that cannot open it.
        return candidates.compactMap { name, identifiers in
            let kept = identifiers.filter(declared.contains)
            return kept.isEmpty ? nil : ArchiveFormatChoice(name: name, typeIdentifiers: kept)
        }
    }()

    /// Every type in the curated list.
    static var contentTypes: [UTType] {
        formats.flatMap(\.contentTypes)
    }

    /// The curated types another app still opens: one system dialog each.
    static var typesToChange: [UTType] {
        contentTypes.filter { !opensWithUs($0) }
    }

    /// True only when 7zzUI opens every curated type.
    static var isDefault: Bool {
        typesToChange.isEmpty
    }

    static func isDefault(_ format: ArchiveFormatChoice) -> Bool {
        format.contentTypes.allSatisfy(opensWithUs)
    }

    /// Name of the app that opens this format now, or nil when none does.
    static func handlerName(for format: ArchiveFormatChoice) -> String? {
        guard let type = format.contentTypes.first(where: { !opensWithUs($0) }) ?? format.contentTypes.first,
              let handler = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        return FileManager.default.displayName(atPath: handler.path)
    }

    /// Hands every curated type to 7zzUI. Returns the types the system
    /// refused; empty means it all went through.
    @discardableResult
    static func makeDefault() async -> [UTType] {
        await makeDefault(types: contentTypes)
    }

    @discardableResult
    static func makeDefault(_ format: ArchiveFormatChoice) async -> [UTType] {
        await makeDefault(types: format.contentTypes)
    }

    /// Types we already open are skipped, so they never prompt.
    private static func makeDefault(types: [UTType]) async -> [UTType] {
        let app = Bundle.main.bundleURL
        var refused: [UTType] = []
        for type in types where !opensWithUs(type) {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
            } catch {
                refused.append(type)
            }
        }
        return refused
    }

    private static var declaredTypeIdentifiers: Set<String> {
        let documentTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes")
            as? [[String: Any]] ?? []
        return Set(documentTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
    }

    private static func opensWithUs(_ type: UTType) -> Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
        return Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }
}
