import CarPlay
import UIKit

/// CarPlay's scene. It connects when Muskey opens on the car's screen and disconnects when the car goes away.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        MainActor.assumeIsolated {
            CarPlayHub.shared.connect(interfaceController)
        }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        MainActor.assumeIsolated {
            CarPlayHub.shared.disconnect()
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // A Live Activity can only start while the app has a scene in front; the car's screen counts.
        MainActor.assumeIsolated { DashboardActivity.shared.reconcile() }
    }
}

/// The one CarPlay connection and its screens.
@MainActor
final class CarPlayHub {
    static let shared = CarPlayHub()

    private(set) var controller: CarPlayController?

    func connect(_ navigation: CarPlayNavigation) {
        guard let model = AppModel.shared else { return }
        controller?.invalidate()
        let controller = CarPlayController(model: model, navigation: navigation)
        (navigation as? CPInterfaceController)?.delegate = controller
        self.controller = controller
        controller.start()
        DashboardActivity.shared.carPlayConnected()
    }

    func disconnect() {
        controller?.invalidate()
        controller = nil
        DashboardActivity.shared.carPlayDisconnected()
    }

    func playerChanged(_ model: AppModel) {
        controller?.playerChanged()
    }
}
