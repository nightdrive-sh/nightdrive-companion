import UIKit

/// The page's side of the speech bridge, put in the page before its own scripts run: `window.nightdrive`, with a
/// `SpeechRecognition` that has the Web Speech API's shape (lang, continuous, interimResults, start, stop, abort,
/// onstart, onresult, onerror, onend), so web/speech.js takes it in place of the browser's own without other changes.
/// Its words come from Dictation, through the message handler `nightdriveSpeech` (SpeechBridge).
///
/// Version 2 (#3173): `device` (iPad, iPhone), a recognition's `remote` (the computer listens through it: the app shows
/// MicrophoneBanner), and `microphone(wanted)`, the page saying whether the computer wants this device as its
/// microphone (RemoteMicrophone keeps the screen on then, while charging).
///
/// Version 3 (#4070): `settings()`, the page opening the app's computers and Hub (PlacesView), from its host name.
///
/// Version 4 (Nightdrive #4214): nothing new to call: a page load (its own Reload) brings the computer's new files into
/// the app's copy first (AppScheme, ComputerLink.fresh), so the page's "New version available" can simply reload.
///
/// Version 5 (Nightdrive #4363): `desktop()`, the page's Desktop card opening the app's view of the computer's screen (DesktopView).
///
/// Version 6 (Nightdrive #5511): `recorder`, the app's own recorder (PhoneRecorder) for the Recorder view: `start()`,
/// `pause()`, `resume()`, `save()`, `look()`, posted to `nightdriveRecorder` (RecorderBridge); its state comes back as
/// the window's `nightdrive-recorder` event.
///
/// Version 7 (Nightdrive #5731): `awake(on)`, the page keeping the screen on (Studio's Control; ScreenAwake). A page that
/// loads starts without it: the one before may have gone with it on.
///
/// Version 8 (Nightdrive #5741): `podcasts`, the app's own podcast player (PodcastPlayer) for the Podcasts view: `play(id)`,
/// `resume()`, `pause()`, `toggle()`, `seek(to)`, `skip(by)`, `look()`, posted to `nightdrivePodcasts` (PodcastsBridge); its
/// state comes back as the window's `nightdrive-podcasts` event.
///
/// Version 9 (Nightdrive #6022): `here`, where the device is for the Maps view (HereScript, HereBridge): `ask()`, a promise,
/// and `settings()`, the app's page in iOS's Settings.
///
/// The contract is Nightdrive's config/companion/protocol.md › The app; change both together.
enum SpeechBridgeScript {
    /// What the page can tell the app apart by; a later bridge gives a higher number
    static let version = 9

    @MainActor static var source: String { """
    (() => {
      if (window.nightdrive?.SpeechRecognition) return;
      const handler = window.webkit?.messageHandlers?.nightdriveSpeech;
      if (!handler) return;
      const live = new Map();     // id → recognition, until its end
      let next = 1;

      class SpeechRecognition {
        constructor() {
          this.lang = "";
          this.continuous = false;
          this.interimResults = false;
          this.remote = false;
          this.onstart = this.onresult = this.onerror = this.onend = null;
          this._id = 0;
        }
        start() {
          if (this._id) throw new DOMException("already started", "InvalidStateError");
          this._id = next++;
          live.set(this._id, this);
          handler.postMessage({ id: this._id, op: "start", lang: this.lang || navigator.language || "",
                                remote: this.remote === true });
        }
        stop() { if (this._id) handler.postMessage({ id: this._id, op: "stop" }); }
        abort() { if (this._id) handler.postMessage({ id: this._id, op: "abort" }); }
      }

      // The app's events, by id: start, result (the words so far, whole), error, end (last, once)
      const event = ({ id, type, text = "", final = false, error = "" }) => {
        const r = live.get(id);
        if (!r) return;
        if (type === "result") {
          const result = [{ transcript: text, confidence: 1 }];
          result.isFinal = final;
          if (final || r.interimResults) r.onresult?.({ resultIndex: 0, results: [result] });
        } else if (type === "error") {
          r.onerror?.({ error });
        } else if (type === "start") {
          r.onstart?.({});
        } else if (type === "end") {
          live.delete(id);
          r._id = 0;
          r.onend?.({});
        }
      };

      const microphone = wanted => handler.postMessage({ id: 0, op: "microphone", wanted: wanted === true });
      const settings = () => handler.postMessage({ id: 0, op: "settings" });
      const desktop = () => handler.postMessage({ id: 0, op: "desktop" });
      const awake = on => handler.postMessage({ id: 0, op: "awake", on: on === true });
      awake(false);
      const rec = window.webkit?.messageHandlers?.nightdriveRecorder;
      const say = op => () => rec?.postMessage({ op });
      const recorder = rec ? Object.freeze({ start: say("start"), pause: say("pause"), resume: say("resume"),
                                             save: say("save"), look: say("look") }) : undefined;

      const pod = window.webkit?.messageHandlers?.nightdrivePodcasts;
      const tell = (op, more) => pod?.postMessage({ op, ...more });
      const podcasts = pod ? Object.freeze({ play: id => tell("play", { id: String(id) }), resume: () => tell("resume"),
                                             pause: () => tell("pause"), toggle: () => tell("toggle"), look: () => tell("look"),
                                             seek: to => tell("seek", { to: Number(to) || 0 }),
                                             skip: by => tell("skip", { by: Number(by) || 0 }) }) : undefined;

      const { here, answer } = \(HereScript.source);
      window.nightdrive = Object.freeze({ app: "ios", version: \(version), device: \(deviceJSON),
                                          SpeechRecognition, microphone, settings, desktop, awake, recorder, podcasts, here,
                                          _speech: event, _here: answer });
    })();
    """ }

    /// The device's kind as a JS string: "iPad" or "iPhone" (UIDevice's model, never the user's own name for it)
    @MainActor private static var deviceJSON: String {
        let model = UIDevice.current.model.filter { $0.isLetter || $0.isNumber || $0 == " " }
        return "\"\(model)\""
    }
}
