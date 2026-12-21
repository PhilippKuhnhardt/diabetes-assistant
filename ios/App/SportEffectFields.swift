import DiaryKit
import SwiftUI

/// Effect and effect duration of one session, in the entry form and in a saved entry.
struct SportEffectFields: View {
    @Environment(AppModel.self) private var model
    @Binding var effect: SportEffect
    let kind: String

    var body: some View {
        let units = model.units
        let settings = model.settings?.settings
        let standard = settings?.sportEffectsMgdl[kind]?.value ?? 0
        let hours = (settings?.sportDurationsMinutes[kind]?.value ?? 300) / 60
        VStack(alignment: .leading, spacing: 10) {
            Text("Wirkung auf den BZ").font(.subheadline)
            Picker("Wirkung auf den BZ", selection: $effect.mode) {
                Text("Standard \(units.change(-standard))").tag(SportEffect.Mode.standard)
                Text("Eigene").tag(SportEffect.Mode.own)
                Text("Keine").tag(SportEffect.Mode.none)
            }.pickerStyle(.segmented)
            // Typed as a drop; a minus means a rise, so this pad has one.
            if effect.mode == .own { field("Senkt um", $effect.drop, units.glucose(standard), units.glucoseUnit, minus: true) }
            if effect.mode != .none {
                Text("Wirkdauer nach dem Ende").font(.subheadline)
                Picker("Wirkdauer nach dem Ende", selection: $effect.ownMinutes) {
                    Text("Standard \(units.number(hours)) h").tag(false)
                    Text("Eigene").tag(true)
                }.pickerStyle(.segmented)
                if effect.ownMinutes { field("Dauer", $effect.hours, units.number(hours), "h") }
            }
        }
    }

    private func field(_ title: String, _ value: Binding<String>, _ placeholder: String, _ unit: String, minus: Bool = false) -> some View {
        LabeledContent(title) {
            HStack {
                TextField(placeholder, text: value).keyboardType(minus ? .numbersAndPunctuation : .decimalPad)
                    .multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}
