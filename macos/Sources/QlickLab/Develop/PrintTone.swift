// Qlick Lab — GPL-3.0-only.
import Foundation

/// Develop's Tone on the print (`print_render.tone`, the engine's `print_tone`): as at the enlarger, Print exposure
/// is the enlarger's time, Contrast the paper's grade, and Brightness, Shadows and Highlights move the print's
/// lightness, between paper black and paper white. On the scene, Tone is Prep's, before the film. Both apply; the mode
/// only picks which one Tone shows.
enum PrintTone {
    static let mode = "print_render.tone.mode"
    static let contrast = "print_render.tone.contrast"
    static let brightness = "print_render.tone.brightness"
    static let shadows = "print_render.tone.shadows"
    static let highlights = "print_render.tone.highlights"
    static let scene = "scene", print = "print"
    static let paths = [mode, contrast, brightness, shadows, highlights]
    /// The enlarger's time, a multiple of the calibrated one (`enlarger.print_exposure`), shown in stops. Tone's
    /// Print exposure is the lab's one control for it; the curve's middle handle and Enlarger's row set the same value
    /// through `setPrintStops`, in the same stops.
    static let printExposure = ToneGraphPaths.printExposure
    static let stopsRange = -3.0...3.0, stopsStep = 0.05
    static let autoHelp = "Sets contrast and exposure for the print."
    static let printExposureHelp = "Enlarger time, in stops. Higher prints darker."

    /// Tone shows the print: asked for, and there is one (a film scanned as it is has no paper).
    @MainActor static func onPrint(_ model: EditorModel) -> Bool {
        model.value(mode).string == print && model.printsOnPaper
    }

    static func stops(ofMultiplier value: Double) -> Double { value > 0 ? log2(value) : 0 }

    static func multiplier(ofStops stops: Double) -> Double {
        let range = ToneGraphPaths.exposureRange
        return min(max(pow(2, min(max(stops, stopsRange.lowerBound), stopsRange.upperBound)), range.lowerBound), range.upperBound)
    }

    /// "+0.35", "0", "-1".
    static func words(ofMultiplier value: Double) -> String {
        let stops = (stops(ofMultiplier: value) * 100).rounded() / 100
        return (stops == 0 ? 0 : stops).formatted(.number.locale(.lab).precision(.fractionLength(0...2)).sign(strategy: .always(includingZero: false)))
    }

    /// `state` printed as the print meter (a render's `print_meter`) reads the negative, as a printer sets the
    /// enlarger before the first strip: the grade on Contrast, the time on Print Exposure, Brightness back at 0
    /// (the hand's, afterwards). Shadows and Highlights stay.
    static func metered(_ meter: JSONValue, _ state: EditState) -> EditState {
        guard case .object = meter, meter["contrast"] != .null, meter["exposure_stops"] != .null else { return state }
        var next = state
        next.params[contrast] = .number(min(max(meter["contrast"].double.rounded(), -100), 100))
        let current = state.params[printExposure].double
        let time = stops(ofMultiplier: current > 0 ? current : 1) + meter["exposure_stops"].double
        next.params[printExposure] = .number((multiplier(ofStops: time) * 1000).rounded() / 1000)
        next.params[brightness] = .number(0)
        return next
    }
}

extension EditorModel {
    /// There is a paper to expose: not a film scanned as it is, nor a lab scanner's print.
    var printsOnPaper: Bool { !isScan && !value("io.scan_film").bool && !paperIsScanner }

    /// The print's exposure, in stops from the calibrated time.
    var printStops: Double { PrintTone.stops(ofMultiplier: value(PrintTone.printExposure).double) }

    func setPrintStops(_ stops: Double) {
        let stops = Self.snap(stops, to: PrintTone.stopsRange, step: PrintTone.stopsStep)
        set(PrintTone.printExposure, .number((PrintTone.multiplier(ofStops: stops) * 1000).rounded() / 1000))
    }

    var canAutoPrint: Bool { engine != nil && !cropping && PrintTone.onPrint(self) && printMeterAsked == nil }

    /// Auto in Tone on the print: the next frame of this edit is metered as a printer reads the negative, and the
    /// reading is set as one step (`finishPrintMeter`).
    func autoPrint() {
        guard canAutoPrint, let photo = sourceItem?.photoFile else { return }
        printMeterAsked = photo
        changed(invalidateCache: false)
    }

    /// A render's print meter, when Auto asked for it on this photograph and the frame is of the current edit.
    func finishPrintMeter(_ meter: JSONValue) {
        guard let asked = printMeterAsked else { return }
        printMeterAsked = nil
        guard asked == sourceItem?.photoFile, !closing, PrintTone.onPrint(self) else { return }
        let next = PrintTone.metered(meter, state)
        if next != state {
            apply(next, action: "Auto Print")
        } else if meter == .null {
            status = "The print couldn’t be metered."
        }
    }
}
