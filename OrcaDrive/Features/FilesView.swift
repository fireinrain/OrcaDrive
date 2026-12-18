import Domain
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Read-only browser over the imported legacy space.
struct FilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isImporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if !model.directoryPath.isEmpty {
                    Button("上一级") {
                        Task { await model.goUp() }
                    }
                }
                Text(currentTitle)
                    .font(.title2.bold())
                Spacer()
                if model.importedSpace != nil {
                    Button("同步") {
                        Task { await model.synchronize() }
                    }
                    Button("上传文件") {
                        isImporting = true
                    }
                }
                if model.isLoadingDirectory {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)

            if model.importedSpace == nil {
                EmptyStateView(
                    title: "尚未导入存储空间",
                    message: "登录 Telegram 并在“存储空间”导入或创建空间后，这里会显示文件列表。",
                    systemImage: "folder.badge.questionmark"
                )
            } else if model.currentItems.isEmpty && !model.isLoadingDirectory {
                EmptyStateView(
                    title: "此目录为空",
                    message: "该目录没有可显示的文件或子目录。",
                    systemImage: "folder"
                )
            } else {
                List(model.currentItems) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.kind == .directory ? "folder" : "doc")
                            .foregroundColor(item.kind == .directory ? .accentColor : .secondary)
                        Text(item.name)
                            .lineLimit(1)
                        Spacer()
                        if let size = item.logicalSize {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if item.status == .tombstoned {
                            Image(systemName: "trash")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if item.kind == .directory {
                            Task { await model.openDirectory(item) }
                        }
                    }
                    .contextMenu {
                        Button("删除（可恢复）") {
                            Task { await model.deleteItem(item) }
                        }
                    }
                }
            }
        }
        .task {
            if model.currentItems.isEmpty && model.directoryPath.isEmpty {
                await model.openRootDirectory()
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: false) {
            result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.uploadFile(at: url) }
            }
        }
    }

    private var currentTitle: String {
        model.directoryPath.last?.name ?? "根目录"
    }
}
