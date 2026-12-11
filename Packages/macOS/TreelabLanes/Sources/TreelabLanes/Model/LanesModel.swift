import Foundation
public import Observation

/// What the window observes: lab's lanes, read for the sidebar's indicators and the lane banner.
///
/// ```swift
/// let model = LanesModel(service: service)
/// model.start()
/// ```
@MainActor
@Observable
public final class LanesModel {
    /// The last state read from lab.
    public private(set) var state = LanesState()

    private let service: LanesService
    private let locator = LaneLocator()
    private var stateTask: Task<Void, Never>?
    /// The last on-screen state sent, so the service hears each change once.
    private var displayed: Bool?
    /// Sends the on-screen state to the service in order; only the newest waiting one is kept.
    private let displayChanges: AsyncStream<Bool>.Continuation

    /// Creates the model.
    /// - Parameter service: the link to lab's snapshot.
    public init(service: LanesService) {
        self.service = service
        let (changes, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        displayChanges = continuation
        // One reader, so the service hears the changes in the order they were made.
        Task {
            for await shown in changes { await service.setDisplayed(shown) }
        }
    }

    deinit {
        displayChanges.finish()
    }

    /// Says whether the lanes panel is on screen (``LanesDisplayRule``): off screen, the service
    /// publishes nothing; back on screen, it reads lab's files again at once.
    /// - Parameter shown: `true` when a window shows the lanes.
    public func setDisplayed(_ shown: Bool) {
        guard shown != displayed else { return }
        displayed = shown
        displayChanges.yield(shown)
    }

    /// Starts following lab. Calling it again does nothing.
    public func start() {
        guard stateTask == nil else { return }
        let service = self.service
        stateTask = Task { [weak self] in
            let states = await service.states()
            Task { await service.start() }
            for await state in states {
                guard let self else { return }
                self.state = state
            }
        }
    }

    /// The project and lane of a folder.
    /// - Parameter directory: a workspace's or terminal's folder.
    /// - Returns: its location among lab's projects.
    public func location(forDirectory directory: String) -> LaneLocation? {
        locator.locate(directory: directory, in: state.snapshot)
    }
}
