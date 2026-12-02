import SwiftUI
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxFeatures

/// Multi-select picker of the folders at a WebDAV address, shown once signing in listed them.
/// Confirming saves the server with the picked folders (`WebDAVAddServerModel.save`) and fires
/// `onAdded`.
struct WebDAVFolderSelectionView: View {
    let model: WebDAVAddServerModel
    var onAdded: () -> Void

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            SettingsFormStack {
                SettingsGroup(title: "Folders") {
                    ForEach(model.folderRows) { row in
                        ShareSelectionRow(row: row) { model.toggleFolder(row.name) }
                    }
                }

                if let saveError = model.saveError {
                    SettingsFormError(saveError)
                }

                Button {
                    Task { if await model.save() { onAdded() } }
                } label: {
                    Text(model.addButtonTitle).formActionLabel(isWorking: model.isSaving)
                }
                .formActionButton(.solid)
                .disabled(!model.canSave)
                .padding(.top, Space.s3)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .symbol(FileServerData.webDAVSystemImage),
                title: "Choose Folders",
                subtitle: "Select one or more folders to add as libraries."
            )
            #endif
        }
        .navigationTitle("Choose Folders")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
