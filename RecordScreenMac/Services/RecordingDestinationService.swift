import AppKit
import Foundation

@MainActor
final class RecordingDestinationService {
    private let bookmarkKey = "recordingDestinationBookmark"
    private let recordingsFolderName = "RecordScreen"
    private var activeAccess: RecordingDirectoryAccess?

    var selectedDirectoryDescription: String? {
        guard let parentDirectory = resolvedBookmarkURL() else { return nil }
        return parentDirectory
            .appendingPathComponent(recordingsFolderName, isDirectory: true)
            .path
    }

    func prepareDestination() async throws -> RecordingDestination {
        let parentDirectory = try await recordingParentDirectory()
        guard parentDirectory.startAccessingSecurityScopedResource() else {
            throw RecordingDestinationError.accessDenied(parentDirectory)
        }

        let access = RecordingDirectoryAccess(directoryURL: parentDirectory)
        activeAccess = access

        do {
            let recordingsDirectory = parentDirectory
                .appendingPathComponent(recordingsFolderName, isDirectory: true)
            try FileManager.default.createDirectory(
                at: recordingsDirectory,
                withIntermediateDirectories: true
            )
            try ensureSufficientDiskSpace(in: recordingsDirectory)
            return try makeDestination(in: recordingsDirectory)
        } catch {
            releaseAccess()
            throw error
        }
    }

    func chooseRecordingParentDirectory() async throws {
        guard let selectedURL = await presentDirectoryPanel() else {
            throw RecordingDestinationError.selectionCancelled
        }

        let bookmark = try selectedURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }

    func releaseAccess() {
        activeAccess?.stopAccessing()
        activeAccess = nil
    }

    private func recordingParentDirectory() async throws -> URL {
        if let savedURL = resolvedBookmarkURL() {
            return savedURL
        }

        guard let selectedURL = await presentDirectoryPanel() else {
            throw RecordingDestinationError.selectionCancelled
        }
        let bookmark = try selectedURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        return selectedURL
    }

    private func resolvedBookmarkURL() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else {
            return nil
        }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                let refreshedBookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(refreshedBookmark, forKey: bookmarkKey)
            }
            return url
        } catch {
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            AppLog.recording.error(
                "Discarded an unreadable recording-folder bookmark: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    private func presentDirectoryPanel() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Recording Folder"
        panel.message = "Choose the folder that will contain the RecordScreen recordings folder."
        panel.prompt = "Choose Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)

        return await withCheckedContinuation { continuation in
            let complete: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: window, completionHandler: complete)
            } else {
                panel.begin(completionHandler: complete)
            }
        }
    }

    private func ensureSufficientDiskSpace(in directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        let availableCapacity: Int64
        if let importantCapacity = values.volumeAvailableCapacityForImportantUsage {
            availableCapacity = Int64(importantCapacity)
        } else if let standardCapacity = values.volumeAvailableCapacity {
            availableCapacity = Int64(standardCapacity)
        } else {
            availableCapacity = 0
        }
        let minimumFreeSpace: Int64 = 500 * 1024 * 1024
        guard availableCapacity >= minimumFreeSpace else {
            throw RecordingDestinationError.insufficientDiskSpace(
                available: availableCapacity,
                required: minimumFreeSpace
            )
        }
    }

    private func makeDestination(in directory: URL) throws -> RecordingDestination {
        let fileManager = FileManager.default
        let stem = "RecordScreen-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)"
        let finalURL = directory.appendingPathComponent("\(stem).mov", isDirectory: false)
        let temporaryURL = directory.appendingPathComponent("\(stem).partial", isDirectory: false)
        guard !fileManager.fileExists(atPath: finalURL.path),
              !fileManager.fileExists(atPath: temporaryURL.path) else {
            throw RecordingDestinationError.destinationAlreadyExists
        }
        return RecordingDestination(temporaryURL: temporaryURL, finalURL: finalURL)
    }
}

private final class RecordingDirectoryAccess {
    let directoryURL: URL
    private var isAccessing = true

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    func stopAccessing() {
        guard isAccessing else { return }
        directoryURL.stopAccessingSecurityScopedResource()
        isAccessing = false
    }
}

enum RecordingDestinationError: LocalizedError {
    case selectionCancelled
    case accessDenied(URL)
    case insufficientDiskSpace(available: Int64, required: Int64)
    case destinationAlreadyExists

    var errorDescription: String? {
        switch self {
        case .selectionCancelled:
            "No recording folder was selected."
        case let .accessDenied(url):
            "RecordScreen cannot access the selected folder: \(url.path)."
        case let .insufficientDiskSpace(available, required):
            "At least \(required / 1_048_576) MB of free disk space is required; only \(available / 1_048_576) MB is available."
        case .destinationAlreadyExists:
            "A recording with the generated name already exists."
        }
    }
}
