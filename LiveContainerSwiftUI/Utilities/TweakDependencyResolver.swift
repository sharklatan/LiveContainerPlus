import Foundation

/// Minimal dpkg-style dependency resolver for tweak .deb packages.
/// Reuses TweakDebImporter.parseControl (same Debian control format) and
/// libarchive through extract() for Packages.gz. No external dependencies.
enum TweakDependencyResolver {

    struct PackageInfo {
        var package: String
        var version: String
        var filename: String?
        var depends: [String]
    }

    static func parsePackages(_ text: String) -> [String: PackageInfo] {
        var result: [String: PackageInfo] = [:]
        let blocks = text.split(whereSeparator: { $0.isNewline })
            .map(String.init)
            .joined(separator: "\n")
            .components(separatedBy: "\n\n")

        for block in blocks {
            let control = TweakDebImporter.parseControl(block)
            guard let name = control.package, !name.isEmpty else { continue }

            // Filename is a control field too; parse it directly here.
            var filename: String?
            for line in block.split(whereSeparator: { $0.isNewline }).map(String.init) {
                guard let idx = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
                if key == "filename" {
                    filename = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                }
            }

            result[name] = PackageInfo(
                package: name,
                version: control.version ?? "0",
                filename: filename,
                depends: control.depends
            )
        }
        return result
    }

    /// Download and parse Packages or Packages.gz from a repository URL.
    static func loadRepository(_ baseURL: URL) async throws -> [String: PackageInfo] {
        let fm = FileManager.default
        let candidates = ["Packages.gz", "Packages", "Packages.bz2", "Packages.xz"]

        for name in candidates {
            guard let url = URL(string: name, relativeTo: baseURL)?.absoluteURL else { continue }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    continue
                }

                let tempDir = fm.temporaryDirectory.appendingPathComponent("lc-repo-" + UUID().uuidString)
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tempDir) }

                let rawFile = tempDir.appendingPathComponent(name)
                try data.write(to: rawFile)
                let outDir = tempDir.appendingPathComponent("out")
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                guard extract(rawFile.path, outDir.path, Progress()) == 0 else { continue }

                let extracted = outDir.appendingPathComponent("Packages")
                let text = try String(contentsOf: fm.fileExists(atPath: extracted.path) ? extracted : rawFile,
                                      encoding: .utf8)
                let packages = parsePackages(text)
                if !packages.isEmpty { return packages }
            } catch {
                continue
            }
        }
        throw NSError(domain: "TweakDependencyResolver", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "No usable Packages index at \(baseURL.absoluteString)"])
    }

    /// Human-readable dependency status for the UI.
    static func describe(_ depends: [String], in packages: [String: PackageInfo]) -> String {
        depends.map { dep in
            let name = dep.components(separatedBy: CharacterSet(charactersIn: " (<= >=|")).first ?? dep
            if packages[name] != nil { return "\(name): available" }
            return "\(name): not found"
        }.joined(separator: "\n")
    }

    /// Download the .deb for a dependency from a repository.
    static func download(_ info: PackageInfo, from repo: URL) async throws -> URL {
        guard let filename = info.filename else {
            throw NSError(domain: "TweakDependencyResolver", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "No filename for \(info.package)"])
        }
        guard let url = URL(string: filename, relativeTo: repo)?.absoluteURL else {
            throw NSError(domain: "TweakDependencyResolver", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid filename for \(info.package)"])
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "TweakDependencyResolver", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) for \(info.package)"])
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(info.package).deb")
        try data.write(to: dest)
        return dest
    }
}
