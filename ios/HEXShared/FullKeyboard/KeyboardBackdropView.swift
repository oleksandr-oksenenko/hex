import UIKit

/// Only mounted when `KeyboardsOnScreen.isOverAnother` detects a possible leftover keyboard.
/// Blur hides letters but spreads Apple's emoji colours across Hex. An opaque fill matches
/// the glass over a plain app, at the cost of losing its tint over colourful content.
@MainActor
final class KeyboardBackdropView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = UIColor { traits in
            FullKeyboardPalette.isDark(traits: traits)
                ? UIColor(white: 32 / 255, alpha: 1)
                : UIColor(red: 226 / 255, green: 227 / 255, blue: 232 / 255, alpha: 1)
        }
        // Apple's emoji scroll all the way to the edge, including the glass's 1 pt rim.
        // Round only the top, where the keyboard can start flush with the panel on iOS 27.
        layer.cornerCurve = .circular
        layer.cornerRadius = 26
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
