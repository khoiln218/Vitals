import SwiftUI

// MARK: - Bảng số liệu trong menu

/// Dữ liệu mà bảng hiển thị. AppDelegate ghi vào, SwiftUI tự vẽ lại.
final class DashboardModel: ObservableObject {
    static let historyLength = 60
    static let processCount = 5

    @Published var cpu = CPUUsage()
    @Published var history: [CPUUsage] = []
    @Published var load = 0.0
    @Published var memory = MemoryUsage()
    @Published var pressure = MemoryPressure.normal
    @Published var topCPU: [ProcessUsage] = []
    @Published var topMemory: [ProcessUsage] = []
    /// Dòng đang xổ chi tiết, mỗi lúc một dòng.
    @Published var expanded: String?
    /// Dòng đang mở menu chuột phải.
    @Published var contextMenu: String?
    var onQuit: ((ProcessUsage, _ force: Bool) -> Void)?

    func record(cpu: CPUUsage, memory: MemoryUsage) {
        self.cpu = cpu
        self.memory = memory
        history = Array((history + [cpu]).suffix(Self.historyLength))
        load = loadAverage()
        pressure = MemoryPressure.read()
    }

    func record(processes: [ProcessUsage]) {
        let apps = usageByApp(processes)
        topCPU = Array(apps.sorted { $0.cpu > $1.cpu }.prefix(Self.processCount))
        topMemory = Array(apps.sorted { $0.memory > $1.memory }.prefix(Self.processCount))
    }
}

struct DashboardView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(spacing: 10) {
            cpuSection
            Divider()
            memorySection
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(width: 300)
    }

    private var cpuSection: some View {
        Section {
            Header(symbol: "cpu", title: "CPU",
                   detail: String(format: "%d nhân · tải %.2f",
                                  ProcessInfo.processInfo.activeProcessorCount, model.load),
                   percent: model.cpu.total)
            Sparkline(values: model.history, length: DashboardModel.historyLength)
                .frame(height: 32)
            HStack(spacing: 12) {
                Legend(color: .blue, title: "User", value: String(format: "%.1f%%", model.cpu.user))
                Legend(color: .red, title: "System",
                       value: String(format: "%.1f%%", model.cpu.system))
                Spacer()
            }
            ProcessList(model: model, id: "cpu", processes: model.topCPU, amount: { $0.cpu }) {
                String(format: "%.1f%%", $0.cpu)
            }
        }
    }

    private var memorySection: some View {
        let memory = model.memory
        return Section {
            Header(symbol: "memorychip", title: "RAM",
                   detail: "\(gigabytes(memory.used)) / \(gigabytes(memory.total))",
                   percent: memory.percent)
            StackedBar(total: memory.total, segments: [
                (.blue, memory.app), (.orange, memory.wired), (.purple, memory.compressed),
            ])
            .frame(height: 8)
            HStack(spacing: 0) {
                Legend(color: .blue, title: "App", value: gigabytes(memory.app))
                Spacer()
                Legend(color: .orange, title: "Wired", value: gigabytes(memory.wired))
                Spacer()
                Legend(color: .purple, title: "Nén", value: gigabytes(memory.compressed))
            }
            HStack(spacing: 0) {
                Legend(color: model.pressure.color, title: "Áp lực", value: model.pressure.label)
                Spacer()
                Legend(color: .gray, title: "Swap", value: gigabytes(memory.swap))
            }
            ProcessList(model: model, id: "ram", processes: model.topMemory,
                        amount: { Double($0.memory) }, detailValue: { processMemory($0.memory) }) {
                gigabytes($0.memory)
            }
        }
    }
}

/// Icon của app chứa tiến trình (tiến trình phụ dùng icon của app mẹ).
private func processIcon(_ path: String) -> NSImage {
    let file: String
    if let bundle = appBundle(path) {
        file = bundle
    } else {
        file = path.hasPrefix("/") ? path : "/bin/ls"  // icon tệp chạy mặc định
    }
    return NSWorkspace.shared.icon(forFile: file)
}

private func processMemory(_ bytes: UInt64) -> String {
    bytes >= 1_073_741_824
        ? gigabytes(bytes)
        : String(format: "%.0f MB", Double(bytes) / 1_048_576)
}

