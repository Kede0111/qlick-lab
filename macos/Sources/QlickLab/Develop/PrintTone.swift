// Qlick Lab — GPL-3.0-only.
import Foundation

/// Develop's Tone on the print (`print_render.tone`, the engine's `print_tone`): as at the enlarger, Contrast is
/// the paper's grade and Brightness, Shadows and Highlights move the print's lightness, between paper black and
/// paper white. On the scene, Tone is Prep's, before the film. The render reads only the mode's own controls; both
/// keep their values.
enum PrintTone {
    static let mode = "print_render.tone.mode"
    static let contrast = "print_render.tone.contrast"
    static let brightness = "print_render.tone.brightness"
    static let shadows = "print_render.tone.shadows"
    static let highlights = "print_render.tone.highlights"
    static let autoContrast = "print_render.tone.auto_contrast"
    static let autoBrightness = "print_render.tone.auto_brightness"
    static let scene = "scene", print = "print"
    static let paths = [mode, contrast, brightness, shadows, highlights, autoContrast, autoBrightness]

    /// Tone works on the print: asked for, and there is one (a film scanned as it is has no paper).
    @MainActor static func onPrint(_ model: EditorModel) -> Bool {
        model.value(mode).string == print && !model.value("io.scan_film").bool
    }

    /// A slider moved by hand is the photographer's: its auto goes off in the same step.
    static func moved(_ path: String, in state: inout EditState) {
        if path == contrast, state.params[autoContrast].bool { state.params[autoContrast] = .bool(false) }
        if path == brightness, state.params[autoBrightness].bool { state.params[autoBrightness] = .bool(false) }
    }

    /// `state` with the print meter's answer (a render's `print_meter`) on the sliders whose auto is on; the
    /// export then prints exactly what they show.
    static func metered(_ meter: JSONValue, _ state: EditState) -> EditState {
        guard case .object = meter else { return state }
        var next = state
        for (auto, path, key) in [(autoContrast, contrast, "contrast"), (autoBrightness, brightness, "brightness")]
        where state.params[auto].bool && meter[key] != .null {
            let value = min(max(meter[key].double.rounded(), -100), 100)
            if abs(state.params[path].double - value) >= 1 { next.params[path] = .number(value) }
        }
        return next
    }
}

extension EditorModel {
    /// The print meter of a settled frame of the current edit, set on the sliders whose auto is on. No undo step
    /// of its own: it follows from the auto, which is one.
    func applyPrintMeter(_ meter: JSONValue) {
        guard !interacting, !closing else { return }
        let next = PrintTone.metered(meter, state)
        if next != state { replaceState(next) }
    }
}
