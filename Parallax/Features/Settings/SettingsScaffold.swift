import SwiftUI

/// The shell every settings and connect page sits in: the system's grouped list. iPhone and iPad
/// put what the page is about above the rows, Apple TV beside them.
struct SettingsScaffold<Header: View, Content: View>: View {
    /// The name of a pushed page with no header to name it.
    private(set) var title: String?
    @ViewBuilder var content: Content
    /// What the page is about: a server's identity, a task's intro.
    @ViewBuilder var header: Header

    private var hasHeader: Bool { Header.self != EmptyView.self }

    var body: some View {
        if let title {
            page
                .navigationTitle(title)
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        } else {
            page
        }
    }

    @ViewBuilder
    private var page: some View {
        #if os(tvOS)
        HStack(spacing: 0) {
            if hasHeader {
                header
                    .padding(.horizontal, Space.s40)
                    // From the top, so the picture sits at one height whatever is written under it.
                    .padding(.top, AppLayout.tvTitleSafeVInset + AppLayout.tvSettingsLockupTopInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            // The system's resting platter is translucent white, which vanishes on the light floor.
            List {
                if let title {
                    Section {} header: { TVPageTitle(title) }
                }
                content.listRowBackground(TVRowPlatter())
            }
            .listStyle(.grouped)
            // A focused row grows past the list's edges.
            .scrollClipDisabled()
            .contentMargins(.top, AppLayout.tvSettingsPageTop, for: .scrollContent)
            .frame(maxWidth: hasHeader ? .infinity : AppLayout.tvSettingsListWidth)
        }
        .tvSettingsPage()
        #else
        GeometryReader { page in
            List {
                if hasHeader {
                    Section { header.frame(maxWidth: .infinity) }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                content.listRowBackground(Color.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, AppLayout.settingsMargin(pageWidth: page.size.width), for: .scrollContent)
        }
        // Painted here for every settings and connect page. The iPhone tab has no presentation
        // behind it, so an unpainted page falls through to black.
        .background(BackgroundField.style.ignoresSafeArea())
        #endif
    }
}

extension SettingsScaffold where Header == EmptyView {
    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content, header: { EmptyView() })
    }
}

/// A page of plain text to read through: a licence, a run's log.
///
/// Apple TV scrolls only by moving focus, and `Text` never takes it, so the text there is a
/// `FocusableScrollText`, which needs the page's height rather than a list's endless one.
struct SettingsTextPage<Header: View>: View {
    let text: String
    @ViewBuilder var header: Header

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: Space.s30) {
            header
            FocusableScrollText(text: text, font: .plainText)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(.top, AppLayout.tvSettingsPageTop)
        .frame(maxWidth: AppLayout.tvSettingsListWidth, alignment: .leading)
        .tvSettingsPage()
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s16) {
                header
                Text(text)
                    .font(.plainText)
                    .foregroundStyle(Color.secondaryLabel)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.s16)
            .frame(maxWidth: AppLayout.settingsContentWidth)
            .frame(maxWidth: .infinity)
        }
        .background(BackgroundField.style.ignoresSafeArea())
        #endif
    }
}

#if os(tvOS)
struct TVPageTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .settingsPageTitleType()
            .foregroundStyle(Color.label)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    func tvSettingsPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            // No system title: it stays put over the rows as they scroll. `TVPageTitle` leaves with them.
            .toolbarVisibility(.hidden, for: .navigationBar)
            // The Settings tab's root keeps the sidebar pill, whose safe area is 60pt taller than a
            // pushed page's. Dropping it and insetting by hand lands every page at one height.
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// A list row's platter. A row background replaces the system's in both states, so the focused
/// white is drawn here too.
private struct TVRowPlatter: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Capsule().fill(isFocused ? Color.platter : Color.fill)
            .animation(.tvFocusChrome(isFocused), value: isFocused)
    }
}
#endif
