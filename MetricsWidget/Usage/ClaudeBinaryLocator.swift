import Foundation

enum ClaudeBinaryLocator {
    static func locate(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        let candidates = [
            home.appendingPathComponent(".local/bin/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ] + bundledCandidates(home: home, fileManager: fileManager)
        return candidates
            .first { fileManager.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func bundledCandidates(home: URL, fileManager: FileManager) -> [String] {
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
        let versions = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        return versions
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .flatMap { version -> [String] in
                let directory = root.appendingPathComponent(version)
                let builds = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
                return builds.sorted().map {
                    directory.appendingPathComponent($0).appendingPathComponent("claude.app/Contents/MacOS/claude").path
                }
            }
    }
}
