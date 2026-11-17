// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DirectoryWatcher.swift
//  TilingBud
//
//  Reports changes to the files of a folder, instead of reading them on a
//  timer: one FSEvents stream with file events, so an editor that writes into the file and one that replaces it by a
//  rename are both seen. Bursts within `latency` arrive as one call.
//

import CoreServices
import Foundation

@MainActor
final class DirectoryWatcher {
    private let directory: URL
    private let latency: CFTimeInterval
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?

    /// - Parameters:
    ///   - directory: The folder; changes in its subfolders count too
    ///   - onChange: Called on the main thread after files in it changed
    init(directory: URL, latency: CFTimeInterval = 0.1, onChange: @escaping () -> Void) {
        self.directory = directory
        self.latency = latency
        self.onChange = onChange
    }

    func start() {
        stop()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [directory.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    // Limit: no deinit; the owners stop it, and a `@MainActor` deinit cannot touch the stream
}
