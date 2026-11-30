import Darwin
import Foundation
import Synchronization
import System
import XPC

/// A fixed external asset set, not a generation request or peer authentication.
/// The sender must lend freshly opened FDs from its verified private copy, not
/// original asset FDs. The receiver independently verifies the bytes it stages.
/// Not wired to the product listener or the editor's process-launch paths.
enum AssistCoreAIExternalAssetTransfer {
    enum Failure: Error, Equatable { case invalidDescriptor, alreadyConsumed }

    private static let version: UInt64 = 1

    static func encode(
        requestID: UUID, sessionNonce: UUID, pins: [AssistCoreAIManagedPayload.FilePin] = AssistCoreAIManagedPayload.pinnedFiles,
        openStagedFile: (String) throws -> FileDescriptor
    ) throws -> xpc_object_t {
        let assets = xpc_array_create(nil, 0)
        for pin in pins {
            try Task.checkCancellation()
            let descriptor = try openStagedFile(pin.path)
            defer { try? descriptor.close() }
            guard isReadOnlyRegularFile(descriptor.rawValue, size: pin.byteCount),
                  let boxed = xpc_fd_create(descriptor.rawValue) else { throw Failure.invalidDescriptor }
            xpc_array_append_value(assets, boxed)
        }
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "externalAssetTransfer", version)
        setUUID(requestID, key: "id", in: message)
        setUUID(sessionNonce, key: "session", in: message)
        xpc_dictionary_set_value(message, "assets", assets)
        return message
    }

    /// Decode on the transport's isolation domain. Only the owned descriptors
    /// leave that domain. The caller must independently enforce the peer and
    /// session requirements before accepting any file grant.
    static func decode(
        _ message: xpc_object_t, requestID: UUID, sessionNonce: UUID,
        pins: [AssistCoreAIManagedPayload.FilePin] = AssistCoreAIManagedPayload.pinnedFiles
    ) -> Received? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_count(message) == 4,
              let protocolVersion = xpc_dictionary_get_value(message, "externalAssetTransfer"),
              xpc_get_type(protocolVersion) == XPC_TYPE_UINT64, xpc_uint64_get_value(protocolVersion) == version,
              matchesUUID(requestID, key: "id", in: message), matchesUUID(sessionNonce, key: "session", in: message),
              let assets = xpc_dictionary_get_value(message, "assets"), xpc_get_type(assets) == XPC_TYPE_ARRAY,
              !pins.isEmpty, xpc_array_get_count(assets) == pins.count else { return nil }

        var descriptors: [String: FileDescriptor] = [:]
        defer { for descriptor in descriptors.values { try? descriptor.close() } }
        for (index, pin) in pins.enumerated() {
            let field = xpc_array_get_value(assets, index)
            guard descriptors[pin.path] == nil, xpc_get_type(field) == XPC_TYPE_FD else { return nil }
            let fd = xpc_fd_dup(field)
            guard fd >= 0 else { return nil }
            // Do not keep an incoming descriptor across a worker launch. The
            // receiver stages and closes all of these before invoking use.
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, isReadOnlyRegularFile(fd, size: pin.byteCount) else {
                _ = Darwin.close(fd)
                return nil
            }
            descriptors[pin.path] = FileDescriptor(rawValue: fd)
        }
        let received = Received(pins: pins, descriptors: descriptors)
        descriptors.removeAll()
        return received
    }

    final class Received: Sendable {
        private let pins: [AssistCoreAIManagedPayload.FilePin]
        private let pending: Mutex<[String: FileDescriptor]?>

        fileprivate init(pins: [AssistCoreAIManagedPayload.FilePin], descriptors: [String: FileDescriptor]) {
            self.pins = pins
            pending = Mutex(descriptors)
        }

        deinit {
            pending.withLock { descriptors in
                guard let descriptors else { return }
                for descriptor in descriptors.values { try? descriptor.close() }
            }
        }

        /// Call off the main actor; only one consumer can claim the descriptors.
        /// A duplicate shares the sender's file offset, so the sender must not
        /// use the open file description after transfer. Bytes read are hashed
        /// as they are copied to the receiver's own private tree.
        func withStagedPayload<Result>(in parent: URL, use: (URL) async throws -> Result) async throws -> Result {
            guard var claimed = pending.withLock({ descriptors in
                let value = descriptors
                descriptors = nil
                return value
            }) else { throw Failure.alreadyConsumed }
            defer { for descriptor in claimed.values { try? descriptor.close() } }
            return try await AssistCoreAIManagedPayload.withStagedTree(pins, in: parent, openFile: { path in
                // Staging takes ownership and closes the FD after copying.
                guard let descriptor = claimed.removeValue(forKey: path) else { throw Failure.invalidDescriptor }
                return descriptor
            }, use: use)
        }
    }

    private static func isReadOnlyRegularFile(_ fd: Int32, size: Int) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        var info = stat()
        return flags >= 0 && flags & O_ACCMODE == O_RDONLY && flags & (O_EVTONLY | O_EXEC) == 0
            && fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size == size
    }

    private static func setUUID(_ id: UUID, key: String, in message: xpc_object_t) {
        var bytes = id.uuid
        withUnsafePointer(to: &bytes) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: 16) {
                xpc_dictionary_set_uuid(message, key, $0)
            }
        }
    }

    private static func matchesUUID(_ id: UUID, key: String, in message: xpc_object_t) -> Bool {
        guard let bytes = xpc_dictionary_get_uuid(message, key) else { return false }
        return withExtendedLifetime(message) { (NSUUID(uuidBytes: bytes) as UUID) == id }
    }
}
