import Cocoa
import Darwin
import Foundation

/// Lightweight service for detecting and ejecting mounted disk image / removable volumes.
/// Uses NSWorkspace and FileManager with zero extra framework dependencies.
///
/// ## Main-thread safety
/// Volume enumeration performs `getattrlist(2)` on every mount point. On a stale
/// network mount (WebDAV/SMB/NFS whose server is gone) that syscall blocks in the
/// kernel — `sample` shows `__getattrlist` in uninterruptible sleep — so querying
/// it from the mouse-move path freezes the whole app indefinitely. The ejectable
/// volume list is therefore built once on a utility queue and only read here.
///
/// Memory profile: zero heap allocations during idle. The cache is one small
/// array refreshed on mount/unmount/rename notifications.
protocol MountedVolumeServiceProtocol: AnyObject {
    /// Starts workspace mount/unmount observers and triggers an initial off-main scan.
    func start()

    /// Stops workspace observers.
    func stop()

    /// Returns the mount path if `path` or `windowTitle` points inside an ejectable volume.
    func ejectableVolumePath(forDocumentPath path: String?, windowTitle: String?) -> String?

    /// Ejects the volume at `mountPath`. Async unmount with completion callback.
    func ejectVolume(at mountPath: String, completion: @escaping (Bool) -> Void)
}

final class MountedVolumeService: MountedVolumeServiceProtocol {
    private struct EjectableVolume {
        let path: String
        let name: String
    }

    /// Snapshot built off-main. Empty until the first background scan finishes
    /// (or permanently, if a hung mount never returns — the app stays usable).
    private var cachedVolumes: [EjectableVolume] = []
    private var isRefreshingCache = false
    private var pendingRefresh = false
    private var workspaceObservers: [any NSObjectProtocol] = []

    func start() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]
        for name in notifications {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.refreshCache()
                    }
                }
            )
        }
        refreshCache()
    }

    func stop() {
        pendingRefresh = false
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    deinit {
        stop()
    }

    /// Rebuilds the ejectable volume snapshot without ever touching the main
    /// thread's I/O path. Coalesces notifications arriving while a scan is in
    /// flight into one follow-up refresh so mounts are never dropped.
    private func refreshCache() {
        guard !isRefreshingCache else {
            pendingRefresh = true
            return
        }
        isRefreshingCache = true
        pendingRefresh = false

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = Self.scanEjectableVolumes()
            DispatchQueue.main.async {
                guard let self else { return }
                self.cachedVolumes = snapshot
                self.isRefreshingCache = false
                AppLogger.volume.debug(
                    "Ejectable volume cache refreshed: \(snapshot.count, privacy: .public) volume(s)"
                )
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refreshCache()
                }
            }
        }
    }

    /// Pure in-memory lookup — no disk or network I/O on the caller's thread.
    func ejectableVolumePath(forDocumentPath path: String?, windowTitle: String?) -> String? {
        // Strategy 1: match the document path against known ejectable mounts.
        if let path, !path.isEmpty {
            let normalizedPath = path.hasSuffix("/") ? String(path.dropLast()) : path
            for volume in cachedVolumes
                where normalizedPath == volume.path || normalizedPath.hasPrefix(volume.path + "/") {
                return volume.path
            }

            // Fallback for paths explicitly starting with /Volumes/.
            if normalizedPath.hasPrefix("/Volumes/") {
                let components = normalizedPath.split(separator: "/")
                if components.count >= 2 {
                    let candidate = "/Volumes/\(components[1])"
                    if cachedVolumes.contains(where: { $0.path == candidate }) {
                        return candidate
                    }
                }
            }
        }

        // Strategy 2: match the window title against ejectable volume names.
        if let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            for volume in cachedVolumes {
                if volume.name.localizedCaseInsensitiveCompare(title) == .orderedSame ||
                    (volume.path as NSString).lastPathComponent.localizedCaseInsensitiveCompare(title) == .orderedSame {
                    return volume.path
                }
            }
        }

        return nil
    }

    func ejectVolume(at mountPath: String, completion: @escaping (Bool) -> Void) {
        let url = URL(fileURLWithPath: mountPath)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                AppLogger.volume.info("Successfully ejected volume at '\(mountPath, privacy: .public)'")
                DispatchQueue.main.async {
                    completion(true)
                }
            } catch {
                AppLogger.volume
                    .error(
                        "Failed to eject volume at '\(mountPath, privacy: .public)': \(error.localizedDescription, privacy: .public)"
                    )
                DispatchQueue.main.async {
                    completion(false)
                }
            }
        }
    }

    // MARK: - Background Scan

    private static func scanEjectableVolumes() -> [EjectableVolume] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey]

        return mountTable().compactMap { entry in
            guard entry.path.hasPrefix("/Volumes/"), entry.isLocal else {
                return nil
            }
            let url = URL(fileURLWithPath: entry.path)
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsEjectable == true || values.volumeIsRemovable == true else {
                return nil
            }
            return EjectableVolume(
                path: entry.path,
                name: values.volumeName ?? url.lastPathComponent
            )
        }
    }

    /// Reads the kernel mount table (no per-volume I/O) and flags local mounts
    /// via `MNT_LOCAL` so network/FUSE/cloud mounts are skipped before any
    /// `getattrlist` happens.
    private static func mountTable() -> [(path: String, isLocal: Bool)] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }

        // `statfs` is both a struct and a C function in Darwin, so the struct
        // cannot be spelled as `statfs()`; allocate the buffer directly.
        let entries = UnsafeMutablePointer<statfs>.allocate(capacity: Int(count))
        defer { entries.deallocate() }

        let byteCount = Int32(Int(count) * MemoryLayout<statfs>.stride)
        let actual = getfsstat(entries, byteCount, MNT_NOWAIT)
        guard actual > 0 else { return [] }

        return (0 ..< Int(actual)).map { index in
            let entry = entries[index]
            let isLocal = (entry.f_flags & UInt32(MNT_LOCAL)) != 0
            return (path: cString(entry.f_mntonname), isLocal: isLocal)
        }
    }

    private static func cString<T>(_ tuple: T) -> String {
        var value = tuple
        return withUnsafePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { chars in
                String(cString: chars)
            }
        }
    }
}
