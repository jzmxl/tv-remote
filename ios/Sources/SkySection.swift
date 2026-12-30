import SwiftUI

/// Which Sky Q box is on a TV, in that TV's settings. It is all on the Wi-Fi, with nothing to sign in to.
struct SkySection: View {
    let link: TVLink
    @State private var found: [SkyLink.Found] = []
    @State private var looking = false
    @State private var looked = false
    @State private var address = ""

    var body: some View {
        Section {
            if let set = link.tv.sky {
                LabeledContent("Sky Q", value: status)
                LabeledContent("Box address", value: set.id)
                BoxOnTV(link: link, set: Binding { link.tv.sky ?? set } set: { link.setSky($0) })
                Button("Remove Sky box", role: .destructive) { link.setSky(nil) }
            } else {
                if looking {
                    HStack(spacing: 12) { ProgressView(); Text("Looking for Sky boxes").foregroundStyle(.secondary) }
                } else {
                    Button(looked ? "Search again" : "Find my Sky Q box") { Task { await look() } }
                }
                ForEach(found) { box in
                    Button { use(box.host) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(box.name).foregroundStyle(box.works ? .primary : .secondary)
                            Text(box.works ? box.host : "This kind can't be controlled over Wi-Fi").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!box.works)
                }
                if looked {
                    TextField("Or type its address", text: $address).keyboardType(.decimalPad)
                    if HomeNetwork.isHome(address) { Button("Use this Sky address") { use(address) } }
                }
            }
        } header: {
            Text("Sky Q box")
        } footer: {
            Text(link.tv.sky != nil
                ? "While the TV shows the box, number, channel, guide, play and arrow keys go to it. Volume and power stay with the TV."
                : looked && !looking && found.isEmpty
                    ? "No Sky box answered. The box must be on the same network as this phone. Its address is on the box under Settings, in the network details."
                    : "Works over your Wi-Fi, with no Sky account. Main boxes and Minis both work.")
        }
    }

    private var status: String {
        switch link.sky?.power {
        case .on: link.sky?.showing.isEmpty == false ? link.sky?.showing ?? "" : "Connected"
        case .standby: "Box asleep"
        case .off: "Not answering"
        default: "Connecting"
        }
    }

    private func use(_ host: String) {
        link.setSky(SavedBox(id: host, input: link.input(named: "sky")?.appID))
        (found, looked, address) = ([], false, "")
    }

    private func look() async {
        looking = true
        found = await TVFinder.findSky()
        looked = true
        looking = false
    }
}

/// Where a box is plugged in, and whether it gets the arrow keys.
struct BoxOnTV: View {
    let link: TVLink
    @Binding var set: SavedBox

    var body: some View {
        Picker("Plugged into", selection: Binding { set.input ?? "" } set: { set.input = $0.isEmpty ? nil : $0 }) {
            Text("Choose").tag("")
            ForEach(link.inputs) { Text($0.title).tag($0.appID) }
            if let input = set.input, !link.inputs.contains(where: { $0.appID == input }) { Text("Saved input").tag(input) }
        }
        Toggle("Send arrows and OK to the box", isOn: $set.arrows)
    }
}
