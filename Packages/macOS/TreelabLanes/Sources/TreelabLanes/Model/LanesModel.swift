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

    /// Creates the model.
    /// - Parameter service: the link to lab's snapshot.
    public init(service: LanesService) {
        self.service = service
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
