
import Foundation

enum TweakPackageInventory {
    enum Kind: Sendable { case dylib, framework, bundle }

    struct Item: Sendable {
        let url: URL
        let relativePath: String
        let kind: Kind
        let size: Int64
        let installName: String?
        var isInjected: Bool
        var name: String { url.lastPathComponent }
    }

    static func isMachO(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }
        let b = [UInt8](data)
        return (b[0] == 0xca && b[1] == 0xfe && b[2] == 0xba && b[3] == 0xbe)
            || (b[0] == 0xbe && b[1] == 0xba && b[2] == 0xfe && b[3] == 0xca)
            || (b[0] == 0xcf && b[1] == 0xfa && b[2] == 0xed && b[3] == 0xfe)
            || (b[0] == 0xfe && b[1] == 0xed && b[2] == 0xfa && b[3] == 0xcf)
            || (b[0] == 0xce && b[1] == 0xfa && b[2] == 0xed && b[3] == 0xfe)
            || (b[0] == 0xfe && b[1] == 0xed && b[2] == 0xfa && b[3] == 0xce)
    }

    static func machOFiles(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let fileURL as URL in enumerator {
            let isRegular = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            if isRegular && isMachO(fileURL) { result.append(fileURL) }
        }
        return result.sorted { $0.path < $1.path }
    }

    static func scan(root: URL) -> [Item] {
        let fm = FileManager.default
        var injectedNames = Set<String>()
        var injectedBases = Set<String>()

        let infoPath = root.appendingPathComponent("Info.plist")
        if let info = NSDictionary(contentsOf: infoPath),
           let execName = info["CFBundleExecutable"] as? String {
            let execURL = root.appendingPathComponent(execName)
            for path in LCLoadCommandPaths(execURL.path) ?? [] {
                injectedNames.insert((path as NSString).lastPathComponent)
                for component in path.split(separator: "/") where component.hasSuffix(".framework") {
                    injectedNames.insert(String(component))
                    injectedBases.insert(String(component.dropLast(10)))
                }
                injectedBases.insert(String((path as NSString).lastPathComponent).split(separator: ".").first.map(String.init) ?? "")
            }
        }

        var items: [Item] = []
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return items }
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let name = fileURL.lastPathComponent
            let rel: String = {
                let p = fileURL.path
                if p.hasPrefix(root.path) { return String(p.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                return name
            }()
            let size = Int64(values?.fileSize ?? 0)

            if isDir && (name.hasSuffix(".framework") || name.hasSuffix(".bundle")) {
                let kind: Kind = name.hasSuffix(".framework") ? .framework : .bundle
                var installName: String? = nil
                if kind == .framework {
                    let exec = String(name.dropLast(10))
                    installName = LCInstallName(fileURL.appendingPathComponent(exec).path)
                } else if let info = NSDictionary(contentsOf: fileURL.appendingPathComponent("Info.plist")),
                          let exec = info["CFBundleExecutable"] as? String {
                    installName = LCInstallName(fileURL.appendingPathComponent(exec).path)
                }
                let base = String(name.dropLast(name.hasSuffix(".framework") ? 10 : 7))
                let injected = injectedNames.contains(name) || injectedNames.contains(base) || injectedBases.contains(base)
                items.append(Item(url: fileURL, relativePath: rel, kind: kind, size: size, installName: installName, isInjected: injected))
                enumerator.skipDescendants()
                continue
            }

            if !isDir && name.hasSuffix(".dylib") {
                let base = String(name.dropLast(6))
                let injected = injectedNames.contains(name) || injectedBases.contains(base)
                items.append(Item(url: fileURL, relativePath: rel, kind: .dylib, size: size,
                                  installName: LCInstallName(fileURL.path), isInjected: injected))
            }
        }
        return items.sorted { $0.relativePath < $1.relativePath }
    }
}
