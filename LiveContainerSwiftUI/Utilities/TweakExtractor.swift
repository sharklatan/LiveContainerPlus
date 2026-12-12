import UIKit

struct TweakExtractorPrepared: Sendable {
    let stage: URL
    let itemNames: [String]
    let unsigned: [String]
}

@MainActor
enum TweakExtractor {
    private enum Choice { case replace, createNew, cancel }

    private static let denylist: Set<String> = [
        "CydiaSubstrate.framework", "SideStoreApp.framework", "SideStoreSupport.framework",
        "LiveContainerShared.framework", "LiveContainerSwiftUI.framework",
        "TweakLoader.dylib", "TestJITLess.dylib", "CydiaSubstrate"
    ]

    static func extract(appInfo: LCAppInfo, isShared: Bool) async {
        guard let bundlePath = appInfo.bundlePath(), !bundlePath.isEmpty else { return }
        let bundleURL = URL(fileURLWithPath: bundlePath)
        let bundleID = appInfo.bundleIdentifier() ?? bundleURL.lastPathComponent
        let existing = appInfo.tweakFolder

        let items = await Task.detached(priority: .userInitiated) {
            TweakPackageInventory.scan(root: bundleURL)
        }.value
        let selected = Self.selectedItems(items)
        guard !selected.isEmpty else {
            await presentAlert(title: "Sin tweaks detectados",
                               message: "No se encontraron dylibs inyectados separables en esta app.")
            return
        }

        let base = isShared ? LCPath.lcGroupTweakPath : LCPath.tweakPath
        let preferred = Self.sanitized((existing?.isEmpty == false) ? existing! : bundleID)
        var folder = preferred
        let names = selected.map(\.name).joined(separator: ", ")
        var mode: Choice = .createNew

        if FileManager.default.fileExists(atPath: base.appendingPathComponent(folder).path) {
            mode = await promptConflict(names: names, folder: folder)
            if mode == .cancel { return }
            if mode == .createNew { folder = Self.uniqueFolder(base: base, preferred: preferred) }
        } else {
            let ok = await promptConfirm(names: names, folder: folder)
            if !ok { return }
        }

        let dest = base.appendingPathComponent(folder)
        do {
            let prepared = try await Task.detached(priority: .userInitiated) {
                try await Self.prepareStage(items: selected, sourceBundleID: bundleID,
                                            sourcePath: bundlePath, base: base, folder: folder)
            }.value
            try await Task.detached(priority: .userInitiated) {
                try Self.commitStage(stage: prepared.stage, dest: dest, replace: mode == .replace)
            }.value

            appInfo.tweakFolder = folder
            // A pre-tweaked source app carries dontInjectTweakLoader=YES (its
            // header had no room for the loader). Once tweaks live in the
            // folder they must load through TweakLoader, so clear both flags.
            appInfo.dontInjectTweakLoader = false
            appInfo.dontLoadTweakLoader = false
            if !DataManager.shared.model.tweakFolderNames.contains(folder) {
                DataManager.shared.model.tweakFolderNames.append(folder)
            }

            var message = "Carpeta: \(folder)\nElementos: \(prepared.itemNames.joined(separator: ", "))"
            if !prepared.unsigned.isEmpty {
                message += "\n\nSin firmar (configura tu certificado y pulsa Sign):\n" + prepared.unsigned.joined(separator: ", ")
            }
            await presentAlert(title: "Tweaks extraídos", message: message)
        } catch {
            await presentAlert(title: "Error", message: error.localizedDescription)
        }
    }

    nonisolated static func selectedItems(_ items: [TweakPackageInventory.Item]) -> [TweakPackageInventory.Item] {
        items.filter { item in
            if denylist.contains(item.name) { return false }
            if item.isInjected { return true }
            if item.kind == .bundle {
                let base = String(item.name.dropLast(7))
                return items.contains { $0.isInjected && ($0.name == base + ".dylib" || $0.name == base) }
            }
            return false
        }
    }

