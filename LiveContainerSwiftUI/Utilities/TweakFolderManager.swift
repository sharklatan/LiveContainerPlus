import Foundation

enum TweakFolderDestination: Sendable {
    case newFolder(String)
    case existingFolder(String)
    case global
}

enum TweakFolderManager {
    struct FolderInfo: Sendable {
        let name: String
        let path: URL
        let itemCount: Int
        let sourceBundleIDs: [String]

        var displaySubtitle: String {
            let src = sourceBundleIDs.isEmpty ? "sin manifiesto" : sourceBundleIDs.joined(separator: ", ")
            return "\(itemCount) elementos · \(src)"
        }
    }

    static func sanitized(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "tweaks" : cleaned
    }

    static func existingFolders(in base: URL) -> [FolderInfo] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var result: [FolderInfo] = []
        for url in entries {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".disabled") { continue }
            // Shared runtime support, not a user tweak folder.
            if name == "CydiaSubstrate.framework" { continue }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDir { continue }
            let count = (try? fm.contentsOfDirectory(atPath: url.path).count) ?? 0
            result.append(FolderInfo(name: name, path: url, itemCount: count, sourceBundleIDs: manifestSources(at: url)))
        }
        return result.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func manifestSources(at folder: URL) -> [String] {
        let url = folder.appendingPathComponent(".lc-tweak-manifest.plist")
        guard let dict = NSDictionary(contentsOf: url) else { return [] }
        var sources: [String] = []
        if let src = dict["SourceBundleID"] as? String, !src.isEmpty { sources.append(src) }
        if let extra = dict["AdditionalSourceBundleIDs"] as? [String] { sources.append(contentsOf: extra) }
        return sources
    }

    static func uniqueFolder(base: URL, preferred: String) -> String {
        let fm = FileManager.default
        var candidate = preferred
        var n = 2
        while fm.fileExists(atPath: base.appendingPathComponent(candidate).path) {
            candidate = "\(preferred)-\(n)"
            n += 1
        }
        return candidate
    }
}
