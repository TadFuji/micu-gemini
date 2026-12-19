// SPDX-License-Identifier: MIT
import Foundation
import Security
import CoreGraphics

/// Counts only. A click or keystroke can move focus even inside the same process.
public struct InputActivity: Equatable, Codable, Sendable {
    private let keyboard, left, right, other: UInt32

    public init() {
        keyboard = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        left = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        right = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        other = CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }
}

/// The only data exchanged with the input method. No clipboard or shared transcript files.
public enum InputRequest: Codable, Sendable, Equatable {
    case prepare(pid: Int32, bundle: String, id: UUID)
    case commit(pid: Int32, bundle: String, id: UUID, text: String, expires: TimeInterval, activity: InputActivity = .init())
}

public enum InputReply: UInt8, Sendable {
    case unavailable, ready, submitted, focusChanged, secure, unconfirmed
}

/// A session can be used exactly once. Changing clients invalidates any outstanding request.
public struct InputSession: Sendable {
    private var pending: (id: UUID, pid: Int32, bundle: String, selection: NSRange?)?
    public init() {}

    public mutating func invalidate() { pending = nil }

    public mutating func handle(_ request: InputRequest, pid: Int32?, bundle: String?,
                                selection: NSRange?, secure: Bool, now: TimeInterval) -> InputReply {
        let previous = pending
        pending = nil
        guard !secure else { return .secure }
        switch request {
        case let .prepare(expectedPID, expectedBundle, id):
            guard expectedPID == pid, expectedBundle == bundle else { return .focusChanged }
            pending = (id, expectedPID, expectedBundle, selection)
            return .ready
        case let .commit(expectedPID, expectedBundle, id, text, expires, _):
            guard let previous, previous.id == id, previous.selection == selection,
                  previous.pid == expectedPID, previous.bundle == expectedBundle,
                  expectedPID == pid, expectedBundle == bundle, !text.isEmpty,
                  now <= expires, expires <= now + 2 else { return .focusChanged }
            return .submitted
        }
    }
}

public enum InputBridge {
    public static let sourceID = "dev.micu.gemini.inputmethod.MicuInput"
    private static let appID = "dev.micu.gemini.app"
    private static let limit = 1_048_576
    private static let queue = DispatchQueue(label: "dev.micu.gemini.input-bridge", qos: .userInitiated)

    private static let team: String? = {
        var code: SecCode?
        var signingCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &signingCode) == errSecSuccess, let signingCode,
              SecCodeCopySigningInformation(signingCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let value = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              value.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return value
    }()

    public static var isSigned: Bool { team != nil }

    private static func requirement(for identifier: String) -> SecRequirement? {
        guard let team else { return nil }
        let rule = #"anchor apple generic and identifier "\#(identifier)" and certificate leaf[subject.OU] = "\#(team)""#
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    public static func validComponent(at url: URL) -> Bool {
        var code: SecStaticCode?
        guard let requirement = requirement(for: sourceID),
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func authenticate(_ socket: Int32, as identifier: String) -> Bool {
        var token = audit_token_t()
        var count = socklen_t(MemoryLayout.size(ofValue: token))
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(socket, &uid, &gid) == 0, uid == getuid(),
              getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &count) == 0,
              count == MemoryLayout.size(ofValue: token) else { return false }
        let audit = Data(bytes: &token, count: Int(count))
        let attributes = [kSecGuestAttributeAudit as String: audit] as CFDictionary
        var peer: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &peer) == errSecSuccess, let peer,
              let requirement = requirement(for: identifier) else { return false }
        return SecCodeCheckValidity(peer, [], requirement) == errSecSuccess
    }

    private static func address(_ pid: pid_t, perform: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("micu-g-\(pid).sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                perform($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static func configure(_ fd: Int32) -> Bool {
        var one: Int32 = 1
        var timeout = timeval(tv_sec: 0, tv_usec: 700_000)
        let size = socklen_t(MemoryLayout.size(ofValue: timeout))
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0
            && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
            && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
    }

    public static func send(_ request: InputRequest, to pid: pid_t) async -> InputReply {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: exchange(request, pid)) }
        }
    }

    private static func exchange(_ request: InputRequest, _ pid: pid_t) -> InputReply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }
        guard configure(fd), address(pid, perform: { connect(fd, $0, $1) }) == 0,
              authenticate(fd, as: sourceID),
              let data = try? JSONEncoder().encode(request), data.count <= limit else { return .unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            try file.write(contentsOf: data)
            guard shutdown(fd, SHUT_WR) == 0, let byte = try file.read(upToCount: 1)?.first,
                  let reply = InputReply(rawValue: byte) else { return .unconfirmed }
            return reply
        } catch { return .unconfirmed }
    }

    /// A private, per-user Unix socket. Authenticate both ends before transferring any text.
    public static func listenForRequests(
        handler: @escaping @MainActor @Sendable (InputRequest) -> InputReply
    ) -> DispatchSourceRead? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("micu-g-\(getpid()).sock").path
        if (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSocket {
            unlink(path)
        }
        guard address(getpid(), perform: { bind(fd, $0, $1) }) == 0,
              chmod(path, 0o600) == 0, listen(fd, 4) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd)
            return nil
        }
        let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        listener.setCancelHandler { close(fd); unlink(path) }
        listener.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            guard fcntl(client, F_SETFL, 0) == 0, configure(client), authenticate(client, as: appID) else { return }
            let file = FileHandle(fileDescriptor: client, closeOnDealloc: false)
            do {
                var buffer = Data()
                while let data = try file.read(upToCount: 16384), !data.isEmpty {
                    guard buffer.count + data.count <= limit else { return }
                    buffer.append(data)
                }
                let request = try JSONDecoder().decode(InputRequest.self, from: buffer)
                let reply = DispatchQueue.main.sync { handler(request) }
                try file.write(contentsOf: Data([reply.rawValue]))
            } catch { return }
        }
        listener.resume()
        return listener
    }
}