private struct Section<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
    }
}

private struct Header: View {
    let symbol: String
    let title: String
    let detail: String
    let percent: Double

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundColor(.secondary).frame(width: 16)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
            Spacer()
            Text(String(format: "%.0f%%", percent))
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                // Chỉ tô màu khi đáng chú ý.
                .foregroundColor(percent.rounded() >= 90 ? .red : percent.rounded() >= 75 ? .orange : .primary)
        }
    }
}

private struct Legend: View {
    let color: Color
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).foregroundColor(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11))
        .lineLimit(1)
    }
}

/// Lịch sử CPU, mẫu mới nhất nằm sát mép phải. Trục dọc cố định 0–100%.
/// Vùng đỏ là system, phần xanh chồng lên trên là user.
private struct Sparkline: View {
    let values: [CPUUsage]
    let length: Int

    var body: some View {
        GeometryReader { geometry in
            let total = points(values.map(\.total), in: geometry.size)
            let system = points(values.map(\.system), in: geometry.size)
            if total.count > 1 {
                area(total, height: geometry.size.height).fill(Color.blue.opacity(0.3))
                area(system, height: geometry.size.height).fill(Color.red.opacity(0.45))
                Path { $0.addLines(total) }
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.05)))
    }

    private func points(_ percents: [Double], in size: CGSize) -> [CGPoint] {
        let step = size.width / CGFloat(length - 1)
        let start = size.width - step * CGFloat(max(percents.count - 1, 0))
        return percents.enumerated().map { index, value in
            CGPoint(x: start + step * CGFloat(index),
                    y: size.height * CGFloat(1 - min(max(value, 0), 100) / 100))
        }
    }

    private func area(_ points: [CGPoint], height: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: points[0].x, y: height))
            points.forEach { path.addLine(to: $0) }
            path.addLine(to: CGPoint(x: points[points.count - 1].x, y: height))
            path.closeSubpath()
        }
    }
}

private struct StackedBar: View {
    let total: UInt64
    let segments: [(color: Color, bytes: UInt64)]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments.indices, id: \.self) { index in
                    segments[index].color.frame(
                        width: geometry.size.width * CGFloat(segments[index].bytes)
                            / CGFloat(max(total, 1)))
                }
                Spacer(minLength: 0)
            }
        }
        .background(Color.primary.opacity(0.1))
        .clipShape(Capsule())
    }
}

/// Bắt chuột phải (và Control-click); các cú bấm khác đi xuyên xuống SwiftUI.
private struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    final class Catcher: NSView {
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                event.type == .rightMouseDown
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { action() }
        override func mouseDown(with event: NSEvent) { action() }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
}

private struct QuitMenu: View {
    static let itemHeight: CGFloat = 20
    static let height = itemHeight * 2 + 8

    @ObservedObject var model: DashboardModel
    let app: ProcessUsage
    /// Buộc tắt làm mất dữ liệu chưa lưu nên phải bấm hai lần.
    @State private var confirming = false

    var body: some View {
        let allowed = canQuit(app)
        VStack(spacing: 0) {
            MenuRow(title: "Tắt \(app.name)", enabled: allowed) { quit(force: false) }
            MenuRow(title: confirming ? "Bấm lại để buộc tắt" : "Buộc tắt", enabled: allowed) {
                if confirming { quit(force: true) } else { confirming = true }
            }
        }
        .padding(4)
        .frame(width: 200)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.15)))
        .shadow(radius: 6, y: 2)
    }

    private func quit(force: Bool) {
        model.contextMenu = nil
        model.onQuit?(app, force)
    }
}

private struct MenuRow: View {
    let title: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let highlighted = enabled && hovering
        Text(title)
            .font(.system(size: 12))
            .lineLimit(1)
            .foregroundColor(highlighted ? .white : enabled ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: QuitMenu.itemHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(highlighted ? Color.accentColor : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if enabled { action() } }
    }
}

/// Chiều cao luôn cố định, vì NSMenu không giãn theo khi đang mở (phần dưới sẽ bị cắt).
/// Bấm vào một app thì chi tiết thế chỗ cả danh sách; bấm lại để quay về. Chuột phải để tắt app.
private struct ProcessList: View {
    static let rowHeight: CGFloat = 16
    static let spacing: CGFloat = 2
    static let detailHeight: CGFloat = 15
    static var height: CGFloat {
        CGFloat(DashboardModel.processCount) * (rowHeight + spacing) - spacing
    }

