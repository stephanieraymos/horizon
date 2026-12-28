import SwiftUI

/// The regular x regular shell (iPad, Mac; never the iPhone Duo): a
/// sidebar listing every tab plus Settings, with the chosen tab in the detail
/// column. A `NavigationSplitView` over a plain `List`, deliberately not a
/// `TabView` (see `MainTabView.usesSidebar`).
///
/// Selection lives in `MainTabView` so a shell swap keeps the tab. The detail is
/// `.id`'d by selection so no tab's state leaks into another's (the same
/// "never share a view between destinations" rule as the split-detail `.id`s).
struct HorizonSidebarShell: View {
    @Binding var selectedTab: String
    @Binding var showsSettings: Bool
    @Environment(ShellContinuity.self) private var continuity

    private static let settingsID = "settings"

    /// Plans nests its own NavigationSplitView (list beside plan), so while it is
    /// selected the outer sidebar collapses to detail-only: two columns, not three.
    /// The Show Sidebar button below keeps her from being stuck there.
    @State private var columns: NavigationSplitViewVisibility = .all

    private var selection: Binding<String?> {
        Binding(get: { showsSettings ? Self.settingsID : selectedTab },
                set: {
                    guard let id = $0 else { return }
                    if id == Self.settingsID {
                        showsSettings = true
                    } else if let tab = HorizonTab(rawValue: id) {
                        // A tap on Plans opens it on the list, as before the open plan
                        // moved into `ShellContinuity` (it used to be dropped by the
                        // `.id` remount). Only a TAP lands here; a fold does not.
                        if tab == .events { continuity.openTrip = nil }
                        // Same for a trip or countdown pushed from Home or Countdowns.
                        continuity.clearPushes(in: tab)
                        selectedTab = id
                        showsSettings = false
                    }
                })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: selection) {
                Section {
                    ForEach(HorizonTab.allCases) { tab in
                        Label(tab.title, systemImage: tab.systemImage).tag(tab.id)
                    }
                }
                Section {
                    // Notes is a sheet over whatever tab is open, not a destination, so it is a
                    // button row (a tag would select nothing and keep the old tab highlighted).
                    Button {
                        continuity.openNote = nil
                        continuity.showsNotes = true
                    } label: {
                        Label("Notes", systemImage: "note.text")
                    }
                    .foregroundStyle(.primary)
                    Label("Settings", systemImage: "gearshape").tag(Self.settingsID)
                }
            }
            .navigationTitle("Horizon")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } detail: {
            detail
                .id(selection.wrappedValue)
                .toolbar {
                    if columns == .detailOnly {
                        ToolbarItem(placement: .navigation) {
                            Button {
                                columns = .all
                            } label: {
                                Label("Show Sidebar", systemImage: "sidebar.left")
                            }
                            .keyboardShortcut("s", modifiers: [.control, .command])
                        }
                    }
                }
        }
        .environment(\.inSidebarShell, true)
        // Presented here (not by Home) so the Notes row works from every tab; Home skips its own
        // sheet in this shell so two presenters never share the flag.
        .sheet(isPresented: Binding(get: { continuity.showsNotes },
                                    set: { continuity.showsNotes = $0 })) { NotesTabView() }
        .onChange(of: selection.wrappedValue, initial: true) { _, id in
            columns = (!showsSettings && id == HorizonTab.events.rawValue) ? .detailOnly : .all
        }
    }

    @ViewBuilder
    private var detail: some View {
        if showsSettings {
            SettingsView(embedded: true)
        } else if let tab = HorizonTab(rawValue: selectedTab) {
            if tab.ownsNavigation {
                // Plans owns a NavigationSplitView of its own (list beside plan).
                HorizonTabRoot(tab: tab)
            } else {
                NavigationStack { HorizonTabRoot(tab: tab) }
            }
        }
    }
}
