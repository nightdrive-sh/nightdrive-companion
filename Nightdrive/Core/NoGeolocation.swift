import Foundation

/// Takes the location from the page in the web view. Since the app itself may see it (the places, Nightdrive #5791),
/// WebKit would ask the user in the page's name too, with the app's own words for why; the page never needs it (its map
/// asks the app, once for each press: HereScript, #6022), so it is told no before any of its scripts runs, as if the user had refused.
enum NoGeolocation {
    static let script = """
        (() => {
          const no = { code: 1, message: "Nightdrive's page has no location", PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 };
          const refuse = (_, failed) => { if (typeof failed === "function") setTimeout(() => failed(no), 0); };
          const none = Object.freeze({
            getCurrentPosition: refuse,
            watchPosition: (found, failed) => { refuse(found, failed); return 0; },
            clearWatch: () => {},
          });
          Object.defineProperty(Navigator.prototype, "geolocation", { get: () => none, configurable: false });
        })();
        """
}
