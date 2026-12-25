import UIKit
import WebKit

/// A tap on the status bar, told to the page (Nightdrive #5971), which scrolls what is in view to its start
/// (web/totop.js). iOS scrolls only a scroll view of the app's own that is off its top, and never the boxes inside a web
/// page (WebKit leaves them out), where every view of Companion scrolls. So invisible scroll views lie under the page,
/// each a point off its top: iOS asks one of them whether it may scroll to the top at a tap, which is the tap told.
/// It says no, so it is asked again at the next.
///
/// On an iPad iOS asks the one under the finger, so there is a row of them, and the one asked tells where across the page
/// the tap was: the page scrolls the column there. On an iPhone it asks none when there is more than one: one, no place.
@MainActor
final class TopTap: UIView, UIScrollViewDelegate {
    private static let columns = 24
    private weak var web: WKWebView?
    private let strips: [UIScrollView]

    init(under web: WKWebView) {
        self.web = web
        let count = UIDevice.current.userInterfaceIdiom == .pad ? Self.columns : 1
        strips = (0..<count).map { _ in UIScrollView() }
        super.init(frame: web.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityElementsHidden = true
        for strip in strips {
            strip.contentInsetAdjustmentBehavior = .never
            strip.showsVerticalScrollIndicator = false
            strip.scrollsToTop = true
            strip.delegate = self
            addSubview(strip)
        }
        // The page's own never scrolls: left on, it would be one more for iOS to ask
        web.scrollView.scrollsToTop = false
        web.insertSubview(self, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width / CGFloat(strips.count)
        for (i, strip) in strips.enumerated() {
            strip.frame = CGRect(x: CGFloat(i) * width, y: 0, width: width, height: bounds.height)
            strip.contentSize = CGSize(width: width, height: bounds.height + 10)
            strip.contentOffset = CGPoint(x: 0, y: 1)
        }
    }

    func scrollViewShouldScrollToTop(_ strip: UIScrollView) -> Bool {
        // The page is as wide as the view and never zoomed (its viewport), so a point is its px
        let x = strips.count > 1 ? "\(Int(strip.frame.midX))" : "null"
        web?.evaluateJavaScript("dispatchEvent(new CustomEvent('nightdrive-top', { detail: { x: \(x) } }))",
                                completionHandler: nil)
        return false
    }
}
