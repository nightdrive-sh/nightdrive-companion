import SwiftUI
import UIKit

/// The computer's screen as the connection draws it (Nightdrive #4363), and touch as its pointer:
/// - a tap clicks there; two taps quickly are a double click on the computer, as they come
/// - a tap with two fingers is a right click; two fingers moved scroll (natural, as on the iPad)
/// - press and hold, then move: a drag with the button down
/// - pinch zooms, one finger moves around the zoomed screen; a mouse or trackpad moves the pointer as it goes
/// The picture's own pixels are the content's points, so a touch's place in it is the computer's coordinate.
struct DesktopScreen: UIViewRepresentable {
    let connection: DesktopConnection
    let softKeyboard: Bool
    let softKeyboardChanged: (Bool) -> Void

    func makeUIView(context: Context) -> DesktopScreenView {
        let view = DesktopScreenView(connection: connection)
        view.input.softKeyboardChanged = softKeyboardChanged
        return view
    }

    func updateUIView(_ view: DesktopScreenView, context: Context) {
        view.input.softKeyboardChanged = softKeyboardChanged
        view.input.softKeyboard = softKeyboard
    }

    static func dismantleUIView(_ view: DesktopScreenView, coordinator: ()) {
        view.input.releaseAll()
        view.input.resignFirstResponder()
    }
}

@MainActor
final class DesktopScreenView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let input = DesktopInput()
    private let connection: DesktopConnection
    private let scroll = UIScrollView()
    private let picture = UIView()
    private var shown = CGSize.zero
    private var scrolled = CGPoint.zero      // two fingers' way not yet sent as wheel steps
    private var dragging = false
    private weak var pinch: UIPinchGestureRecognizer?

    /// Points of two fingers' movement per wheel step
    private static let wheelStep: CGFloat = 24

    init(connection: DesktopConnection) {
        self.connection = connection
        super.init(frame: .zero)
        backgroundColor = .black
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.bouncesZoom = true
        scroll.panGestureRecognizer.maximumNumberOfTouches = 1     // two fingers are the computer's scroll
        scroll.addSubview(picture)
        addSubview(scroll)
        addSubview(input)
        picture.layer.contentsGravity = .resize
        picture.layer.magnificationFilter = .linear
        picture.accessibilityIdentifier = "desktop.screen"
        picture.isAccessibilityElement = true
        picture.accessibilityLabel = "The computer's screen"
        addGestures()
        connection.frame = { [weak self] image in self?.show(image) }
        if let image = connection.image { show(image) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The keys go to the computer while the screen is shown (the on-screen keyboard only when asked)
        if window != nil { input.connection = connection; input.becomeFirstResponder() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        fit(keepZoom: true)
    }

    // MARK: The picture

    private func show(_ image: CGImage) {
        let size = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer.contents = image
        CATransaction.commit()
        if size != shown {
            shown = size
            scroll.zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: size)
            scroll.contentSize = size
            fit(keepZoom: false)
        }
    }

    /// The whole screen fits at the smallest zoom; up to 4× a computer pixel per point
    private func fit(keepZoom: Bool) {
        guard shown.width > 0, bounds.width > 0 else { return }
        let whole = min(bounds.width / shown.width, bounds.height / shown.height)
        let atWhole = abs(scroll.zoomScale - scroll.minimumZoomScale) < 0.001
        scroll.minimumZoomScale = whole
        scroll.maximumZoomScale = max(whole, 4 / max(window?.screen.scale ?? 2, 1))
        if !keepZoom || atWhole || scroll.zoomScale < whole { scroll.zoomScale = whole }
        center()
    }

    /// A screen smaller than the view sits in its middle
    private func center() {
        let w = picture.frame.width, h = picture.frame.height
        let x = max((bounds.width - w) / 2, 0), y = max((bounds.height - h) / 2, 0)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    // MARK: Touch as the pointer

    private func addGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.buttonMaskRequired = .primary
        let secondary = UITapGestureRecognizer(target: self, action: #selector(rightClicked(_:)))
        secondary.buttonMaskRequired = .secondary      // a mouse's or trackpad's right button
        let twoTap = UITapGestureRecognizer(target: self, action: #selector(rightClicked(_:)))
        twoTap.numberOfTouchesRequired = 2
        let twoPan = UIPanGestureRecognizer(target: self, action: #selector(scrolledWithTwo(_:)))
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2
        twoPan.allowedScrollTypesMask = .continuous    // a trackpad's two fingers scroll too
        twoPan.delegate = self
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.35
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        for g in [tap, secondary, twoTap, twoPan, hold, hover] as [UIGestureRecognizer] { picture.addGestureRecognizer(g) }
        pinch = scroll.pinchGestureRecognizer
    }

    // Two fingers scroll and pinch at once; a pinch that zooms doesn't scroll (scrolledWithTwo)
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === pinch
    }

    private func point(_ g: UIGestureRecognizer) -> CGPoint { g.location(in: picture) }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        connection.click(.left, at: point(g))
    }

    @objc private func rightClicked(_ g: UITapGestureRecognizer) {
        connection.click(.right, at: point(g))
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        if g.state == .changed || g.state == .began { connection.move(to: point(g)) }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        let p = point(g)
        switch g.state {
        case .began:
            // The zoomed screen stops moving under the finger: this is the computer's drag now
            scroll.panGestureRecognizer.isEnabled = false
            scroll.panGestureRecognizer.isEnabled = true
            dragging = true
            connection.move(to: p)
            connection.press(.left, at: p)
        case .changed:
            connection.move(to: p)
        case .ended, .cancelled, .failed:
            if dragging { connection.release(.left, at: p) }
            dragging = false
        default: break
        }
    }

    @objc private func scrolledWithTwo(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            scrolled = .zero
        case .changed:
            if let pinch, pinch.state == .changed, abs(pinch.scale - 1) > 0.08 { return }   // zooming
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            scrolled.x += t.x
            scrolled.y += t.y
            let p = point(g)
            // Fingers up move the content up: the wheel turns down
            let down = Int(-scrolled.y / Self.wheelStep), right = Int(-scrolled.x / Self.wheelStep)
            if down != 0 {
                connection.scroll(down > 0 ? .down : .up, at: p, steps: abs(down))
                scrolled.y += CGFloat(down) * Self.wheelStep
            }
            if right != 0 {
                connection.scroll(right > 0 ? .right : .left, at: p, steps: abs(right))
                scrolled.x += CGFloat(right) * Self.wheelStep
            }
        default:
            scrolled = .zero
        }
    }
}
