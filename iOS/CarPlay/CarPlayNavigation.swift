import CarPlay
import UIKit

/// The part of CPInterfaceController that Muskey's CarPlay screens use. The controller talks to this instead of the
/// class, so unit tests and the mock app drive the same code without a car: the iOS Simulator can't show CarPlay.
@MainActor
protocol CarPlayNavigation: AnyObject {
    var templates: [CPTemplate] { get }
    var topTemplate: CPTemplate? { get }
    var carTraitCollection: UITraitCollection { get }
    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?)
    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?)
    func popTemplate(animated: Bool, completion: ((Bool, (any Error)?) -> Void)?)
    func pop(to targetTemplate: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?)
}

extension CPInterfaceController: CarPlayNavigation {}

/// A template stack with no car screen behind it, for unit tests and the `--mock` app.
@MainActor
final class OffscreenCarPlayNavigation: CarPlayNavigation {
    private(set) var templates: [CPTemplate] = []
    var topTemplate: CPTemplate? { templates.last }
    let carTraitCollection = UITraitCollection { traits in
        traits.displayScale = 2
        traits.userInterfaceStyle = .dark
    }

    /// Called after every push or pop, with the stack.
    var onChange: (([CPTemplate]) -> Void)?

    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?) {
        templates = [rootTemplate]
        onChange?(templates)
        completion?(true, nil)
    }

    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?) {
        templates.append(templateToPush)
        onChange?(templates)
        completion?(true, nil)
    }

    func popTemplate(animated: Bool, completion: ((Bool, (any Error)?) -> Void)?) {
        if templates.count > 1 { templates.removeLast() }
        onChange?(templates)
        completion?(true, nil)
    }

    func pop(to targetTemplate: CPTemplate, animated: Bool, completion: ((Bool, (any Error)?) -> Void)?) {
        if let i = templates.firstIndex(where: { $0 === targetTemplate }) { templates.removeSubrange((i + 1)...) }
        onChange?(templates)
        completion?(true, nil)
    }
}
