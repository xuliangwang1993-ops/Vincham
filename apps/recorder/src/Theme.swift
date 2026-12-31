import UIKit

enum Theme {
    static let bg = UIColor(red: 0.043, green: 0.047, blue: 0.055, alpha: 1)
    static let card = UIColor(red: 0.086, green: 0.094, blue: 0.110, alpha: 1)
    static let cardHi = UIColor(red: 0.125, green: 0.137, blue: 0.160, alpha: 1)
    static let cardBorder = UIColor(white: 1.0, alpha: 0.085)
    static let text = UIColor.white
    static let sub = UIColor(white: 0.64, alpha: 1)
    static let faint = UIColor(white: 0.40, alpha: 1)
    static let line = UIColor(white: 1.0, alpha: 0.12)
    static let jade = UIColor(red: 0.47, green: 0.85, blue: 0.72, alpha: 1)
    static let danger = UIColor(red: 0.95, green: 0.42, blue: 0.42, alpha: 1)
    static let tsAccent = UIColor(red: 0.73, green: 0.62, blue: 0.36, alpha: 1)
}

func vLabel(_ text: String, _ font: UIFont, _ color: UIColor = Theme.text) -> UILabel {
    let l = UILabel()
    l.text = text
    l.font = font
    l.textColor = color
    l.numberOfLines = 0
    l.translatesAutoresizingMaskIntoConstraints = false
    return l
}

func vIcon(_ name: String, size: CGFloat, color: UIColor = Theme.text, weight: UIImage.SymbolWeight = .regular) -> UIImageView {
    let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
    let iv = UIImageView(image: UIImage(systemName: name, withConfiguration: cfg))
    iv.tintColor = color
    iv.contentMode = .scaleAspectFit
    iv.translatesAutoresizingMaskIntoConstraints = false
    return iv
}

func vCard(radius: CGFloat = 16) -> UIView {
    let v = UIView()
    v.backgroundColor = Theme.card
    v.layer.cornerRadius = radius
    v.layer.borderWidth = 1
    v.layer.borderColor = Theme.cardBorder.cgColor
    v.translatesAutoresizingMaskIntoConstraints = false
    return v
}

func vStack(_ axis: NSLayoutConstraint.Axis, spacing: CGFloat = 8) -> UIStackView {
    let s = UIStackView()
    s.axis = axis
    s.spacing = spacing
    s.translatesAutoresizingMaskIntoConstraints = false
    return s
}

func vButton(_ title: String, font: UIFont = .systemFont(ofSize: 15, weight: .semibold), color: UIColor = Theme.text, bg: UIColor = .clear) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    b.setTitleColor(color, for: .normal)
    b.titleLabel?.font = font
    b.backgroundColor = bg
    b.layer.cornerRadius = 12
    b.translatesAutoresizingMaskIntoConstraints = false
    return b
}