    @ObservedObject var model: DashboardModel
    let id: String
    let processes: [ProcessUsage]
    /// Số dùng để xếp hạng tiến trình con.
    let amount: (ProcessUsage) -> Double
    /// Cách ghi số của tiến trình con, nếu khác dòng tổng của app.
    var detailValue: ((ProcessUsage) -> String)? = nil
    let value: (ProcessUsage) -> String

    var body: some View {
        VStack(spacing: Self.spacing) {
            if let app = processes.first(where: { id + $0.path == model.expanded }) {
                row(app, count: app.processes.count, isExpanded: true)
                    .contentShape(Rectangle())
                    .onTapGesture { model.expanded = nil }
                    .overlay(RightClickCatcher { model.contextMenu = id + app.path })
                details(app)
            } else {
                ForEach(0..<DashboardModel.processCount, id: \.self) { index in
                    let process = index < processes.count ? processes[index] : nil
                    let count = process?.processes.count ?? 0
                    row(process, count: count, isExpanded: false)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let process = process { model.expanded = id + process.path }
                        }
                        .overlay(RightClickCatcher {
                            if let process = process { model.contextMenu = id + process.path }
                        })
                }
            }
        }
        .frame(height: Self.height, alignment: .top)
        .overlay(alignment: .topLeading) { contextMenu }
    }

    /// Menu tự vẽ trong bảng, vì macOS không mở được menu khác khi bảng đang mở.
    @ViewBuilder private var contextMenu: some View {
        if let index = processes.firstIndex(where: { id + $0.path == model.contextMenu }) {
            let app = processes[index]
            // Đang xem chi tiết thì dòng của app nằm trên cùng.
            let row = model.expanded == model.contextMenu ? 0 : index
            let top = CGFloat(row + 1) * (Self.rowHeight + Self.spacing)
            ZStack(alignment: .topLeading) {
                // Bấm ra ngoài để đóng.
                Color.black.opacity(0.001).onTapGesture { model.contextMenu = nil }
                QuitMenu(model: model, app: app)
                    .offset(x: 22, y: min(top, Self.height - QuitMenu.height))
            }
        }
    }

    private func row(_ process: ProcessUsage?, count: Int, isExpanded: Bool) -> some View {
        HStack(spacing: 6) {
            Group {
                if let process = process {
                    Image(nsImage: processIcon(process.path)).resizable()
                } else {
                    Color.clear
                }
            }
            .frame(width: 16, height: 16)
            Text(process?.name ?? " ").lineLimit(1).truncationMode(.middle)
            if count > 1 || isExpanded {
                Text("\(count)").monospacedDigit().foregroundColor(.secondary)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text(process.map(value) ?? " ").monospacedDigit().foregroundColor(.secondary)
        }
        .font(.system(size: 11))
        .frame(height: Self.rowHeight)
    }

    /// Mọi tiến trình của app, tốn nhất ở trên, cuộn trong phần còn lại của danh sách.
    private func details(_ app: ProcessUsage) -> some View {
        let prefix = app.name + " "  // bỏ tên app lặp lại ở đầu tên tiến trình
        let sorted = app.processes.sorted { amount($0) > amount($1) }
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(sorted, id: \.pid) { child in
                    detailRow(
                        child.name.hasPrefix(prefix) ? String(child.name.dropFirst(prefix.count)) : child.name,
                        note: "pid \(child.pid)", value: (detailValue ?? value)(child))
                }
            }
            .padding(.trailing, 10)  // chừa chỗ cho thanh cuộn
        }
        .frame(height: Self.height - Self.rowHeight - Self.spacing)
        .padding(.leading, 22)
    }

    private func detailRow(_ name: String, note: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Text(note).monospacedDigit().opacity(0.6).fixedSize()
            Spacer()
            Text(value).monospacedDigit().fixedSize()
        }
        .font(.system(size: 10))
        .foregroundColor(.secondary)
        .frame(height: Self.detailHeight)
    }
}
