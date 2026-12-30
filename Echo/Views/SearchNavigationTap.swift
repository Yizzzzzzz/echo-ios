import SwiftUI
import UIKit

/// The system large title lives outside SearchView's SwiftUI content.
struct SearchNavigationTap: UIViewControllerRepresentable {
    let dismissKeyboard: (() -> Void)?

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.dismissKeyboard = dismissKeyboard
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.dismissKeyboard = nil
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var dismissKeyboard: (() -> Void)? {
            didSet { updateRegistration() }
        }
        private var visible = false
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(didTap))

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            updateRegistration()
        }

        override func viewWillDisappear(_ animated: Bool) {
            visible = false
            updateRegistration()
            super.viewWillDisappear(animated)
        }

        private func updateRegistration() {
            guard visible, dismissKeyboard != nil, let bar = navigationController?.navigationBar else {
                tap.view?.removeGestureRecognizer(tap)
                return
            }
            guard tap.view !== bar else { return }
            tap.cancelsTouchesInView = false
            tap.delegate = self
            bar.addGestureRecognizer(tap)
        }

        @objc private func didTap() {
            dismissKeyboard?()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let bar = gestureRecognizer.view else { return false }
            return Self.isTitleOrBackground(touch.view, in: bar)
        }

        static func isTitleOrBackground(_ hit: UIView?, in bar: UIView) -> Bool {
            var current = hit
            while let view = current {
                if view === bar { return true }
                if view is UIControl || view is UITextInput ||
                    view.accessibilityTraits.contains(.button) || view.accessibilityTraits.contains(.link) {
                    return false
                }
                current = view.superview
            }
            return false
        }
    }
}
