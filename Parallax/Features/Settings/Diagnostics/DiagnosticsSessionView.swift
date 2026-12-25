import ParallaxCore
import ParallaxFeatures
import SwiftUI

/// One saved run's log, on screen. The fallback that always works: no network, no share sheet, no
/// second device — just the text, on whatever the app is running on.
///
/// It leads with the crash line when there is one, because that is the only reason anybody opens
/// this screen in a hurry.
struct DiagnosticsSessionView: View {
    @State private var model: DiagnosticsSessionModel

    init(app: AppModel, session: DiagnosticsSession) {
        _model = State(initialValue: app.makeDiagnosticsSession(session))
    }

    var body: some View {
        SettingsTextPage(text: text) {
            #if os(tvOS)
            TVPageTitle(model.title)
            #endif
            if let crash = model.crashSummary {
                Text(crash)
                    .font(.crashReport)
                    .foregroundStyle(Color.destructive)
            }
        }
        .overlay {
            if model.log == .loading { ProgressView() }
        }
        .navigationTitle(model.title)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.load() }
    }

    private var text: String {
        if case .loaded(let text) = model.log { text } else { "" }
    }
}
