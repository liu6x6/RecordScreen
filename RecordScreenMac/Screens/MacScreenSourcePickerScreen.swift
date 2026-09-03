import SwiftUI

struct MacScreenSourcePickerScreen: View {
    @ObservedObject var screenCaptureService: MacScreenCaptureService
    let onSourceSelected: () -> Void
    let onDismiss: () -> Void

    @State private var tab: PickerTab = .display
    @State private var regionDisplayID: CGDirectDisplayID?
    @State private var regionCoordinator = RegionSelectionCoordinator()
    @State private var windowCoordinator = WindowSelectionCoordinator()

    private enum PickerTab: String, CaseIterable, Identifiable {
        case display
        case window
        case region

        var id: Self { self }

        var title: String {
            switch self {
            case .display: "Display"
            case .window: "Window"
            case .region: "Region"
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: AppTheme.Spacing.medium) {
                Picker("Capture Mode", selection: $tab) {
                    ForEach(PickerTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, AppTheme.Spacing.large)

                switch tab {
                case .display:
                    displayList
                case .window:
                    windowTab
                case .region:
                    regionForm
                }
            }
            .padding(.top, AppTheme.Spacing.medium)
            .frame(minWidth: 520, minHeight: 380)
            .navigationTitle("Record Mac Screen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task {
                            await screenCaptureService.refreshContent()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .task {
            await screenCaptureService.refreshContent()
            if regionDisplayID == nil {
                regionDisplayID = screenCaptureService.displays.first?.id
            }
        }
        .alert("Mac Screen Capture Error", isPresented: Binding(
            get: { screenCaptureService.errorMessage != nil },
            set: { if !$0 { screenCaptureService.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(screenCaptureService.errorMessage ?? "")
        }
    }

    // MARK: - Display tab

    private var displayList: some View {
        List {
            if screenCaptureService.displays.isEmpty {
                ContentUnavailableView(
                    "No Displays Found",
                    systemImage: "display.trianglebadge.exclamationmark",
                    description: Text("Grant screen recording permission in System Settings, then refresh.")
                )
            } else {
                Section("Available Displays (\(screenCaptureService.displays.count))") {
                    ForEach(screenCaptureService.displays) { display in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(display.name, systemImage: "display")
                                Text("\(Int(display.display.width)) x \(Int(display.display.height)) points")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.Color.secondaryText)
                            }
                            Spacer()
                            Button("Record This Display") {
                                Task {
                                    await screenCaptureService.start(mode: .display(display))
                                    onSourceSelected()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Window tab

    private var windowTab: some View {
        Form {
            Section("Record an App Window") {
                Button("Select Window on Screen…", systemImage: "macwindow.on.rectangle") {
                    startWindowSelection()
                }

                Text("All screens will darken. Move the pointer over the window you want to record and click it, just like QuickTime. Press Esc to cancel. Windows completely covered by others cannot be selected.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)
            }
        }
        .formStyle(.grouped)
    }

    private func startWindowSelection() {
        Task {
            await windowCoordinator.beginSelection(
                onCancel: {},
                onSelect: { item in
                    // Close the sheet so the capture preview can take over.
                    onSourceSelected()
                    Task {
                        await screenCaptureService.start(mode: .window(item.window))
                    }
                }
            )
        }
    }

    // MARK: - Region tab

    private var regionForm: some View {
        Form {
            Section("Record a Screen Region") {
                Picker("Display", selection: Binding(
                    get: { regionDisplayID ?? 0 },
                    set: { regionDisplayID = $0 }
                )) {
                    ForEach(screenCaptureService.displays) { display in
                        Text(display.name).tag(display.id)
                    }
                }

                Button("Select Region on Screen…", systemImage: "rectangle.dashed") {
                    guard let display = regionDisplay else { return }
                    // Close the sheet so the full-screen overlay can take over.
                    onSourceSelected()
                    regionCoordinator.beginSelection(
                        on: display,
                        onCancel: {},
                        onSelect: { rect in
                            Task {
                                await screenCaptureService.start(mode: .region(display: display, sourceRect: rect))
                            }
                        }
                    )
                }

                Text("Draw a rectangle over the display. The region is recorded exactly as framed, including anything displayed inside it.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)
            }
        }
        .formStyle(.grouped)
    }

    private var regionDisplay: MacScreenDisplay? {
        screenCaptureService.displays.first { $0.id == regionDisplayID }
            ?? screenCaptureService.displays.first
    }
}
