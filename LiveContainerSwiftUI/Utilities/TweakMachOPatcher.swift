import Foundation

enum TweakMachOPatcher {
    struct Provider: Sendable {
        let old: String
        let new: String
    }

    static let sharedSubstratePath = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"

    static func newInstallName(for file: URL) -> String {
        if let fw = file.pathComponents.first(where: { $0.hasSuffix(".framework") }) {
            return "@rpath/\(fw)/\(file.lastPathComponent)"
        }
        return "@rpath/\(file.lastPathComponent)"
    }

    /// Relative reference from the binary's directory up to the Tweaks root,
    /// where the single shared CydiaSubstrate.framework copy lives.
    static func substrateReference(for file: URL, tweaksRoot: URL) -> String {
        let dir = file.deletingLastPathComponent().path
        let rootPath = tweaksRoot.path
        var depth = 0
        if dir.hasPrefix(rootPath) {
            let rest = String(dir.dropFirst(rootPath.count))
            depth = rest.split(separator: "/").count
        }
        return "@loader_path/" + String(repeating: "../", count: depth) + "CydiaSubstrate.framework/CydiaSubstrate"
    }

    static func ensureSharedSubstrate(in tweaksRoot: URL) {
        let fm = FileManager.default
        let dest = tweaksRoot.appendingPathComponent("CydiaSubstrate.framework")
        if fm.fileExists(atPath: dest.path) { return }
        let src = URL(fileURLWithPath: Bundle.main.bundlePath)
            .appendingPathComponent("Frameworks/CydiaSubstrate.framework")
        if fm.fileExists(atPath: src.path) {
            try? fm.copyItem(at: src, to: dest)
        }
    }

    static func rpathNeeded(for file: URL, tweaksRoot: URL) -> String {
        let dir = file.deletingLastPathComponent().path
        let rootPath = tweaksRoot.path
        var depth = 0
        if dir.hasPrefix(rootPath) {
            let rest = String(dir.dropFirst(rootPath.count))
            depth = rest.split(separator: "/").count
        }
        return "@loader_path" + String(repeating: "/..", count: depth)
    }

    static func patch(_ url: URL, tweaksRoot: URL, providers: [Provider] = []) {
        let ref = substrateReference(for: url, tweaksRoot: tweaksRoot)
        // In-place rewrites only. Appending new load commands after
        // LC_CODE_SIGNATURE gets dropped by the signer, so: overwrite the
        // first existing RPATH in place to point at the Tweaks root (where
        // the single shared CydiaSubstrate.framework copy lives) and rewrite
        // load commands only when the new path fits the existing buffer.
        let neededRPath = rpathNeeded(for: url, tweaksRoot: tweaksRoot)
        if LCReplaceFirstRPath(url.path, neededRPath) != 0 {
            LCAddMachORPath(url.path, neededRPath)
        }
        LCReplaceDylibPath(url.path,
                           "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", ref)
        LCReplaceDylibPath(url.path,
                           "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", ref)
        LCReplaceDylibPath(url.path,
                           "@executable_path/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", ref)
        LCReplaceDylibPath(url.path,
                           sharedSubstratePath, ref)
        for provider in providers where provider.old != provider.new {
            LCReplaceDylibPath(url.path, provider.old, provider.new)
        }
    }

    static func patchPackage(at root: URL, tweaksRoot: URL) {
        ensureSharedSubstrate(in: tweaksRoot)
        let files = TweakPackageInventory.machOFiles(in: root)
        var providers: [Provider] = []
        for file in files {
            if let old = LCInstallName(file.path), !old.isEmpty {
                providers.append(Provider(old: old, new: newInstallName(for: file)))
            }
        }
        for file in files {
            patch(file, tweaksRoot: tweaksRoot, providers: providers)
        }
    }
}
