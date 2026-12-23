import SwiftUI

struct SettingsView: View {
    @Environment(Player.self) private var player
    @AppStorage(NovelLoader.addressKey) private var address = ""

    var body: some View {
        @Bindable var player = player
        Form {
            Section {
                if let narrator = Narrator.info {
                    Picker("Voice", selection: $player.usesNarrator) {
                        Text(narrator.name).tag(true)
                        Text("The iPhone's own").tag(false)
                    }
                }
                Picker("Speed", selection: $player.rate) {
                    ForEach(Player.rates, id: \.self) { Text(rateLabel($0)).tag($0) }
                }
                if let narrator = Narrator.info, let credits = Narrator.credits {
                    NavigationLink("About \(narrator.name)") {
                        ScrollView { Text(credits).font(.footnote).textSelection(.enabled).padding() }
                            .navigationTitle(narrator.name)
                    }
                }
            } header: {
                Text("Listening")
            } footer: {
                Text(aboutVoices)
            }
            Section("Display") { DisplayControls() }
            Section {
                TextField(NovelLoader.defaultAddress, text: $address, axis: .vertical)
                    .autocorrectionDisabled()
                    #if os(iOS)
                .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
            } header: {
                Text("Novels from")
            } footer: {
                Text(
                    "A folder on the web with a list of novels, such as a GitHub repository. Empty, it is the app's own."
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private var aboutVoices: String {
        let menu = if #available(iOS 26, macOS 26, *) { "Read & Speak" } else { "Spoken Content" }
        let better = "You can download better voices in the iPhone's settings under Accessibility > \(menu) > Voices."
        switch Narrator.found {
        case .failure(Narrator.Failure.noVoice):
            return
                "This copy of the app was built without a voice of its own, so the iPhone's voices read. The README says "
                + "how to add one. \(better)"
        case .failure:
            return
                "The app's own voice is incomplete, or doesn't fit this version of the app, so the iPhone's voices read. "
                + "Get voice.zip again, as the README says, and build the app once more."
        case .success where !player.usesNarrator:
            return better
        case .success(let voice):
            let language = Locale(identifier: "en").localizedString(forLanguageCode: voice.language) ?? voice.language
            return
                "\(voice.name) reads novels in \(language), without a connection: the phone itself makes the sound, first "
                + "of the whole chapter and then of the next one. Novels in other languages are read by the iPhone's own voices."
        }
    }
}
