import Foundation
public import TreelabLanes

/// The texts of the lane banner and the sidebar's indicators, localized from the package catalog (French with "tu", and
/// English; the other required languages are in the catalog too).
public struct LanesText: Sendable {
    /// Creates the text source.
    public init() {}

    /// "3 travaillent".
    public func working(_ count: Int) -> String {
        String(localized: "treelab.lanes.count.working", defaultValue: "\(count) working", bundle: .module)
    }

    /// "5 t'attendent".
    public func waiting(_ count: Int) -> String {
        String(localized: "treelab.lanes.count.waiting", defaultValue: "\(count) waiting for you", bundle: .module)
    }

    /// "2 arrêtées".
    public func stopped(_ count: Int) -> String {
        String(localized: "treelab.lanes.count.stopped", defaultValue: "\(count) stopped", bundle: .module)
    }

    /// The name of a status, for the banner.
    public func status(_ status: LaneStatus) -> String {
        switch status {
        case .waitingForYou: String(localized: "treelab.lanes.status.waiting", defaultValue: "waiting for you", bundle: .module)
        case .working: String(localized: "treelab.lanes.status.working", defaultValue: "working", bundle: .module)
        case .stopped: String(localized: "treelab.lanes.status.stopped", defaultValue: "stopped", bundle: .module)
        case .offCounter: String(localized: "treelab.lanes.status.offCounter", defaultValue: "outside the counter", bundle: .module)
        }
    }
}
