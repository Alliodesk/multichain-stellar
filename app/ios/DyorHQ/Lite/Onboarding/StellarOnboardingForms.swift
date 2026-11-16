// More options' forms (docs/DESIGN-stellar-native.md §2.1): a Stellar wallet the user already has, from its recovery
// phrase (SEP-5) or its secret key (S…), and a Stellar address to watch. Everything happens on this iPhone: the address
// is derived and shown before anything is kept, and the key is written only to the Keychain. Internal builds only
// (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// Import a Stellar wallet: its recovery phrase (12 or 24 words, the account SEP-5 gives at m/44'/148'/0') or its
/// secret key (S…). The address is shown before Import; the key goes to the Keychain only then.
struct StellarImportKeyView: View {
    /// Told how the account signed in, once it has.
    let onImported: (Session.Method) -> Void
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var kind: Kind = .phrase
    @State private var text = ""
    @State private var importing = false
    @State private var error: String?

    enum Kind: Hashable { case phrase, secret }

    /// The wallet `text` names, derived on this iPhone; nil while it names none.
    private var signer: StellarSigner? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch kind {
        case .phrase:
            // The words as wallets read them: lowercased, split on any whitespace.
            let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard [12, 15, 18, 21, 24].contains(words.split(separator: " ").count) else { return nil }
            return try? StellarDerivation.sep5(mnemonic: words)
        case .secret:
            guard let seed = try? StrKey.decode(.seed, trimmed.uppercased()) else { return nil }
            return try? StellarSigner(seed: seed)
        }
    }

    var body: some View {
        List {
            Section {
                Picker(selection: $kind) {
                    Text("Recovery phrase", tableName: "StellarOnboarding", comment: "Import a wallet: the switch's side for a 12 or 24 word recovery phrase [tight]").tag(Kind.phrase)
                    Text("Secret key", tableName: "StellarOnboarding", comment: "Import a wallet: the switch's side for a Stellar secret key, which starts with S [tight]").tag(Kind.secret)
                } label: {
                    Text("Type", tableName: "StellarOnboarding", comment: "Import a wallet: the label of the switch between a recovery phrase and a secret key")
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) { _, _ in text = ""; error = nil }
            }
            Section {
                TextField(text: $text, axis: .vertical) {
                    switch kind {
                    case .phrase: Text("Your 12 or 24 words", tableName: "StellarOnboarding", comment: "Import a wallet: the placeholder of the field for the recovery phrase")
                    case .secret: Text("Your secret key (S…)", tableName: "StellarOnboarding", comment: "Import a wallet: the placeholder of the field for the Stellar secret key, which starts with S")
                    }
                }
                .lineLimit(kind == .phrase ? 3...6 : 1...2)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
            } footer: {
                if !text.isEmpty, signer == nil {
                    switch kind {
                    case .phrase: Text("Not a valid recovery phrase yet.", tableName: "StellarOnboarding", comment: "Import a wallet: under the field while the words don't make a valid recovery phrase")
                    case .secret: Text("Not a valid secret key.", tableName: "StellarOnboarding", comment: "Import a wallet: under the field while the text isn't a valid Stellar secret key")
                    }
                }
            }
            if let signer {
                Section {
                    HStack(spacing: Space.close) {
                        StellarMark(size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Wallet found", tableName: "StellarOnboarding", comment: "Import a wallet: the wallet the phrase or key opens, shown before importing").font(.subheadline.weight(.semibold))
                            Text(verbatim: signer.address.stellarShort).font(.footnote.monospaced()).foregroundStyle(.secondary).speechSpellsOutCharacters()
                        }
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.positive).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                } footer: {
                    Text("Check this is the address you expect.", tableName: "StellarOnboarding", comment: "Import a wallet: under the wallet found, before importing")
                }
            }
            Section {
                Label {
                    Text("Your key stays on this iPhone, in the Keychain. DyorHQ never sees it.", tableName: "StellarOnboarding", comment: "Import a wallet: where the key is kept. DyorHQ is never translated")
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(liteTr(LocalizedStringResource("Import a wallet", table: "StellarOnboarding", comment: "The title of the screen that imports a Stellar wallet from its recovery phrase or secret key")))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Space.tight) {
                if let error { InlineError(message: error).frame(maxWidth: .infinity, alignment: .leading) }
                PrimaryButton(title: Text("Import", tableName: "StellarOnboarding", comment: "Import a wallet: the button that keeps the key on this iPhone and signs in with it"),
                              isBusy: importing, isDisabled: signer == nil) { runImport() }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.vertical, Space.tight)
            .background(.bar)
        }
        // What was typed never outlives the screen in the background (the app switcher's snapshot is covered too).
        .onChange(of: scenePhase) { _, phase in if phase == .background { text = "" } }
    }

    private func runImport() {
        guard let signer, !importing else { return }
        importing = true
        error = nil
        Task {
            if await session.importStellar(signer) {
                text = ""
                onImported(.imported)
                Haptics.success()
            } else {
                error = session.lastError
                Haptics.error()
            }
            importing = false
        }
    }
}

/// Watch a Stellar account: its balances and activity, read in the public view, with nothing to sign.
struct StellarWatchAddressView: View {
    @Environment(Session.self) private var session
    @State private var text = ""

    private var address: StellarAccountID? {
        guard let id = StellarAccountID(text), id.kind == .account else { return nil }
        return id
    }

    var body: some View {
        List {
            Section {
                TextField(text: $text) {
                    Text("Stellar address (G…)", tableName: "StellarOnboarding", comment: "Watch an address: the placeholder of the field for a Stellar account address, which starts with G. Stellar is a network's name, never translated")
                }
                .font(.body.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            } footer: {
                if !text.isEmpty, address == nil {
                    Text("That isn't a Stellar account address.", tableName: "StellarOnboarding", comment: "Watch an address: under the field while the text isn't a valid Stellar account address (G…). Stellar is a network's name, never translated")
                } else {
                    Text("You'll see its balances and activity. Nothing can be sent from it here.", tableName: "StellarOnboarding", comment: "Watch an address: what watching shows, and that it can't send")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(liteTr(LocalizedStringResource("Watch an address", table: "StellarOnboarding", comment: "More options: follows a Stellar account's balances without signing in or being able to send")))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: Text("Watch", tableName: "StellarOnboarding", comment: "Watch an address: the button that starts following the address"), isDisabled: address == nil) {
                guard let address else { return }
                Haptics.success()
                session.watch(stellar: address)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.vertical, Space.tight)
            .background(.bar)
        }
    }
}
#endif
