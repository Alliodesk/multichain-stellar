import DyorKit
import DyorLite
import SafariServices
import SwiftUI

/// Crypto headlines from the major outlets' public feeds, newest first, with a source filter. Articles open in an
/// in-app Safari view on the publisher's site. Opened from the side menu as a full-screen page, in the Alliodesk brand
/// (the ground, cards, serif and action colour of `BrandTheme`, as Swap's screens).
struct NewsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var model = NewsModel()
    @State private var source: String?
    @State private var article: NewsArticle?

    private var shown: [NewsArticle] {
        guard let source else { return model.articles }
        return model.articles.filter { $0.source == source }
    }

    var body: some View {
        NavigationStack {
            Group {
                // The full-screen spinner is for the first load only. Once the list is on screen it stays there while a
                // refresh runs: swapping out the list a pull started would cancel that pull's reload (UI-6).
                if model.articles.isEmpty, model.loading, model.error == nil {
                    ProgressView {
                        Text("Loading headlines…").font(.brandCallout).foregroundStyle(Color.brandInkSecondary)
                    }
                    .controlSize(.large)
                    .tint(Color.brandInkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // A list even when empty, so the empty state can be pulled to refresh as it says (UI-6).
                    List {
                        if model.articles.isEmpty {
                            ContentUnavailableView {
                                Label {
                                    Text("No Headlines").font(.brandHeadline).foregroundStyle(Color.brandInk)
                                } icon: {
                                    Image(systemName: "newspaper").foregroundStyle(Color.brandInkSecondary)
                                }
                            } description: {
                                Paragraph(model.error ?? tr("The news feeds could not be reached."))
                                    .font(.brandCallout)
                                    .foregroundStyle(Color.brandInkSecondary)
                            } actions: {
                                if model.loading {
                                    ProgressView().tint(Color.brandInkSecondary)
                                } else {
                                    Button { Haptics.tap(); Task { await model.load(env: env, force: true) } } label: {
                                        Text("Try Again").font(.brandButton).foregroundStyle(Color.brandAction)
                                    }
                                }
                            }
                            .listRowBackground(Color.clear)
                        } else {
                            Section {
                                ForEach(shown) { item in
                                    Button { Haptics.tap(); article = item } label: { NewsRow(article: item) }
                                        .buttonStyle(.plain)
                                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                                        .listRowBackground(Color.brandCard)
                                        .listRowSeparatorTint(Color.brandHairline)
                                }
                            } header: {
                                sourceChips
                                    .textCase(nil)
                                    .listRowInsets(EdgeInsets())
                            } footer: {
                                Paragraph("Headlines come straight from each publisher's feed.")
                                    .font(.brandFootnote)
                                    .foregroundStyle(Color.brandInkSecondary)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.brandCanvas.ignoresSafeArea())
            .navigationTitle(tr("News"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.brandCanvas, for: .navigationBar)
            .toolbar {
                // The serif title, as Swap's own and its sheets' headers.
                ToolbarItem(placement: .principal) {
                    Text(verbatim: tr("News")).font(.brandTitle).foregroundStyle(Color.brandInk).accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { Haptics.tap(); dismiss() } label: { Image(systemName: "xmark").fontWeight(.semibold) }
                        .accessibilityLabel(Text("Close", comment: "Closes this screen or sheet (a verb)"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let updated = model.updatedAt {
                        Text(updated, style: .relative).font(.brandFootnote).foregroundStyle(Color.brandInkSecondary)
                    }
                }
            }
            .tint(Color.brandInk)
            .refreshable { await model.load(env: env, force: true) }
            .task { await model.load(env: env, force: false) }
            .sheet(item: $article) { item in SafariView(url: item.link).ignoresSafeArea() }
        }
    }

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(Text(verbatim: tr(LocalizedStringResource("newsSource.all", defaultValue: "All", comment: "News filter: headlines from every source [tight]"))), selected: source == nil) { source = nil }
                ForEach(model.sources, id: \.self) { name in
                    chip(name, selected: source == name) { source = name }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func chip(_ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        chip(Text(title), selected: selected, action: action)
    }

    /// A source's chip: its name, as the feed gives it.
    @_disfavoredOverload
    private func chip<S: StringProtocol>(_ title: S, selected: Bool, action: @escaping () -> Void) -> some View {
        chip(Text(verbatim: String(title)), selected: selected, action: action)
    }

    private func chip(_ title: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.selection(); action() } label: {
            title
                .font(BrandFont.font(15, bold: selected, relativeTo: .subheadline))
                .foregroundStyle(selected ? Color.brandOnAction : Color.brandInk)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? Color.brandAction : Color.brandCard, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Color.brandHairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct NewsRow: View {
    let article: NewsArticle

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(article.source).font(BrandFont.font(13, bold: true, relativeTo: .caption)).foregroundStyle(Color.brandAction)
                    if let published = article.published {
                        Text(verbatim: "·").font(.brandFootnote).foregroundStyle(Color.brandInkSecondary)
                        Text(published, style: .relative).font(.brandFootnote).foregroundStyle(Color.brandInkSecondary)
                    }
                }
                Text(article.title).font(.brandBodyBold).foregroundStyle(Color.brandInk)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if !article.summary.isEmpty {
                    Paragraph(article.summary).font(.brandFootnote).foregroundStyle(Color.brandInkSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let image = article.imageURL {
                RemoteImage(url: image, pointSize: 72) { _ in Color.brandControl }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIgnoresInvertColors() // a photo, left as it is under Smart Invert
            }
        }
        .contentShape(Rectangle())
    }
}

/// An in-app Safari page for a publisher's article.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(Color.brandAction)
        return controller
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

@Observable
@MainActor
final class NewsModel {
    private(set) var articles: [NewsArticle] = []
    private(set) var loading = false
    private(set) var error: String?
    private(set) var updatedAt: Date?

    /// Sources present in the loaded headlines, in the service's order.
    var sources: [String] {
        let present = Set(articles.map(\.source))
        return NewsService.defaultSources.map(\.name).filter { present.contains($0) }
    }

    func load(env: AppEnvironment, force: Bool) async {
        loading = articles.isEmpty
        defer { loading = false }
        let latest = await env.news.latest(limit: 150, force: force)
        // Cut short (the page closed): an empty or partial answer, not what the feeds said.
        guard !Task.isCancelled else { return }
        if latest.isEmpty {
            if articles.isEmpty { error = tr("The news feeds could not be reached. Check your connection, then pull down or tap Try Again.") }
        } else {
            articles = latest
            error = nil
            updatedAt = .now
        }
    }
}
