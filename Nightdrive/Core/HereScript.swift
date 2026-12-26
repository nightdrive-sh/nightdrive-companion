import Foundation

/// The page's side of "where I am" (Nightdrive #6022, protocol.md › The app, bridge 9): `window.nightdrive.here`, whose
/// `ask()` is a promise of `{ lat, lon, accuracy, precise }` or `{ error }`, and `settings()`, which opens the app's page in
/// iOS's Settings. HereBridge answers. A JavaScript expression, `{ here, answer }`, that SpeechBridgeScript puts in the page.
///
/// It isn't navigator.geolocation, which stays taken away (NoGeolocation): iOS would ask in the page's name, and any script
/// of the page could follow the device.
enum HereScript {
    static let handlerName = "nightdriveHere"

    static let source = """
        (() => {
          const handler = window.webkit?.messageHandlers?.\(handlerName);
          if (!handler) return {};
          const waiting = new Map();      // id → its promise's end
          let last = 0;
          const here = Object.freeze({
            ask: () => new Promise(done => { waiting.set(++last, done); handler.postMessage({ id: last, op: "ask" }); }),
            settings: () => { handler.postMessage({ id: 0, op: "settings" }); },
          });
          const answer = ({ id, ...said }) => { const done = waiting.get(id); waiting.delete(id); done?.(said); };
          return { here, answer };
        })()
        """
}
