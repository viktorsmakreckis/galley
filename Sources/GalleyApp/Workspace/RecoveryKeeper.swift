import Foundation
import GalleyCore

/// Keeps the recovery folder in step with the unsaved text of all Workspaces. A Workspace with unsaved text has a copy,
/// and any other has none. So a save, "Don’t Save", a reload and Undo need no code of their own here.
@MainActor
final class RecoveryKeeper {
    private struct Copy {
        let id: UUID
        /// What was written last. `nil` after a failure, so that the next change tries again.
        var version: Version?
    }

    private struct Version: Equatable {
        let editor: ObjectIdentifier
        let revision: UInt64
        let metadata: DocumentMetadata
        let syncState: BufferSyncState?
        let fileURL: URL?
        let kind: WorkspaceKind

        @MainActor
        init(_ editor: GalleyEditorController, in session: WorkspaceSession) {
            self.editor = ObjectIdentifier(editor)
            revision = editor.editRevision
            metadata = editor.documentState.metadata
            syncState = editor.bufferSyncState
            fileURL = session.activeFileURL
            kind = session.kind
        }
    }

    /// How long the user has to pause, and how long typing without a pause goes on at most, before the text is written.
    var delays = (pause: Duration.seconds(2), typing: Duration.seconds(10))
    /// A process that ends sooner than this didn't start properly.
    var timeToStart = Duration.seconds(30)

    let writer: RecoveryWriter
    private weak var coordinator: WorkspaceCoordinator?
    private var copies: [WorkspaceID: Copy] = [:]
    private var unwritten: (since: ContinuousClock.Instant, lastChange: ContinuousClock.Instant)?
    private var isUpdateScheduled = false
    private var hasEnded = false
    private var goodStart: Task<Void, Never>?

    init(store: RecoveryStore, coordinator: WorkspaceCoordinator) {
        writer = RecoveryWriter(store: store)
        self.coordinator = coordinator
    }

    // MARK: - While Galley runs

    /// Runs for every key, so it only looks at the clock.
    func textDidChange() {
        let now = ContinuousClock.now
        if unwritten == nil {
            unwritten = (now, now)
            wait(until: now + delays.pause)
        } else {
            unwritten?.lastChange = now
        }
    }

    private func wait(until time: ContinuousClock.Instant) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(until: time)
            guard let self, let unwritten else {
                return
            }
            let due = min(unwritten.lastChange + delays.pause, unwritten.since + delays.typing)
            if ContinuousClock.now < due {
                wait(until: due)
            } else {
                update()
            }
        }
    }

    /// Once for all that changes in the same event.
    func updateSoon() {
        guard !isUpdateScheduled else {
            return
        }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isUpdateScheduled = false
            self?.update()
        }
    }

    private func update() {
        guard !hasEnded, let coordinator else {
            return
        }
        unwritten = nil
        let unsaved = coordinator.workspaces.filter(\.isDirty)
        for session in unsaved {
            write(session)
        }
        let ids = Set(unsaved.map(\.id))
        // After the writes, because a document can have moved to another Workspace.
        for (id, copy) in copies where !ids.contains(id) {
            writer.remove(copy.id)
            copies[id] = nil
        }
    }

    private func write(_ session: WorkspaceSession) {
        guard let editor = session.warmStack?.editorController ?? session.dehydratedState?.detachedEditorController else {
            return
        }
        let version = Version(editor, in: session)
        var copy = copies[session.id] ?? Copy(id: UUID())
        guard copy.version != version else {
            return
        }
        copy.version = version
        copies[session.id] = copy

        // A conflict knows the version on the disk only, and the text isn't based on that.
        var baseSHA256: Data?
        if case .dirty(_, let sha256) = version.syncState {
            baseSHA256 = sha256
        }
        let workspaceID = session.id
        let id = copy.id
        // Taking the buffer copies nothing. The text is put together on the queue of the writer.
        let buffer = editor.documentState.engine.buffer
        let place = session.dehydratedState?.place ?? editor.place
        let noteFolderPath = session.untitledOriginFolder?.path(percentEncoded: false)
        let date = Date()
        writer.write(id) { [baseSHA256] in
            RecoveryCopy(
                id: id,
                text: buffer.fullString(),
                filePath: version.fileURL?.path(percentEncoded: false),
                baseSHA256: baseSHA256,
                metadata: version.metadata,
                workspace: version.kind.rootPath.map { RecoveryCopy.Workspace(id: workspaceID, rootPath: $0) },
                noteFolderPath: noteFolderPath,
                place: place,
                date: date
            )
        } onFailure: { [weak self] in
            Task { @MainActor [weak self] in
                self?.copies[workspaceID]?.version = nil
            }
        }
    }

    // MARK: - Start and end

    /// Call this before anything is opened. After two ends in a row that came soon after the start, the answer is that
    /// this start opens nothing.
    func start() -> Bool {
        let earlyEnds = writer.store.noteStart()
        waitForGoodStart()
        return earlyEnds >= Self.earlyEndsBeforeSafeStart
    }

    /// The user wants to open everything after a start that didn't. If that ends Galley too, the next start is one
    /// that opens nothing again.
    func startAgain() {
        writer.store.noteStart(afterEarlyEnds: Self.earlyEndsBeforeSafeStart)
        waitForGoodStart()
    }

    private static let earlyEndsBeforeSafeStart = 2

    /// Takes its turn on the main thread, so a start that hangs is no good one.
    private func waitForGoodStart() {
        goodStart?.cancel()
        goodStart = Task { @MainActor [writer, timeToStart] in
            try? await Task.sleep(for: timeToStart)
            if !Task.isCancelled {
                writer.perform { $0.noteGoodStart() }
            }
        }
    }

    /// `editor` shows the text of this copy now, in `session`.
    func adopt(_ id: UUID, for session: WorkspaceSession, in editor: GalleyEditorController) {
        copies[session.id] = Copy(id: id, version: Version(editor, in: session))
    }

    /// For a normal quit, when every question has its answer.
    func end() {
        hasEnded = true
        goodStart?.cancel()
        copies.values.forEach { writer.remove($0.id) }
        copies = [:]
        writer.perform { $0.noteGoodStart() }
        writer.waitUntilDone()
    }
}
