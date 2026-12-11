import Foundation

/// Minimal .deb importer for LiveContainer tweaks.
/// Reuses extract() (libarchive) and LCReplaceDylibPath / LCPatchAddRPath.
enum TweakDebImporter {
    struct Control {
        var package: String?
        var version: String?
        var architecture: String?
        var depends: [String] = []
        var description: String?
    }

    struct Result {
        let control: Control
        let binaries: [URL]
    }

    static func parseControl(_ text: String) -> Control {
        var c = Control()
        var lines = text.split(whereSeparator: { $0.isNewline }).map(String.init)
        // Continuation lines (fields starting with a space) belong to previous field.
        var merged: [String] = []
        for line in lines {
            if line.hasPrefix(" ") || line.hasPrefix("\t"), let last = merged.last {
                merged[ merged.count - 1 ] = last + " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                merged.append(line)
            }
        }
        lines = merged
        for line in lines {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "package": c.package = value
            case "version": c.version = value
            case "architecture": c.architecture = value
            case "depends":
                c.depends = value.split(separator: ",").map {
                    $0.split(separator: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
                }.filter { !$0.isEmpty }
            case "description": c.description = value
            default: break
            }
        }
        return c
    }

    /// Extract a .deb into a temporary directory, parse control and collect Mach-O tweaks.
    static func inspect(_ debURL: URL, progress: Progress? = nil) throws -> (temp: URL, result: Result) {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("lc-deb-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let p = progress ?? Progress()
        guard extract(debURL.path, temp.path, p) == 0 else {
            throw NSError(domain: "TweakDebImporter", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to extract .deb"])
        }

        // Locate control.tar.* and data.tar.* among extracted members.
        let all = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
        func find(_ prefix: String) -> URL? {
            all.first { $0.lastPathComponent.hasPrefix(prefix) }
        }
        guard let controlTar = find("control.tar") else {
            throw NSError(domain: "TweakDebImporter", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "control.tar not found"])
        }
        guard let dataTar = find("data.tar") else {
            throw NSError(domain: "TweakDebImporter", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "data.tar not found"])
        }

        let controlDir = temp.appendingPathComponent("_control")
        let dataDir = temp.appendingPathComponent("_data")
        try fm.createDirectory(at: controlDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        guard extract(controlTar.path, controlDir.path, Progress()) == 0 else {
            throw NSError(domain: "TweakDebImporter", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to extract control.tar"])
        }
        guard extract(dataTar.path, dataDir.path, Progress()) == 0 else {
            throw NSError(domain: "TweakDebImporter", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to extract data.tar"])
        }

        // Find ./control or DEBIAN/control.
        let candidates = [controlDir.appendingPathComponent("control"),
                          controlDir.appendingPathComponent("DEBIAN/control")]
        guard let controlURL = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            throw NSError(domain: "TweakDebImporter", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "control file not found"])
        }
        let control = parseControl(try String(contentsOf: controlURL, encoding: .utf8))

        // Collect dylibs and framework executables.
        var binaries: [URL] = []
        if let enumerator = fm.enumerator(at: dataDir, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                if name.hasSuffix(".dylib") {
                    binaries.append(fileURL)
                } else if name.hasSuffix(".framework") {
                    let exec = name.dropLast(".framework".count)
                    let exeURL = fileURL.appendingPathComponent(String(exec))
                    if fm.fileExists(atPath: exeURL.path) { binaries.append(exeURL) }
                }
            }
        }

        return (temp, Result(control: control, binaries: binaries))
    }

    /// Clean up a temporary extraction directory.
    static func cleanup(_ temp: URL) {
        try? FileManager.default.removeItem(at: temp)
    }
}
