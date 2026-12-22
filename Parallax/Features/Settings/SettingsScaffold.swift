import SwiftUI

/// The shell every settings and connect page sits in. iOS and iPadOS stack grouped cards in a
/// scroll view. tvOS hands the same content to a system `List`, so rows and focus are the
/// system's.
struct SettingsScaffold<Header: View, Content: View>: View {
    var brandSubtitle: String? = nil
    var showsBrand: Bool = true
    /// False for a page whose content scrolls itself and needs the screen's height.
    var scrolls: Bool = true
    @ViewBuilder var content: Content
    /// What the page is about: a server's identity, a task's intro. iOS and iPadOS put it above
    /// the cards, tvOS beside the list.
    @ViewBuilder var header: Header

    var body: some View {
        #if os(tvOS)
        HStack(spacing: 0) {
            if showsBrand || hasHeader {
                lockup
                    .padding(.horizontal, Space.s40)
                    // From the top, so the picture sits at one height whatever is written under it.
                    .padding(.top, AppLayout.tvTitleSafeVInset + AppLayout.tvSettingsLockupTopInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            page.frame(maxWidth: showsBrand || hasHeader ? .infinity : AppLayout.tvSettingsListWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // No system title: it stays put over the rows as they scroll, and the tab or the picture
        // beside the list already names the page.
        .toolbarVisibility(.hidden, for: .navigationBar)
        // The Settings tab's root keeps the sidebar pill, whose safe area is 60pt taller than a
        // pushed page's. Dropping it and insetting by hand lands every page at one height.
        .ignoresSafeArea(.container, edges: .top)
        #else
        ScrollView {
            VStack(spacing: Space.s22) {
                if showsBrand {
                    brand
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, Space.s8)
                }
                header
                content
            }
            .padding(Space.s16)
            .frame(maxWidth: AppLayout.settingsContentWidth)
            .frame(maxWidth: .infinity)
        }
        // The scaffold owns the iOS surface color — it's the one shell every settings/connect page
        // (Settings, server detail, Connect, the pushed Login/SMB forms) wraps, so painting here covers
        // them all from a single place. `SettingsView`'s `.presentationBackground` backs only the iPad
        // SHEET container; embedded as a plain tab on iPhone there's no presentation to back, so without
        // this the transparent scroll fell through to the system's pure-black `systemBackground`.
        // (tvOS is the exception: signed-in, `RootView` paints the single floor behind the whole
        // tab host, and logged-out Connect paints via `tvSettingsFloor()` — so the tvOS branch
        // above paints none.)
        .background(BackgroundField.style.ignoresSafeArea())
        #endif
    }

    #if os(tvOS)
    private var hasHeader: Bool { Header.self != EmptyView.self }

    /// The system list. Each `SettingsGroup` in `content` is one of its sections.
    @ViewBuilder
    private var page: some View {
        if scrolls {
            // The system's resting platter is translucent white, which vanishes on the light floor.
            List { content.listRowBackground(TVRowPlatter()) }
                .listStyle(.grouped)
                // A focused row grows past the list's edges.
                .scrollClipDisabled()
                .contentMargins(.top, pageTopInset, for: .scrollContent)
        } else {
            VStack(alignment: .leading, spacing: Space.s30) { content }
                .padding(.top, pageTopInset)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var pageTopInset: CGFloat { AppLayout.tvTitleSafeVInset + AppLayout.tvSettingsListTopInset }

    @ViewBuilder
    private var lockup: some View {
        if showsBrand {
            FormIntroHeader(title: "Parallax", subtitle: brandSubtitle)
        } else {
            header
        }
    }
    #endif

    #if !os(tvOS)
    private var brand: some View {
        VStack(spacing: Space.s16) {
            BrandMark(glyph: .brandIcon, title: "Parallax")
            if let brandSubtitle {
                Text(brandSubtitle)
                    .font(.rowSubtitle)
                    .foregroundStyle(Color.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
        }
    }
    #endif
}

extension SettingsScaffold where Header == EmptyView {
    init(
        brandSubtitle: String? = nil, showsBrand: Bool = true, scrolls: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            brandSubtitle: brandSubtitle, showsBrand: showsBrand, scrolls: scrolls,
            content: content, header: { EmptyView() })
    }
}

/// A form's sections. iOS and iPadOS space them closer than the scaffold spaces a page's cards;
/// on tvOS they are sections of the scaffold's list.
struct SettingsFormStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(tvOS)
        content
        #else
        VStack(spacing: Space.s16) { content }
        #endif
    }
}

/// Why a form's last attempt failed.
struct SettingsFormError: View {
    let message: String
    init(_ message: String) { self.message = message }

    var body: some View {
        Text(message)
            .font(.formError)
            .foregroundStyle(Color.destructive)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if !os(tvOS)
            .padding(.horizontal, SettingsMetrics.headerInset)
            #endif
    }
}

#if DEBUG && !os(tvOS)
/// Self-fill proof: NO external `.background` — the only thing that can paint the surface is the
/// scaffold's own `.background(Color.background)`. If this renders the dark charcoal (not pure black /
/// canvas default), the iPhone-tab regression is fixed. Mirrors the production host, which is a plain
/// tab with no presentation backing.
#Preview("Scaffold · self-fill (dark)") {
    SettingsScaffold {
        SettingsGroup(title: "Servers") {
            SettingsListRow(image: "JellyfinGlyph", iconSize: 22, title: "Living Room", subtitle: "jellyfin.local · alice")
        }
    }
    .preferredColorScheme(.dark)
}
#endif

#if os(tvOS)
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
