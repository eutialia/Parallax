import SwiftUI
import ParallaxJellyfin
import ParallaxFeatures

struct QuickConnectView: View {
    /// The host form. A successful pair runs the same success path as a password sign-in through it
    /// (router update at the root, or pop + refresh inside settings).
    let login: LoginViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: QuickConnectViewModel?
    @State private var retryToken: Int = 0

    /// Body only — the brand mark + scaffold are supplied by the host (`LoginView` in settings, the
    /// source picker when logged out), so the shared "Parallax" mark stays put across the password
    /// ↔ Quick Connect swap.
    var body: some View {
        #if os(tvOS)
        // Two rows of the settings list: the code, then the way back. The task rides the first,
        // because a modifier on a section runs once for each of its rows. The stack keeps that row
        // one view while its state changes: on the bare content the task would restart with it.
        Section {
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .task(id: retryToken) { await consume() }
            switchToPasswordButton
        } header: {
            Text("Approve this device from a Jellyfin session that's already signed in")
        }
        #else
        VStack(spacing: Space.s22) {
            AuthSubtitle("Approve this device from a Jellyfin session that's already signed in")
            content
            switchToPasswordButton
        }
        .task(id: retryToken) { await consume() }
        #endif
    }

    /// Switch back to password — occupies the exact slot the sign-in body's "Use Quick Connect"
    /// button does, so toggling between the two happens in one place.
    private var switchToPasswordButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth) { login.switchToPassword() }
        } label: {
            Label("Use password instead", systemImage: "person.fill")
                .formActionLabel()
        }
        .formActionButton(.glass)
    }

    /// Runs under `.task(id:)`, which cancels the previous run and starts a new one each time the
    /// id changes, so the stream lives as long as the view does.
    private func consume() async {
        if viewModel == nil {
            viewModel = login.makeQuickConnectModel()
        }
        await viewModel?.consume(serverURLInput: login.serverURLInput)
    }

    @ViewBuilder
    private var content: some View {
        if let vm = viewModel {
            switch vm.uiState {
            case .idle, .starting, .awaitingCode:
                VStack(spacing: Space.s12) {
                    QuickConnectLoadingSkeleton()
                    Text(vm.statusText)
                        .font(.callout)
                        .foregroundStyle(Color.secondaryLabel)
                }
            case .showingCode(let code):
                VStack(spacing: Space.s16) {
                    Text(vm.statusText)
                        .font(.callout)
                        .foregroundStyle(Color.secondaryLabel)
                        .multilineTextAlignment(.center)
                    Text(code)
                        .scaledFont(56, relativeTo: .largeTitle, weight: .bold, design: .monospaced)
                        .tracking(8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        // `.tracking` adds a trailing 8pt AFTER the last digit, nudging the code ~4pt
                        // right of the chip's optical center. Cancel just the trailing gap; keep the tracking.
                        .padding(.trailing, -8)
                        .padding(.horizontal, Space.s22)
                        .padding(.vertical, Space.s16)
                        .background(Color.surface, in: .rect(cornerRadius: Radius.card))
                    if let note = vm.approvalNote {
                        waitingIndicator(note)
                    }
                }
            case .signingIn:
                VStack(spacing: Space.s12) {
                    QuickConnectLoadingSkeleton()
                    Text(vm.statusText)
                        .font(.callout)
                        .foregroundStyle(Color.secondaryLabel)
                }
            case .failure:
                VStack(spacing: Space.s12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(Color.red)
                    Text(vm.statusText)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.label)
                    if let retry = vm.retryTitle {
                        Button {
                            retryToken &+= 1
                        } label: {
                            Label(retry, systemImage: "arrow.clockwise")
                                .formActionLabel()
                        }
                        .formActionButton(.glass)
                    }
                }
            }
        } else {
            QuickConnectLoadingSkeleton()
        }
    }

    /// Subtle "still polling" cue: a shimmer sweep across the status pill, matching the
    /// app's in-progress visual language (this screen polls the server on a timer; the
    /// shimmer stands in for the removed spinner). Static under Reduce Motion via
    /// `skeletonShimmer`.
    private func waitingIndicator(_ note: String) -> some View {
        Text(note)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.secondaryLabel)
            .padding(.horizontal, Space.s14)
            .padding(.vertical, Space.s8)
            .background(Color.fill, in: Capsule())
            .skeletonShimmer()
    }
}
