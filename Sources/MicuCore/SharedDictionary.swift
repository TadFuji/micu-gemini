// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// Both editions use this layout. Custom file URLs (self-checks, tests) never scan Application Support.
enum SharedDictionary {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    static func directory(in root: URL) -> URL {
        root.appendingPathComponent("micu-shared", isDirectory: true)
    }

    // Lock a stable sibling, not the dictionary inode which is replaced on every atomic save.
    static func withLock<T>(for file: URL, _ body: () throws -> T) throws -> T {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        let lock = directory.appendingPathComponent(".dictionary.lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        try validateIfPresent(file)
        return try body()
    }

    // A user-created link to a legacy dictionary must never become a shared destination.
    static func validateIfPresent(_ file: URL) throws {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        }
    }

    static func write(_ data: Data, to file: URL) throws {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".micu-\(UUID())")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temporary.path, file.path) != 0 {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Run under the same lock as edits. Mark only successfully read sources, after the destination
    /// has been written. Retries deduplicate if interrupted. Deleting a word never re-imports it.
    static func migrate(root: URL, into file: URL, importSource: (Data, String) throws -> Void) throws -> [String] {
        let marker = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).imported-v1.json")
        let fm = FileManager.default
        var completed = Set<String>()
        do {
            try validateIfPresent(marker)
            if fm.fileExists(atPath: marker.path) {
                completed = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: marker))
            }
        } catch {
            // Keep the user's current dictionary available without replaying old imports.
            return ["micu-shared"]
        }
        let before = completed
        var skipped = [String]()
        for name in ["micu-gemini", "micu-2", "micu-local", "micu"] where !completed.contains(name) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            let source = folder.appendingPathComponent(file.lastPathComponent)
            guard fm.fileExists(atPath: source.path) else { continue }
            do {
                // Never follow an unrelated file into the shared vocabulary.
                let attrs = try fm.attributesOfItem(atPath: source.path)
                guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory,
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      ((attrs[.size] as? NSNumber)?.intValue ?? Int.max) <= 16 * 1024 * 1024 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try importSource(Data(contentsOf: source), name)
                completed.insert(name)
            } catch {
                skipped.append(name)
            }
        }
        if before != completed {
            try write(JSONEncoder().encode(completed.sorted()), to: marker)
        }
        return skipped
    }
}
