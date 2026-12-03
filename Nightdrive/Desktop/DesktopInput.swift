import UIKit

/// The keyboards for the computer's screen (Nightdrive #4363). It stays the first responder while the screen is shown,
/// so a hardware keyboard's keys go to the computer as they are pressed and let go (pressesBegan: shortcuts, held keys,
/// arrows); the on-screen keyboard is shown only when asked (`softKeyboard`), with a bar of the keys it lacks (Esc,
/// Tab, Ctrl, Alt, ⌘ held for the next key, the arrows). Its text goes as key strokes, a character at a time.
@MainActor
final class DesktopInput: UIView, UIKeyInput {
    weak var connection: DesktopConnection?
    /// The on-screen keyboard went away by itself (its own hide key): the button's state follows
    var softKeyboardChanged: (Bool) -> Void = { _ in }

    /// Keys down from the hardware keyboard, by HID usage: let go with the same keysym they went down with
    private var held: [UIKeyboardHIDUsage: UInt32] = [:]
    /// The bar's modifiers, held for the next key
    private var sticky: Set<UInt32> = []
    private lazy var bar = DesktopKeyBar(input: self)
    private let noKeyboard = UIView(frame: .zero)

    var softKeyboard = false {
        didSet {
            guard softKeyboard != oldValue else { return }
            reloadInputViews()
        }
    }

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { softKeyboard ? nil : noKeyboard }
    override var inputAccessoryView: UIView? { softKeyboard ? bar : nil }

    // Plain keys: nothing changed on the way (a terminal wants what was typed)
    var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
    var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
    var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
    var smartDashesType: UITextSmartDashesType { get { .no } set {} }
    var smartInsertDeleteType: UITextSmartInsertDeleteType { get { .no } set {} }
    var inlinePredictionType: UITextInlinePredictionType { get { .no } set {} }

    var hasText: Bool { true }      // so Delete is always sent, with nothing typed here

    func insertText(_ text: String) {
        #if DEBUG
        NSLog("desktopprobe: insert %@", text.debugDescription)
        #endif
        for scalar in text.unicodeScalars {
            if let k = DesktopKeys.keysym(for: scalar) { stroke(k) }
        }
    }

    func deleteBackward() { stroke(DesktopKeys.backspace) }

    /// A key down and up, with the bar's held modifiers around it
    func stroke(_ keysym: UInt32) {
        guard let connection else { return }
        let mods = sticky.sorted()
        for m in mods { connection.key(m, down: true) }
        connection.key(keysym, down: true)
        connection.key(keysym, down: false)
        for m in mods.reversed() { connection.key(m, down: false) }
        if !sticky.isEmpty {
            sticky.removeAll()
            bar.update(sticky)
        }
    }

    func toggle(_ modifier: UInt32) {
        if sticky.contains(modifier) { sticky.remove(modifier) } else { sticky.insert(modifier) }
        bar.update(sticky)
    }

    func hideSoftKeyboard() {
        softKeyboard = false
        softKeyboardChanged(false)
    }

    // MARK: The hardware keyboard

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let k = DesktopKeys.keysym(for: key), let connection else {
                rest.insert(press)
                continue
            }
            held[key.keyCode] = k
            connection.key(k, down: true)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = letGo(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = letGo(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    private func letGo(_ presses: Set<UIPress>) -> Set<UIPress> {
        var rest = Set<UIPress>()
        for press in presses {
            guard let code = press.key?.keyCode, let k = held.removeValue(forKey: code) else {
                rest.insert(press)
                continue
            }
            connection?.key(k, down: false)
        }
        return rest
    }

    /// Whatever is held is let go (the view leaving, the app going to the back): no key stays down on the computer
    func releaseAll() {
        for k in held.values { connection?.key(k, down: false) }
        held.removeAll()
        sticky.removeAll()
        bar.update(sticky)
    }
}

/// The bar over the on-screen keyboard: the keys a terminal or a desktop needs that it has none of
@MainActor
final class DesktopKeyBar: UIInputView {
    private weak var input: DesktopInput?
    private var modifierButtons: [UInt32: UIButton] = [:]

    init(input: DesktopInput) {
        self.input = input
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        let keys: [(String, UInt32, Bool)] = [
            ("esc", DesktopKeys.escape, false), ("tab", DesktopKeys.tab, false),
            ("ctrl", DesktopKeys.control, true), ("alt", DesktopKeys.alt, true), ("⌘", DesktopKeys.super, true),
            ("←", DesktopKeys.left, false), ("↑", DesktopKeys.up, false), ("↓", DesktopKeys.down, false),
            ("→", DesktopKeys.right, false),
        ]
        for (title, keysym, modifier) in keys {
            let b = button(title) { [weak self] in
                if modifier { self?.input?.toggle(keysym) } else { self?.input?.stroke(keysym) }
            }
            b.accessibilityLabel = "Key \(title)"
            if modifier { modifierButtons[keysym] = b }
            row.addArrangedSubview(b)
        }
        let hide = button("") { [weak self] in self?.input?.hideSoftKeyboard() }
        hide.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hide.accessibilityLabel = "Hide keyboard"
        row.addArrangedSubview(hide)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func button(_ title: String, _ action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }

    /// The held modifiers lit
    func update(_ sticky: Set<UInt32>) {
        for (k, b) in modifierButtons {
            b.configuration?.baseBackgroundColor = sticky.contains(k) ? UIColor(Palette.accent) : nil
            b.configuration?.baseForegroundColor = sticky.contains(k) ? .white : nil
        }
    }
}
