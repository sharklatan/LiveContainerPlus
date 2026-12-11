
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

    static func patch(_ url: URL, providers: [Provider] = []) {
        LCParseMachO((url.path as NSString).utf8String, false) { path, header, _, _ in
            LCPatchAddRPath(path, header)
        }
        LCAddMachORPath(url.path, "@loader_path/..")
        LCReplaceDylibPath(url.path,
                           "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
                           sharedSubstratePath)
        LCReplaceDylibPath(url.path,
                           "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
                           sharedSubstratePath)
        for provider in providers where provider.old != provider.new {
            LCReplaceDylibPath(url.path, provider.old, provider.new)
        }
    }

    static func patchPackage(at root: URL) {
        let files = TweakPackageInventory.machOFiles(in: root)
        var providers: [Provider] = []
        for file in files {
            if let old = LCInstallName(file.path), !old.isEmpty {
                providers.append(Provider(old: old, new: newInstallName(for: file)))
            }
        }
        for file in files {
            patch(file, providers: providers)
        }
    }
}
