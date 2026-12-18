import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview
    case account
    case files
    case spaces
    case transfers
    case conflicts
    case trash
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .account: return "账户"
        case .files: return "文件"
        case .spaces: return "存储空间"
        case .transfers: return "传输"
        case .conflicts: return "冲突"
        case .trash: return "最近删除"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .account: return "person.crop.circle"
        case .files: return "folder"
        case .spaces: return "externaldrive"
        case .transfers: return "arrow.up.arrow.down"
        case .conflicts: return "exclamationmark.triangle"
        case .trash: return "trash"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: SidebarSection? = .overview

    var body: some View {
        HStack(spacing: 0) {
            List(SidebarSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.icon)
                    .tag(section)
            }
            .listStyle(SidebarListStyle())
            .frame(minWidth: 190, idealWidth: 210, maxWidth: 260)

            Divider()

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, minHeight: 560)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .overview {
        case .overview: OverviewView(selection: $selection)
        case .account: AccountView()
        case .files: FilesView()
        case .spaces: SpacesView()
        case .transfers: TransfersView()
        case .conflicts: ConflictsView()
        case .trash: TrashView()
        case .settings: SettingsView()
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AppModel())
}
