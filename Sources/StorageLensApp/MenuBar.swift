import SwiftUI
import AppKit
import StorageCore

/// Settings keys of the menu bar warning. It is off until the user turns it on.
enum MenuBarSetting {
    static let on = "menuBarWarning"
    static let limit = "menuBarLimitGB"
    static let defaultLimit = 25
}

/// Reads only the free space of the disk, once a minute, and only while the menu bar item is on.
@MainActor
final class FreeSpace: ObservableObject {
    @Published var free: Int64?
    private var timer: Timer?

    // Started here, not from the label: a menu bar label does not reliably report appearing.
    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if UserDefaults.standard.bool(forKey: MenuBarSetting.on) { self?.refresh() }
            }
        }
    }

    func refresh() {
        // A new URL each time, because URLs cache these values.
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        free = values?.volumeAvailableCapacity.map(Int64.init)
    }

    func isLow(limitGB: Int) -> Bool {
        free.map { $0 < Int64(limitGB) * 1_000_000_000 } ?? false
    }
}

struct MenuBarLabel: View {
    @ObservedObject var space: FreeSpace
    @AppStorage(MenuBarSetting.limit) private var limit = MenuBarSetting.defaultLimit

    var body: some View {
        let low = space.isLow(limitGB: limit)
        HStack {
            Image(systemName: low ? "exclamationmark.triangle.fill" : "internaldrive")
            // The figure appears only when it is a warning.
            if low, let free = space.free { Text(formatBytes(free)) }
        }
    }
}

struct MenuBarMenu: View {
    @ObservedObject var space: FreeSpace
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBarSetting.limit) private var limit = MenuBarSetting.defaultLimit
    @AppStorage(MenuBarSetting.on) private var on = false

    var body: some View {
        Text(space.free.map { "\(formatBytes($0)) free" } ?? "Free space unknown")
        if space.isLow(limitGB: limit) { Text("Below your \(limit) GB limit") }
        Divider()
        Button("Open StorageLens") { open(.overview) }
        Button("See what grew") { open(.grew) }
        Divider()
        Button("Turn off this menu bar item") {
            on = false
            // Without the item and without a window there would be no way to see that the app runs.
            if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { open(.overview) }
        }
        Button("Quit StorageLens") { NSApp.terminate(nil) }
    }

    private func open(_ pane: Pane) {
        model.pane = pane
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The switch on the Overview.
struct MenuBarCard: View {
    @AppStorage(MenuBarSetting.on) private var on = false
    @AppStorage(MenuBarSetting.limit) private var limit = MenuBarSetting.defaultLimit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Warn me in the menu bar when free space is low", isOn: $on)
                Spacer()
                Picker("Below", selection: $limit) {
                    ForEach([10, 25, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                }.fixedSize().disabled(!on)
            }
            Text("While on, StorageLens keeps running after you close its window, until you quit it. It does not start at login, scan or delete anything by itself.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
