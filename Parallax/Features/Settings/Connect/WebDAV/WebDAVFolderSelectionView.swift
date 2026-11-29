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

    private var addButtonTitle: String {
        switch model.selectedFolders.count {
        case 0: "Add Folders"
        case 1: "Add 1 Folder"
        default: "Add \(model.selectedFolders.count) Folders"
        }
    }

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            VStack(spacing: Space.s18) {
                #if os(tvOS)
                FormIntroHeader(
                    glyph: .symbol(FileServerData.webDAVSystemImage),
                    title: "Choose Folders",
                    subtitle: "Select one or more folders to add as libraries."
                )
                .padding(.bottom, Space.s8)
                #endif

                SettingsGroup(title: "Folders") {
                    ForEach(model.discoveredFolders, id: \.name) { folder in
                        ShareSelectionRow(
                            share: folder,
                            isSelected: model.selectedFolders.contains(folder.name),
                            onToggle: { model.toggleFolder(folder.name) }
                        )
                    }
                }

                if let saveError = model.saveError {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, SettingsMetrics.headerInset)
                }

                Button {
                    Task { if await model.save() { onAdded() } }
                } label: {
                    Text(addButtonTitle).formActionLabel(isWorking: model.isSaving)
                }
                .formActionButton(.solid)
                .disabled(model.selectedFolders.isEmpty || model.isSaving)
                .padding(.top, Space.s3)
            }
        }
        .navigationTitle("Choose Folders")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