    nonisolated static func prepareStage(items: [TweakPackageInventory.Item], sourceBundleID: String,
                                         sourcePath: String, base: URL, folder: String) async throws -> TweakExtractorPrepared {
        let fm = FileManager.default
        let stage = base.appendingPathComponent(".\(folder).extracting-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        do {
            for item in items {
                let destItem = stage.appendingPathComponent(item.url.lastPathComponent)
                if fm.fileExists(atPath: destItem.path) { try fm.removeItem(at: destItem) }
                try fm.copyItem(at: item.url, to: destItem)
                if item.kind == .dylib {
                    let filter = item.url.deletingPathExtension().appendingPathExtension("plist")
                    let fd = stage.appendingPathComponent(filter.lastPathComponent)
                    if fm.fileExists(atPath: filter.path), !fm.fileExists(atPath: fd.path) {
                        try fm.copyItem(at: filter, to: fd)
                    }
                }
            }
            TweakMachOPatcher.ensureSharedSubstrate(in: base)
            TweakMachOPatcher.patchPackage(at: stage, tweaksRoot: base)
            try await LCUtils.signTweaks(tweakFolderUrl: stage, force: true)
            let unsigned = TweakPackageInventory.machOFiles(in: stage)
                .filter { !checkCodeSignature($0.path) }
                .map(\.lastPathComponent)
            let manifest: [String: Any] = [
                "SourceBundleID": sourceBundleID,
                "SourcePath": sourcePath,
                "Folder": folder,
                "ExtractedAt": Date(),
                "Items": items.map { [
                    "Name": $0.name,
                    "Kind": String(describing: $0.kind),
                    "RelativePath": $0.relativePath,
                    "InstallName": $0.installName ?? "",
                    "Injected": $0.isInjected
                ] }
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
            try data.write(to: stage.appendingPathComponent(".lc-tweak-manifest.plist"))
            return TweakExtractorPrepared(stage: stage, itemNames: items.map(\.name), unsigned: unsigned)
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    nonisolated static func commitStage(stage: URL, dest: URL, replace: Bool) throws {
        let fm = FileManager.default
        if replace && fm.fileExists(atPath: dest.path) {
            let backup = dest.deletingLastPathComponent()
                .appendingPathComponent(dest.lastPathComponent + ".backup-" + UUID().uuidString)
            try fm.moveItem(at: dest, to: backup)
            do {
                try fm.moveItem(at: stage, to: dest)
                try? fm.removeItem(at: backup)
            } catch {
                try? fm.moveItem(at: backup, to: dest)
                throw error
            }
        } else {
            try fm.moveItem(at: stage, to: dest)
        }
    }

    nonisolated static func sanitized(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "tweaks" : cleaned
    }

    nonisolated static func uniqueFolder(base: URL, preferred: String) -> String {
        let fm = FileManager.default
        var candidate = preferred
        var n = 2
        while fm.fileExists(atPath: base.appendingPathComponent(candidate).path) {
            candidate = "\(preferred)-\(n)"
            n += 1
        }
        return candidate
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first(where: { $0.keyWindow != nil })?.keyWindow
            ?? scenes.flatMap { $0.windows }.first
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    @MainActor
    private static func presentAlert(title: String, message: String) async {
        await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(); return }
            let ac = UIAlertController(title: title, message: message, preferredStyle: .alert)
            ac.addAction(UIAlertAction(title: "OK", style: .default) { _ in cont.resume() })
            vc.present(ac, animated: true)
        }
    }

    @MainActor
    private static func promptConfirm(names: String, folder: String) async -> Bool {
        await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(returning: false); return }
            let ac = UIAlertController(title: "Extraer tweaks",
                                       message: "Se creará la carpeta \(folder) con:\n\(names)",
                                       preferredStyle: .alert)
            ac.addAction(UIAlertAction(title: "Extraer", style: .default) { _ in cont.resume(returning: true) })
            ac.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in cont.resume(returning: false) })
            vc.present(ac, animated: true)
        }
    }

    @MainActor
    private static func promptConflict(names: String, folder: String) async -> Choice {
        await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(returning: .cancel); return }
            let ac = UIAlertController(title: "La carpeta ya existe",
                                       message: "La carpeta \(folder) ya existe.\n\(names)\n\n¿Reemplazarla (con respaldo) o crear una nueva?",
                                       preferredStyle: .alert)
            ac.addAction(UIAlertAction(title: "Reemplazar", style: .destructive) { _ in cont.resume(returning: .replace) })
            ac.addAction(UIAlertAction(title: "Crear nueva carpeta", style: .default) { _ in cont.resume(returning: .createNew) })
            ac.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in cont.resume(returning: .cancel) })
            vc.present(ac, animated: true)
        }
    }
}
