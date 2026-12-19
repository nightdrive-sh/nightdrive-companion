#if DEBUG
import AVFoundation

/// tools/recorder-sim.sh's handle on PhoneRecorder (#5514), in a debug build: `-recorderprobe STEPS` does STEPS at
/// launch, separated by `,`: `record`, `pause`, `resume`, `save`, `rescue`, `wait:S` (seconds), `hang` (waits for the
/// script to kill the app: a recording the app doesn't live to save). After each an NSLog line "recprobe: …" says the
/// state and the recordings' folder: the list's names and lengths, the hidden files and those cut off.
@MainActor
enum DebugRecorderProbe {
    static func run() async {
        guard let steps = UserDefaults.standard.string(forKey: "recorderprobe") else { return }
        let recorder = PhoneRecorder.shared
        recorder.changed = { s in if !s.error.isEmpty { NSLog("recprobe: error %@", s.error) } }
        for step in steps.split(separator: ",").map(String.init) {
            NSLog("recprobe: doing %@", step)
            switch step {
            case "record":
                NSLog("recprobe: permission %d", AVAudioApplication.shared.recordPermission.rawValue)
                await recorder.start()
            case "pause": recorder.pause()
            case "resume": recorder.resume()
            case "save": await recorder.save()
            case "rescue": await recorder.rescue()
            case "hang": NSLog("recprobe: hang"); return
            case _ where step.hasPrefix("wait:"):
                try? await Task.sleep(for: .seconds(Double(step.dropFirst(5)) ?? 1))
            default: NSLog("recprobe: unknown step %@", step)
            }
            NSLog("recprobe: %@ state=%@ %@", step, recorder.state.rawValue, folder())
        }
        NSLog("recprobe: done")
    }

    private static func folder() -> String {
        let copy = RecorderAPI.copy
        let list = copy.list().map { "\($0["name"] ?? "?")=\($0["seconds"] ?? "?")" }
        let fm = FileManager.default
        let hidden = ((try? fm.contentsOfDirectory(atPath: copy.root.path)) ?? []).filter { $0.hasPrefix(".") }
        let cut = (try? fm.contentsOfDirectory(atPath: copy.root.appendingPathComponent("Cut off").path)) ?? []
        return "list=\(list) hidden=\(hidden.sorted()) cutoff=\(cut.sorted())"
    }
}
#endif
