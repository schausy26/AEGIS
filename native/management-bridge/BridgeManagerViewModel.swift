import Combine
import Foundation

enum ManagerPage: String, CaseIterable, Identifiable {
    case overview
    case diagnostics
    case services
    case activity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .diagnostics: return "Diagnostics"
        case .services: return "Services"
        case .activity: return "Activity"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .diagnostics: return "stethoscope"
        case .services: return "gearshape.2"
        case .activity: return "clock.arrow.circlepath"
        }
    }
}

final class ManagerPageState: ObservableObject {
    @Published var page: ManagerPage

    init(_ page: ManagerPage = .overview) {
        self.page = page
    }
}

final class ManagerViewModel: ObservableObject {
    @Published var snapshot: ManagerSnapshot
    let session: BridgeManagerSession
    let navigation: ManagerPageState

    init(
        session: BridgeManagerSession,
        initial: ManagerSnapshot = ManagerSnapshot(),
        navigation: ManagerPageState = ManagerPageState()
    ) {
        self.session = session
        self.navigation = navigation
        self.snapshot = initial
        session.onUpdate = { [weak self] snapshot in
            DispatchQueue.main.async {
                self?.applySnapshot(snapshot)
            }
        }
    }

    func applySnapshot(_ snapshot: ManagerSnapshot) {
        self.snapshot = snapshot
    }

    func start() { session.start() }
    func stop() { session.stop() }
    func refresh() { session.refreshNow() }
    func runDiagnostic(_ operation: BridgeOperation) { session.runDiagnostic(operation) }
    func attemptService(_ action: ServiceAction, service: ApprovedService) {
        session.attemptService(action, service: service)
    }
}
