import UIKit

struct TweakExtractorPrepared: Sendable {
    let stage: URL
    let itemNames: [String]
    let unsigned: [String]
}

@MainActor
enum TweakExtractor {
    private enum Choice { case replace, createNew, append, cancel }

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
        let suggested = Self.sanitized(bundleID)
        let names = selected.map(\.name).joined(separator: ", ")
        let folders = TweakFolderManager.existingFolders(in: base)
        guard let destination = await promptDestination(names: names, suggested: suggested, folders: folders) else { return }

        var folder: String? = nil
        var mode: Choice = .createNew
        let dest: URL
        switch destination {
        case .newFolder(let name):
            folder = name
            dest = base.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dest.path) {
                mode = await promptConflict(names: names, folder: name)
                if mode == .cancel { return }
                if mode == .createNew {
                    folder = TweakFolderManager.uniqueFolder(base: base, preferred: name)
                }
            }
        case .existingFolder(let name):
            folder = name
            dest = base.appendingPathComponent(name)
            mode = .append
        case .global:
            dest = base
            mode = .append
        }
        let folderName = folder ?? suggested
        do {
            let prepared = try await Task.detached(priority: .userInitiated) {
                try await Self.prepareStage(items: selected, sourceBundleID: bundleID,
                                            sourcePath: bundlePath, base: base, folder: folderName)
            }.value
            try await Task.detached(priority: .userInitiated) {
                try Self.commitStage(stage: prepared.stage, dest: dest, mode: mode)
            }.value

            if let folder {
                appInfo.tweakFolder = folder
                if !DataManager.shared.model.tweakFolderNames.contains(folder) {
                    DataManager.shared.model.tweakFolderNames.append(folder)
                }
            }
            // A pre-tweaked source app carries dontInjectTweakLoader=YES (its
            // header had no room for the loader). Once tweaks live in the
            // folder they must load through TweakLoader, so clear both flags.
            appInfo.dontInjectTweakLoader = false
            appInfo.dontLoadTweakLoader = false

            var message = "Carpeta: \(folder ?? "Global")\nElementos: \(prepared.itemNames.joined(separator: ", "))"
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

    private nonisolated static func commitStage(stage: URL, dest: URL, mode: Choice) throws {
        let fm = FileManager.default
        switch mode {
        case .replace:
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
        case .append:
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let backupDir = dest.appendingPathComponent(".backup-" + UUID().uuidString)
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            var moved: [(item: URL, target: URL, backup: URL?)] = []
            do {
                let stageItems = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
                for item in stageItems where item.lastPathComponent != ".lc-tweak-manifest.plist" {
                    let target = dest.appendingPathComponent(item.lastPathComponent)
                    var backup: URL? = nil
                    if fm.fileExists(atPath: target.path) {
                        let b = backupDir.appendingPathComponent(item.lastPathComponent)
                        try fm.moveItem(at: target, to: b)
                        backup = b
                    }
                    try fm.moveItem(at: item, to: target)
                    moved.append((item: item, target: target, backup: backup))
                }
                // Merge manifests (keep both sources/items).
                let stageManifest = stage.appendingPathComponent(".lc-tweak-manifest.plist")
                let destManifest = dest.appendingPathComponent(".lc-tweak-manifest.plist")
                if let newDict = NSMutableDictionary(contentsOf: stageManifest) {
                    if let oldDict = NSMutableDictionary(contentsOf: destManifest) {
                        var items = (oldDict["Items"] as? [Any]) ?? []
                        items += (newDict["Items"] as? [Any]) ?? []
                        oldDict["Items"] = items
                        var sources = (oldDict["AdditionalSourceBundleIDs"] as? [String]) ?? []
                        if let src = newDict["SourceBundleID"] as? String, src != (oldDict["SourceBundleID"] as? String), !sources.contains(src) {
                            sources.append(src)
                        }
                        oldDict["AdditionalSourceBundleIDs"] = sources
                        oldDict.write(to: destManifest, atomically: false)
                    } else {
                        try fm.moveItem(at: stageManifest, to: destManifest)
                    }
                }
                try? fm.removeItem(at: backupDir)
            } catch {
                for entry in moved.reversed() {
                    try? fm.removeItem(at: entry.target)
                    if let backup = entry.backup { try? fm.moveItem(at: backup, to: entry.target) }
                }
                try? fm.removeItem(at: backupDir)
                throw error
            }
        case .createNew, .cancel:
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

    private enum DestStep { case newFolder, existing, global, cancel }

    @MainActor
    private static func promptDestination(names: String, suggested: String,
                                          folders: [TweakFolderManager.FolderInfo]) async -> TweakFolderDestination? {
        let step: DestStep = await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(returning: .cancel); return }
            let ac = UIAlertController(title: "Destino de los tweaks",
                                       message: "\(names)\n\n¿Crear una carpeta nueva, añadirlos a una carpeta existente o usar la global?",
                                       preferredStyle: .actionSheet)
            ac.addAction(UIAlertAction(title: "Crear carpeta nueva", style: .default) { _ in cont.resume(returning: .newFolder) })
            if !folders.isEmpty {
                ac.addAction(UIAlertAction(title: "Añadir a carpeta existente", style: .default) { _ in cont.resume(returning: .existing) })
            }
            ac.addAction(UIAlertAction(title: "Carpeta global de Tweaks", style: .default) { _ in cont.resume(returning: .global) })
            ac.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in cont.resume(returning: .cancel) })
            vc.present(ac, animated: true)
        }
        switch step {
        case .cancel:
            return nil
        case .global:
            return .global
        case .existing:
            return await promptExistingFolder(folders: folders)
        case .newFolder:
            return await promptNewFolderName(suggested: suggested)
        }
    }

    @MainActor
    private static func promptNewFolderName(suggested: String) async -> TweakFolderDestination? {
        await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(returning: nil); return }
            let ac = UIAlertController(title: "Nueva carpeta", message: "Nombre de la carpeta de tweaks", preferredStyle: .alert)
            ac.addTextField { field in
                field.text = suggested
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            ac.addAction(UIAlertAction(title: "Crear", style: .default) { _ in
                let raw = ac.textFields?.first?.text ?? ""
                let name = TweakFolderManager.sanitized(raw.isEmpty ? suggested : raw)
                cont.resume(returning: .newFolder(name))
            })
            ac.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in cont.resume(returning: nil) })
            vc.present(ac, animated: true)
        }
    }

    @MainActor
    private static func promptExistingFolder(folders: [TweakFolderManager.FolderInfo]) async -> TweakFolderDestination? {
        await withCheckedContinuation { cont in
            guard let vc = topViewController() else { cont.resume(returning: nil); return }
            let ac = UIAlertController(title: "Carpeta existente",
                                       message: "Los tweaks se añadirán/combinarán en la carpeta elegida.",
                                       preferredStyle: .actionSheet)
            for folder in folders {
                ac.addAction(UIAlertAction(title: "\(folder.name) — \(folder.displaySubtitle)", style: .default) { _ in
                    cont.resume(returning: .existingFolder(folder.name))
                })
            }
            ac.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in cont.resume(returning: nil) })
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
