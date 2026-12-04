public import Foundation
import os

/// One debug line per read of the snapshot folder; nothing is formatted unless it is streamed.
private let lanesReloadLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "LanesReload")
/// One line each time the panel goes on or off screen.
private let lanesDisplayLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "LanesDisplay")

/// Treelab's link to lab: declares the app as reader, reads the snapshot folder again when it
/// changes, and asks lab for a targeted snapshot only when a watched document changes, a watched
/// process ends or a wake date comes. No timer, no network.
///
/// Off screen (``setDisplayed(_:)``) nothing is published and the changes of documents wait longer for
/// the rest of their burst; a process end and a wake date still call lab at once, since other readers
/// of lab's files rely on them. A change of a `DEFER=` file waits as long as lab allows, on screen as
/// off screen. Back on screen, the folder is read and published at once and the lanes whose
/// documents changed are asked again without waiting for the end of their burst.
///
/// ```swift
/// let service = LanesService(reader: SnapshotFolderReader(folder: folder), runner: runner, readerPID: getpid(),
///                            files: FSEventsFileWatcher(), entries: KernelDirectoryWatcher(),
///                            exits: KernelProcessExitWatcher())
/// for await state in await service.states() { … }
/// ```
public actor LanesService {
    private let reader: SnapshotFolderReader
    private let builder = LanesSnapshotBuilder()
    private let runner: (any LabCommandRunning)?
    private let unavailable: LanesProblem?
    private let readerPID: Int32
    private let files: any FileEventWatching
    private let entries: any FileEventWatching
    private let exits: any ProcessExitWatching
    private let now: @Sendable () -> Date

    private var state = LanesState()
    private var observers: [UUID: AsyncStream<LanesState>.Continuation] = [:]
    private var started = false
    private var registration: LanesProblem?
    private var plan: LaneWatchPlan?
    private var folderTask: Task<Void, Never>?
    /// The read a change of the snapshot folders scheduled, until it starts.
    private var scheduledRead: Task<Void, Never>?
    private let pace: LanesPace
    private var documentTask: Task<Void, Never>?
    private var entriesTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    /// Whether the panel is on screen: off screen, nothing is published.
    private(set) var displayed = true
    /// Lanes whose documents changed, asked again together once the burst window ends.
    private var burstTargets: Set<LaneTarget> = []
    /// The window of the current burst, one-shot, armed by its first change.
    private var burstTask: Task<Void, Never>?
    /// Lanes whose `DEFER=` file changed, each with the latest date its snapshot may wait until.
    private var deferred: [LaneTarget: ContinuousClock.Instant] = [:]
    /// The wait until the nearest of ``deferred``, re-armed when it changes.
    private var deferredTask: Task<Void, Never>?
    private var inFlight: Set<LaneTarget> = []
    /// Targets asked again while they ran: each runs once more when its call ends.
    private var askedAgain: Set<LaneTarget> = []
    /// The last targeted refresh lab refused, shown until one succeeds.
    private var refreshProblem: LanesProblem?
    private var snapshotFolders: [String] = []
    /// How many times the snapshot folder was read (tests check a burst of events is collapsed).
    private(set) var folderReads = 0

    /// Creates the service.
    /// - Parameters:
    ///   - reader: reads the snapshot folder.
    ///   - runner: runs lab; `nil` when lab is unavailable, with the reason in `unavailable`.
    ///   - unavailable: why lab cannot run, shown on screen.
    ///   - readerPID: Treelab's process id, lab's reader mark.
    ///   - files: the file watcher (FSEvents in the app).
    ///   - entries: the folder-entries watcher (``KernelDirectoryWatcher`` in the app), for the
    ///     snapshot folders and `WATCH_ENTRIES=`.
    ///   - exits: the process-exit watcher.
    ///   - now: the clock for wake dates.
    ///   - pace: how long a change waits for the rest of its burst, on screen and off screen.
    public init(
        reader: SnapshotFolderReader,
        runner: (any LabCommandRunning)?,
        unavailable: LanesProblem? = nil,
        readerPID: Int32,
        files: any FileEventWatching,
        entries: any FileEventWatching,
        exits: any ProcessExitWatching,
        now: @escaping @Sendable () -> Date = Date.init,
        pace: LanesPace = .standard
    ) {
        self.pace = pace
        self.reader = reader
        self.runner = runner
        self.unavailable = unavailable
        self.readerPID = readerPID
        self.files = files
        self.entries = entries
        self.exits = exits
        self.now = now
    }

    /// The states, starting with the current one.
    /// - Returns: a stream that ends when the caller drops it.
    public func states() -> AsyncStream<LanesState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LanesState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(state)
        observers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    /// Declares Treelab as reader (one full `lab app snapshot --reader <pid>`), reads the folder
    /// and starts watching. Calling it again does nothing.
    public func start() async {
        guard !started else { return }
        started = true
        // The files lab already wrote are shown at once; the full snapshot may take a while.
        reload()
        if let runner {
            do {
                let output = try await runner.run(.snapshot(readerPID: readerPID, project: nil, lane: nil))
                registration = output.status == 0 ? nil : .labRefused(output.refusal)
            } catch let problem as LanesProblem {
                registration = problem
            } catch {
                registration = .labUnavailable(error.localizedDescription)
            }
        } else {
            registration = unavailable ?? .labUnavailable("")
        }
        reload()
    }

    /// Says whether the panel is on screen. Off screen, nothing is published; back on screen, the
    /// folder is read and published at once, and the lanes whose documents changed are asked again
    /// without waiting for the end of their window. A `DEFER=` change keeps lab's deadline: lab lets
    /// it wait on screen too.
    /// - Parameter shown: `true` when a window shows the lanes.
    public func setDisplayed(_ shown: Bool) {
        guard shown != displayed else { return }
        displayed = shown
        lanesDisplayLogger.notice("LanesDisplay displayed=\(shown, privacy: .public)")
        // Before start, start() reads and publishes itself.
        guard shown, started else { return }
        scheduledRead?.cancel()
        scheduledRead = nil
        reload()
        guard !burstTargets.isEmpty else { return }
        burstTask?.cancel()
        burstTask = Task { [weak self] in await self?.runBurst() }
    }

    /// Stops every watch.
    public func stop() {
        for task in [folderTask, scheduledRead, documentTask, entriesTask, processTask, wakeTask, burstTask, deferredTask] {
            task?.cancel()
        }
        folderTask = nil; scheduledRead = nil; documentTask = nil; entriesTask = nil; processTask = nil; wakeTask = nil
        burstTask = nil; deferredTask = nil
        burstTargets = []
        deferred = [:]
        plan = nil
        snapshotFolders = []
        started = false
    }

    /// Reads the folder again and publishes the result.
    public func reload() {
        folderReads += 1
        lanesReloadLogger.debug("LanesReload reads=\(self.folderReads) remembered=\(self.reader.rememberedPaths.count)")
        do {
            let result = try reader.read()
            state = LanesState(
                snapshot: builder.snapshot(projects: result.projects, lanes: result.lanes, labVersion: result.labVersion),
                problem: shownProblem(refused: result.refused),
                refusedFiles: result.refused,
                loaded: true
            )
            updateWatches(LaneWatchPlan(projects: result.projects, lanes: result.lanes, now: now()))
        } catch let problem as LanesProblem {
            state = LanesState(snapshot: .empty, problem: problem, refusedFiles: [:], loaded: true)
            updateWatches(nil)
        } catch {
            state = LanesState(snapshot: .empty, problem: .labUnavailable(error.localizedDescription), loaded: true)
            updateWatches(nil)
        }
        if watchSnapshotFolders() {
            // A folder appeared (a project's lanes): read once more in case lab wrote in it
            // before it was watched.
            Task { self.reload() }
        }
        publish()
    }

    /// The problem the counter shows: lab's answer to the reader declaration first, then a
    /// refused refresh, then a refused file (its lane is missing from the figures).
    private func shownProblem(refused: [String: SnapshotFileRefusal]) -> LanesProblem? {
        if let problem = registration ?? refreshProblem { return problem }
        guard let first = refused.keys.sorted().first, let reason = refused[first] else { return nil }
        return .refusedFile(path: first, reason: reason)
    }

    private func publish() {
        // Off screen the state is kept, not sent: it is read again and sent when the panel shows.
        guard displayed else { return }
        for observer in observers.values { observer.yield(state) }
    }

    /// Asks lab to rewrite `target`'s snapshot file, once at a time per target: asked again while
    /// it runs, it runs once more afterwards. A refusal is shown until a refresh succeeds. Each call
    /// reads every change made before it starts: the target leaves the burst and the deferred changes.
    /// - Parameter target: the project or lane.
    public func refresh(_ target: LaneTarget) async {
        guard let runner, let command = target.command(readerPID: readerPID) else {
            covered(target)
            return
        }
        guard !inFlight.contains(target) else {
            askedAgain.insert(target)
            return
        }
        inFlight.insert(target)
        repeat {
            askedAgain.remove(target)
            covered(target)
            do {
                let output = try await runner.run(command)
                refreshProblem = output.status == 0 ? nil : .labRefused(output.refusal)
            } catch let problem as LanesProblem {
                refreshProblem = problem
            } catch {
                refreshProblem = .labUnavailable(error.localizedDescription)
            }
            if state.loaded {
                let problem = shownProblem(refused: state.refusedFiles)
                if problem != state.problem {
                    state.problem = problem
                    publish()
                }
            }
        } while askedAgain.contains(target)
        inFlight.remove(target)
    }

    private func refresh(_ targets: Set<LaneTarget>) async {
        for target in Self.ordered(targets) {
            await refresh(target)
        }
    }

    private static func ordered(_ targets: some Sequence<LaneTarget>) -> [LaneTarget] {
        targets.sorted(by: { ($0.project, $0.lane ?? "") < ($1.project, $1.lane ?? "") })
    }

    /// A call for `target` is starting: its pending changes are read by it.
    private func covered(_ target: LaneTarget) {
        burstTargets.remove(target)
        if deferred.removeValue(forKey: target) != nil { armDeferred() }
    }

    private func updateWatches(_ newPlan: LaneWatchPlan?) {
        let old = plan
        plan = newPlan
        if old?.files != newPlan?.files {
            documentTask?.cancel()
            documentTask = nil
            if let newPlan, !newPlan.fileFolders.isEmpty {
                let stream = files.changes(under: newPlan.fileFolders)
                documentTask = Task { [weak self] in
                    for await paths in stream { await self?.documentsChanged(paths) }
                }
            }
        }
        if old?.entries != newPlan?.entries {
            entriesTask?.cancel()
            entriesTask = nil
            if let newPlan, !newPlan.entryFolders.isEmpty {
                let stream = entries.changes(under: newPlan.entryFolders)
                entriesTask = Task { [weak self] in
                    for await paths in stream { await self?.documentsChanged(paths) }
                }
            }
        }
        if old?.processes != newPlan?.processes {
            processTask?.cancel()
            processTask = nil
            if let newPlan, !newPlan.processes.isEmpty {
                let stream = exits.exits(of: Array(newPlan.processes.keys))
                processTask = Task { [weak self] in
                    for await pid in stream { await self?.processEnded(pid) }
                }
            }
        }
        if old?.nextWake?.date != newPlan?.nextWake?.date || old?.nextWake?.targets != newPlan?.nextWake?.targets {
            wakeTask?.cancel()
            wakeTask = nil
            if let wake = newPlan?.nextWake {
                // At most 400 days ahead: a far date waits, and never overflows the conversion.
                let delay = min(max(0, wake.date.timeIntervalSince(now())), 400 * 86_400)
                // A genuine deadline (the lane's own WAKE_AT), one-shot and cancelled on change.
                wakeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(delay * 1000) + 50))
                    guard !Task.isCancelled else { return }
                    await self?.refresh(wake.targets)
                }
            }
        }
    }

    /// lab replaces each snapshot file by an atomic rename (`mv -f`), so watching the folders'
    /// entries (kqueue, no depth) sees every rewrite. Watched: the folders that exist now (the
    /// root, `projects/`, each project folder and its `lanes/`), listed from the disk rather than
    /// from the projects read, so a folder lab creates later is watched as soon as its parent
    /// reports it.
    /// - Returns: `true` when the watched folders changed.
    private func watchSnapshotFolders() -> Bool {
        let root = reader.folder.path
        var folders = [root, root + "/projects"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root + "/projects")) ?? []
        for name in names.sorted() where LabName(name) != nil {
            folders += [root + "/projects/" + name, root + "/projects/" + name + "/lanes"]
        }
        let existing = folders.filter { path in
            var info = stat()
            return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
        }
        guard existing != snapshotFolders else { return false }
        snapshotFolders = existing
        folderTask?.cancel()
        let stream = entries.changes(under: existing)
        folderTask = Task { [weak self] in
            for await _ in stream { await self?.scheduleFolderRead() }
        }
        return true
    }

    /// lab writes a temporary file then renames it, often several lanes in a row, and the kernel
    /// watcher reports each entry on its own: the changes of one burst share a single read. The
    /// read starts once the window has passed, so it sees the last change of the burst; a change
    /// that arrives during the read schedules another (lot-03 repos-processeur).
    private func scheduleFolderRead() {
        guard scheduledRead == nil else { return }
        let window = displayed ? pace.shownRead : pace.hiddenRead
        scheduledRead = Task { [weak self] in
            do { try await Task.sleep(for: window) } catch { return }
            await self?.runScheduledRead()
        }
    }

    private func runScheduledRead() {
        scheduledRead = nil
        reload()
    }

    /// A burst of changes gives one call per lane, armed by its first change; a `DEFER=` change waits
    /// until lab's deadline unless an earlier call of its lane reads it first.
    private func documentsChanged(_ paths: [String]) {
        guard let plan else { return }
        var now: Set<LaneTarget> = []
        var later: [LaneTarget: TimeInterval] = [:]
        for path in paths {
            let waits = plan.waits(for: path)
            now.formUnion(waits.now)
            later.merge(waits.later, uniquingKeysWith: min)
        }
        if !now.isEmpty {
            burstTargets.formUnion(now)
            armBurst()
        }
        let clock = ContinuousClock.now
        var nearer = false
        for (target, within) in later where !burstTargets.contains(target) {
            let due = clock + .milliseconds(Int(within * 1000))
            if let current = deferred[target], current <= due { continue }
            deferred[target] = due
            nearer = true
        }
        if nearer { armDeferred() }
    }

    private func armBurst() {
        guard burstTask == nil else { return }
        let window = displayed ? pace.shownRefresh : pace.hiddenRefresh
        // A genuine one-shot window, cancelled by stop() or cut short when the panel shows.
        burstTask = Task { [weak self] in
            do { try await Task.sleep(for: window) } catch { return }
            await self?.runBurst()
        }
    }

    /// Asks again the lanes of the burst, one after the other; a lane already asked by another call
    /// since the burst began is skipped (each call takes its lane out of the burst as it starts), so
    /// a second pass started when the panel shows never asks a lane twice.
    private func runBurst() async {
        burstTask = nil
        for target in Self.ordered(burstTargets) where burstTargets.contains(target) {
            await refresh(target)
        }
    }

    private func armDeferred() {
        deferredTask?.cancel()
        deferredTask = nil
        guard let nearest = deferred.values.min() else { return }
        // lab's own deadline (DEFER_WITHIN=, a day at most), one-shot, re-armed when the nearest changes.
        deferredTask = Task { [weak self] in
            do { try await Task.sleep(until: nearest, clock: .continuous) } catch { return }
            await self?.runDeferred()
        }
    }

    private func runDeferred() async {
        deferredTask = nil
        let clock = ContinuousClock.now
        let due = deferred.filter { $0.value <= clock }.keys
        for target in due { deferred[target] = nil }
        armDeferred()
        await refresh(Set(due))
    }

    private func processEnded(_ pid: Int32) async {
        guard let targets = plan?.processes[pid] else { return }
        await refresh(targets)
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}
