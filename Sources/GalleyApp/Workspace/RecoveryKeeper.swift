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
        /// The write that began once this copy was safe.
        var write: WriteInPlace?
    }

    /// Until this has ended, the file may hold no whole text. Then its copy is all there is, whatever the document does.
    private struct WriteInPlace {
        let id: UUID
        let document: WarmWorkspaceStack
        /// Of the document when the write began.
        let fileURL: URL?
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
    /// Copies for files that their document doesn't have, or no longer has. Each goes away when the write has ended.
    private var copiesOfWrites: [Copy] = []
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
        setAsideCopiesOfWrites()
        let unsaved = coordinator.workspaces.filter(\.isDirty)
        for session in unsaved {
            write(session)
        }
        let ids = Set(unsaved.map(\.id))
        // After the writes, because a document can have moved to another Workspace.
        // Undo can bring back the text of the file, but one that is being written in place has nothing but its copy.
        for (id, copy) in copies where !ids.contains(id) && copy.write == nil {
            writer.remove(copy.id)
            copies[id] = nil
        }
        for copy in copiesOfWrites where copy.write == nil {
            writer.remove(copy.id)
        }
        copiesOfWrites.removeAll { $0.write == nil }
    }

    /// A document can go on in another file or Workspace while its old file is still being written. Then the copy stays as
    /// it is, and the Workspace gets a new one for its next text.
    private func setAsideCopiesOfWrites() {
        for (id, copy) in copies {
            guard let write = copy.write,
                  coordinator?.workspace(for: id)?.warmStack !== write.document
                      || write.document.editorController.currentFileURL != write.fileURL
            else {
                continue
            }
            copiesOfWrites.append(copy)
            copies[id] = nil
        }
    }

    private func write(_ session: WorkspaceSession) {
        guard let editor = session.editorInMemory else {
            return
        }
        let version = Version(editor, in: session)
        var copy = copies[session.id] ?? Copy(id: UUID())
        guard copy.version != version else {
            return
        }
        copy.version = version
        copies[session.id] = copy
        let workspaceID = session.id
        writer.write(copy.id, makeCopy: makeCopy(copy.id, of: editor, in: session)) { [weak self] in
            Task { @MainActor [weak self] in
                self?.copies[workspaceID]?.version = nil
            }
        }
    }

    /// Once the file has the text, an older copy would look like unsaved text if Galley ended before the copy is removed.
    func saveBegins(in session: WorkspaceSession) {
        guard !hasEnded else {
            return
        }
        setAsideCopiesOfWrites()
        if session.isDirty, copies[session.id] != nil {
            write(session)
        }
    }

    /// Returns when `text` is on the disk for sure. The write `writeID` is about to put it into `fileURL` in place. Call
    /// `endWrite` afterwards, however that went.
    func keepText(
        _ text: String,
        metadata: DocumentMetadata,
        of document: WarmWorkspaceStack,
        for writeID: UUID,
        to fileURL: URL
    ) async throws {
        guard let session = coordinator?.workspace(holding: document) else {
            throw CancellationError()
        }
        setAsideCopiesOfWrites()
        let editor = document.editorController
        let write = WriteInPlace(id: writeID, document: document, fileURL: editor.currentFileURL)
        guard !editor.isCurrentFile(fileURL) else {
            let id = copies[session.id]?.id ?? UUID()
            copies[session.id] = Copy(id: id, version: Version(editor, in: session), write: write)
            do {
                try await writer.writeDurably(id, makeCopy: makeCopy(id, of: editor, in: session))
            } catch {
                copies[session.id]?.version = nil
                throw error
            }
            return
        }
        // The document has another file, and the copy must not come back as text of that one.
        let path = fileURL.path(percentEncoded: false)
        let copy = RecoveryCopy(
            id: UUID(),
            text: text,
            filePath: path,
            baseSHA256: nil,
            metadata: metadata,
            workspace: RecoveryCopy.Workspace(id: WorkspaceID(), rootPath: path)
        )
        copiesOfWrites.append(Copy(id: copy.id, write: write))
        try await writer.writeDurably(copy.id) { copy }
    }

    func endWrite(_ writeID: UUID) {
        for (id, copy) in copies where copy.write?.id == writeID {
            copies[id]?.write = nil
        }
        for index in copiesOfWrites.indices where copiesOfWrites[index].write?.id == writeID {
            copiesOfWrites[index].write = nil
        }
        updateSoon()
    }

    /// Taking the buffer copies nothing. The text is put together on the queue of the writer.
    private func makeCopy(_ id: UUID, of editor: GalleyEditorController, in session: WorkspaceSession) -> RecoveryWriter.MakeCopy {
        // A conflict knows the version on the disk only, and the text isn't based on that.
        let state = editor.bufferSyncState
        let baseSHA256 = state?.hasConflict == true ? nil : state?.knownDiskSHA256
        let buffer = editor.documentState.engine.buffer
        let metadata = editor.documentState.metadata
        let filePath = session.activeFileURL?.path(percentEncoded: false)
        let workspace = session.kind.rootPath.map { RecoveryCopy.Workspace(id: session.id, rootPath: $0) }
        let place = session.dehydratedState?.place ?? editor.place
        let noteFolderPath = session.untitledOriginFolder?.path(percentEncoded: false)
        let date = Date()
        return {
            RecoveryCopy(
                id: id,
                text: buffer.fullString(),
                filePath: filePath,
                baseSHA256: baseSHA256,
                metadata: metadata,
                workspace: workspace,
                noteFolderPath: noteFolderPath,
                place: place,
                date: date
            )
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

    /// For a quit that doesn't wait for a save. Returns when all unsaved text is on the disk, except that of `discarded`.
    func leaveForNextStart(without discarded: Set<WorkspaceID>) throws {
        setAsideCopiesOfWrites()
        var left: [RecoveryCopy] = []
        for session in coordinator?.workspaces ?? [] where session.hasUnfinishedWork && !discarded.contains(session.id) {
            guard let editor = session.editorInMemory else {
                continue
            }
            let id = copies[session.id]?.id ?? UUID()
            copies[session.id] = Copy(id: id, write: copies[session.id]?.write)
            left.append(makeCopy(id, of: editor, in: session)())
        }
        let ofWrites = (copiesOfWrites + copies.values).filter { $0.write != nil }.map(\.id)
        try writer.leaveForNextStart(left, and: ofWrites)
        copies = copies.filter { _, copy in !left.contains { $0.id == copy.id } }
        end()
    }

    /// For a normal quit, when every question has its answer.
    func end() {
        hasEnded = true
        goodStart?.cancel()
        for copy in copiesOfWrites + copies.values where copy.write == nil {
            writer.remove(copy.id)
        }
        copies = [:]
        copiesOfWrites = []
        writer.perform { $0.noteGoodStart() }
        writer.waitUntilDone()
    }
}
