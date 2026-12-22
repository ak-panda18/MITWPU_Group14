import UIKit
import SwiftUI
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AksharApp", category: "ParentalGateManager")

/// Centralized coordinator for Aksharr's mandatory Kids Category parental gate.
///
/// Key invariants:
/// - Always active and **cannot be disabled** by any setting, toggle, or PIN state.
/// - Completely independent from the optional Analytics Lock PIN.
/// - Generates a fresh, single-use challenge for every protected action (no global
///   `isParentVerified` bypass flag).
/// - Serializes presentation to prevent rapid-tap or concurrent-request race conditions.
@MainActor
final class ParentalGateManager {

    static let shared = ParentalGateManager()

    /// Tracks whether a parental gate is currently presented or being presented.
    private(set) var isPresentingGate: Bool = false

    /// Weak reference to the active gate view controller for lifecycle recovery.
    private weak var activeGateController: ParentalGateViewController?

    /// Challenge factory (injectable for deterministic unit testing).
    private let challengeProvider: (ParentalGateChallenge?) -> ParentalGateChallenge

    /// URL opener closure (injectable for unit testing without launching Safari).
    private let urlOpener: (URL, @escaping (Bool) -> Void) -> Void

    init(
        challengeProvider: ((ParentalGateChallenge?) -> ParentalGateChallenge)? = nil,
        urlOpener: ((URL, @escaping (Bool) -> Void) -> Void)? = nil
    ) {
        self.challengeProvider = challengeProvider ?? { ParentalGateChallenge.generate(excluding: $0) }
        self.urlOpener = urlOpener ?? { url, completion in
            UIApplication.shared.open(url, options: [:]) { opened in
                Task { @MainActor in
                    completion(opened)
                }
            }
        }
    }

    // MARK: - Core Authorization

    /// Presents a fresh mandatory parental gate before executing a protected action.
    ///
    /// - Parameters:
    ///   - action: The protected action being requested.
    ///   - presenter: The view controller from which to present the gate.
    ///   - completion: Called once on the main actor with `true` ONLY if the adult
    ///     successfully solves the fresh challenge; `false` on cancel, dismissal,
    ///     backgrounding, or concurrent duplicate requests.
    func authorize(
        action: ParentalGateAction,
        from presenter: UIViewController,
        completion: @escaping (Bool) -> Void
    ) {
        // Recover cleanly if a previously presented gate was deallocated unexpectedly.
        if isPresentingGate && activeGateController == nil {
            isPresentingGate = false
        }

        // Reject rapid double-taps or concurrent requests so nothing can bypass or queue behind the gate.
        guard !isPresentingGate else {
            logger.debug("ParentalGateManager: rejected concurrent gate request for \(action.displayTitle, privacy: .public)")
            completion(false)
            return
        }

        let host = topPresenter(startingFrom: presenter)
        guard host.view.window != nil, host.presentedViewController == nil else {
            logger.warning("ParentalGateManager: unable to present gate cleanly for \(action.displayTitle, privacy: .public)")
            completion(false)
            return
        }

        isPresentingGate = true
        var didInvokeCompletion = false

        let finish: (Bool) -> Void = { [weak self] authorized in
            guard !didInvokeCompletion else { return }
            didInvokeCompletion = true
            self?.isPresentingGate = false
            self?.activeGateController = nil
            completion(authorized)
        }

        let gateVC = ParentalGateViewController(
            action: action,
            challengeProvider: challengeProvider
        ) { result in
            switch result {
            case .authorized:
                logger.info("ParentalGateManager: authorized action \(action.displayTitle, privacy: .public)")
                finish(true)
            case .cancelled:
                logger.info("ParentalGateManager: cancelled action \(action.displayTitle, privacy: .public)")
                finish(false)
            }
        }

        activeGateController = gateVC
        host.present(gateVC, animated: true)
    }

    /// Convenience overload for SwiftUI views or callers without a direct UIViewController reference.
    func authorizeFromActiveWindow(
        action: ParentalGateAction,
        completion: @escaping (Bool) -> Void
    ) {
        guard let presenter = Self.topMostViewController() else {
            logger.warning("ParentalGateManager: no active window presenter found for \(action.displayTitle, privacy: .public)")
            completion(false)
            return
        }
        authorize(action: action, from: presenter, completion: completion)
    }

    // MARK: - Centralized Protected External Navigation

    /// Opens an external URL ONLY after the user completes a fresh mandatory parental gate.
    ///
    /// All external links (website, support, privacy policy, mailto, tel, App Store, etc.)
    /// MUST route through this helper rather than calling `UIApplication.shared.open` directly.
    func openExternalURL(
        _ url: URL,
        from presenter: UIViewController,
        title: String? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        authorize(action: .externalLink(title: title, url: url), from: presenter) { [weak self] authorized in
            guard authorized, let self else {
                completion?(false)
                return
            }
            self.urlOpener(url) { opened in
                completion?(opened)
            }
        }
    }

    /// SwiftUI-friendly external URL opener that presents the mandatory parental gate
    /// over the active window before opening the URL.
    func openExternalURLFromActiveWindow(
        _ url: URL,
        title: String? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let presenter = Self.topMostViewController() else {
            completion?(false)
            return
        }
        openExternalURL(url, from: presenter, title: title, completion: completion)
    }

    // MARK: - Presenter Resolution

    private func topPresenter(startingFrom presenter: UIViewController) -> UIViewController {
        var current = presenter
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow })
            ?? scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })
            ?? scenes.flatMap(\.windows).first

        guard var top = keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

// MARK: - SwiftUI Helper
extension View {
    /// Triggers a protected action from a SwiftUI view only after passing
    /// the mandatory, non-disableable parental gate.
    func performParentallyGatedAction(
        _ action: ParentalGateAction,
        onAuthorized: @escaping () -> Void
    ) {
        ParentalGateManager.shared.authorizeFromActiveWindow(action: action) { authorized in
            if authorized {
                onAuthorized()
            }
        }
    }
}
