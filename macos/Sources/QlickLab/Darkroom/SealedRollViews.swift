// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// A Roll's menu: seal it, or lift its seal without developing it.
struct RollSealItem: View {
    let lab: LabState
    let roll: BoxRoll
    let box: UUID

    var body: some View {
        if roll.isSealed {
            Button("Open Without Developing") { lab.unsealRoll(roll.id, in: box) }
        } else {
            Button("Seal the Roll") { lab.sealRoll(roll.id, in: box) }
        }
    }
}

/// The strip of tape round a sealed Roll's cartridge, its word printed on it.
struct SealTape: View {
    let width: CGFloat

    var body: some View {
        let height = max(width * 0.2, 8)
        ZStack {
            RoundedRectangle(cornerRadius: 1).fill(Theme.accent)
            Text("SEALED").font(Font(SheetFonts.edge(height * 0.72))).tracking(height * 0.08).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
        .rotationEffect(.degrees(-3))
        .accessibilityHidden(true)
    }
}
