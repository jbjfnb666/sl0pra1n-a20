import UIKit

enum WTTheme {
    static let bg = UIColor(red: 0.022, green: 0.032, blue: 0.075, alpha: 1)
    static let panel = UIColor(red: 0.050, green: 0.075, blue: 0.160, alpha: 1)
    static let field = UIColor(red: 0.028, green: 0.042, blue: 0.095, alpha: 1)
    static let console = UIColor(red: 0.012, green: 0.024, blue: 0.060, alpha: 1)
    static let text = UIColor(red: 0.91, green: 0.93, blue: 0.99, alpha: 1)
    static let muted = UIColor(red: 0.55, green: 0.61, blue: 0.76, alpha: 1)
    static let dim = UIColor(red: 0.40, green: 0.46, blue: 0.62, alpha: 1)
    static let line = UIColor(red: 0.32, green: 0.42, blue: 0.78, alpha: 0.32)
    static let gold = UIColor(red: 0.96, green: 0.73, blue: 0.26, alpha: 1)
    static let cyan = UIColor(red: 0.37, green: 0.90, blue: 1.0, alpha: 1)
    static let green = UIColor(red: 0.26, green: 0.88, blue: 0.61, alpha: 1)
    static let red = UIColor(red: 1.0, green: 0.36, blue: 0.45, alpha: 1)
    static let orange = UIColor(red: 1.0, green: 0.66, blue: 0.30, alpha: 1)
    static let purple = UIColor(red: 0.73, green: 0.59, blue: 1.0, alpha: 1)

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func label(_ text: String = "", size: CGFloat = 13, color: UIColor = WTTheme.text,
                      mono: Bool = false, lines: Int = 0) -> UILabel {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.text = text
        l.textColor = color
        l.numberOfLines = lines
        l.font = mono ? WTTheme.mono(size) : UIFont.systemFont(ofSize: size, weight: .regular)
        return l
    }

    static func smallButton(_ title: String, color: UIColor = WTTheme.field,
                            textColor: UIColor = WTTheme.text) -> UIButton {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseBackgroundColor = color
        cfg.baseForegroundColor = textColor
        cfg.cornerStyle = .medium
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        let b = UIButton(configuration: cfg)
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    static func chipButton(_ title: String) -> UIButton {
        return smallButton(title, color: UIColor(red: 0.37, green: 0.90, blue: 1.0, alpha: 0.10),
                           textColor: WTTheme.cyan)
    }

    static func fieldBox(_ placeholder: String = "") -> UITextField {
        let f = UITextField()
        f.translatesAutoresizingMaskIntoConstraints = false
        f.backgroundColor = WTTheme.field
        f.textColor = WTTheme.text
        f.tintColor = WTTheme.cyan
        f.font = WTTheme.mono(12.5)
        f.attributedPlaceholder = NSAttributedString(string: placeholder,
                                                     attributes: [.foregroundColor: WTTheme.dim])
        f.layer.cornerRadius = 9
        f.layer.borderWidth = 1
        f.layer.borderColor = WTTheme.line.cgColor
        f.autocapitalizationType = .none
        f.autocorrectionType = .no
        f.spellCheckingType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 9, height: 1))
        f.leftViewMode = .always
        f.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        return f
    }

    static func textView(height: CGFloat = 120, editable: Bool = true) -> UITextView {
        let tv = UITextView()
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = WTTheme.console
        tv.textColor = WTTheme.text
        tv.tintColor = WTTheme.cyan
        tv.font = WTTheme.mono(12.5)
        tv.layer.cornerRadius = 10
        tv.layer.borderWidth = 1
        tv.layer.borderColor = WTTheme.line.cgColor
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        tv.isEditable = editable
        tv.isSelectable = true
        tv.autocapitalizationType = .none
        tv.autocorrectionType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.spellCheckingType = .no
        tv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return tv
    }

    /// One rounded card with a small uppercase title and an inner vertical stack.
    static func card(_ title: String, _ views: [UIView]) -> UIView {
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.backgroundColor = WTTheme.panel
        box.layer.cornerRadius = 14
        box.layer.borderWidth = 1
        box.layer.borderColor = WTTheme.line.cgColor

        let head = UILabel()
        head.translatesAutoresizingMaskIntoConstraints = false
        head.text = title
        head.textColor = WTTheme.muted
        head.font = UIFont.systemFont(ofSize: 11, weight: .bold)
        head.numberOfLines = 1

        let stack = UIStackView(arrangedSubviews: views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .fill

        box.addSubview(head)
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            head.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 13),
            head.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -13),
            stack.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12)
        ])
        return box
    }

    static func row(_ views: [UIView], spacing: CGFloat = 8, distribution: UIStackView.Distribution = .fill) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.translatesAutoresizingMaskIntoConstraints = false
        s.axis = .horizontal
        s.spacing = spacing
        s.alignment = .fill
        s.distribution = distribution
        return s
    }

    static func vstack(_ views: [UIView], spacing: CGFloat = 8) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.translatesAutoresizingMaskIntoConstraints = false
        s.axis = .vertical
        s.spacing = spacing
        s.alignment = .fill
        return s
    }

    static func chipRow(_ items: [(String, () -> Void)]) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 7
        for (i, item) in items.enumerated() {
            let b = chipButton(item.0)
            b.tag = i
            b.addAction(UIAction { _ in item.1() }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 34)
        ])
        return scroll
    }
}
