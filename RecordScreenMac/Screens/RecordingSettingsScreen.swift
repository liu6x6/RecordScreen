import SwiftUI

struct RecordingSettingsScreen: View {
    @ObservedObject var recordingCoordinator: RecordingCoordinator
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.large) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xSmall) {
                    Label("Recording Location", systemImage: "folder")
                        .font(.headline)
                    Text("New recordings are saved in the RecordScreen subfolder of this location.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.Color.secondaryText)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.medium) {
                    Text(recordingFolderDescription)
                        .font(.body)
                        .textSelection(.enabled)
                        .foregroundStyle(recordingFolderIsConfigured ? AppTheme.Color.text : AppTheme.Color.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Choose Recording Folder", systemImage: "folder.badge.gearshape") {
                        Task {
                            await recordingCoordinator.chooseRecordingFolder()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(recordingCoordinator.recordingService.state.isBusy)
                }
                .appCard()

                Text("RecordScreen requests access only to the folder you select. The selection is remembered securely for future recordings.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)

                Spacer()
            }
            .padding(AppTheme.Spacing.large)
            .frame(minWidth: 460, minHeight: 260)
            .navigationTitle("Recording Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        .frame(minWidth: 460, minHeight: 260)
    }

    private var recordingFolderDescription: String {
        recordingCoordinator.recordingService.recordingFolderDescription
            ?? "No recording folder selected"
    }

    private var recordingFolderIsConfigured: Bool {
        recordingCoordinator.recordingService.recordingFolderDescription != nil
    }
}
