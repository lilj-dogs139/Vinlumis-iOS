import SwiftUI

struct DeviceRecordsView: View {
    @ObservedObject var client: HermesClient
    let record: ClientWineRecord
    @State private var kind = "samples"
    @State private var items: [DeviceRecordsPage.Item] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var loaded = false
    @State private var message = ""
    @State private var attempt = UUID()
    var body: some View {
        List {
            Section {
                Text("这台设备的全部上报记录，按收到时间排列。断续或异常读数均保留；采样时间未校准的记录单独标明。").font(.caption).foregroundStyle(.secondary)
                Picker("记录类型", selection: $kind) {
                    Text("采样记录").tag("samples")
                    Text("待解析上报").tag("issues")
                }.pickerStyle(.segmented)
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text(item.title).font(.subheadline); Spacer(); Text(item.value).font(.subheadline.monospacedDigit()) }
                    if let at = item.capturedAt {
                        Text("采样 \(at.formatted(date: .abbreviated, time: .standard))").font(.caption)
                    }
                    Text("收到 \(item.receivedAt.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption2).foregroundStyle(.secondary)
                    if !item.note.isEmpty { Text(item.note).font(.caption).foregroundStyle(.orange) }
                    DisclosureGroup("原始记录") {
                        Text(item.raw).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    }.font(.caption)
                }.padding(.vertical, 4)
            }
            Section {
                if loading { ProgressView("正在读取") }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !loading && (cursor != nil || !loaded) {
                    Button(loaded ? "加载更早记录" : "读取记录") { Task { await load(reset: false) } }
                } else if loaded && items.isEmpty && message.isEmpty {
                    Text(kind == "issues" ? "没有待解析的上报" : "服务器尚未收到此设备记录").font(.caption)
                }
            }
        }.navigationTitle("设备采样")
            .task(id: "\(kind):\(client.userID ?? "")") {
                items = []; cursor = nil; loaded = false
                await load(reset: true)
            }
            .refreshable { await load(reset: true) }
            .onDisappear { attempt = UUID() }
    }
    @MainActor private func load(reset: Bool) async {
        if loading && !reset { return }
        let token = UUID(); attempt = token
        let requestedKind = kind
        loading = true; message = ""
        do {
            let page = try await client.deviceRecords(record: record, kind: requestedKind, cursor: reset ? nil : cursor)
            guard attempt == token, requestedKind == kind else { return }
            if reset { items = [] }
            let seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !seen.contains($0.id) })
            cursor = page.nextCursor; loaded = true
        } catch {
            guard attempt == token else { return }
            message = "暂未读到新记录，已显示的数据仍保留；请下拉重试。"
        }
        if attempt == token { loading = false }
    }
}
