import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Đọc số liệu hệ thống

/// Gọi một lần duy nhất: mỗi lần gọi mach_host_self() lại giữ thêm một port.
let host = mach_host_self()

struct CPUUsage {
    var user = 0.0
    var system = 0.0
    var total: Double { user + system }
}

/// % CPU = chênh lệch tick giữa hai lần đọc (trung bình trên mọi nhân).
final class CPUSampler {
    private var previous = CPUSampler.ticks()

    private static func ticks() -> host_cpu_load_info? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    func sample() -> CPUUsage {
        guard let current = CPUSampler.ticks() else { return CPUUsage() }
        defer { previous = current }
        guard let last = previous else { return CPUUsage() }

        // Thứ tự tick: user, system, idle, nice. Dùng &- vì bộ đếm có thể quay vòng.
        let user = Double(current.cpu_ticks.0 &- last.cpu_ticks.0)
            + Double(current.cpu_ticks.3 &- last.cpu_ticks.3)
        let system = Double(current.cpu_ticks.1 &- last.cpu_ticks.1)
        let idle = Double(current.cpu_ticks.2 &- last.cpu_ticks.2)
        let all = user + system + idle
        guard all > 0 else { return CPUUsage() }
        return CPUUsage(user: user / all * 100, system: system / all * 100)
    }
}

struct MemoryUsage {
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var total = ProcessInfo.processInfo.physicalMemory
    var swap: UInt64 = 0

    /// Cùng công thức "Memory Used" của Activity Monitor.
    var used: UInt64 { app + wired + compressed }
    var percent: Double { Double(used) / Double(total) * 100 }

    static func read() -> MemoryUsage {
        var memory = MemoryUsage()

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            host_page_size(host, &pageSize)
            let page = UInt64(pageSize)
            let internalPages = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            memory.app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
            memory.wired = UInt64(stats.wire_count) * page
            memory.compressed = UInt64(stats.compressor_page_count) * page
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            memory.swap = swap.xsu_used
        }
        return memory
    }
}

/// Mức áp lực bộ nhớ do kernel báo: 1 bình thường, 2 cao, 4 nguy cấp.
enum MemoryPressure: Int32 {
    case normal = 1
    case warning = 2
    case critical = 4

    var label: String {
        switch self {
        case .normal: return "Bình thường"
        case .warning: return "Cao"
        case .critical: return "Nguy cấp"
        }
    }

    var color: Color {
        switch self {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    static func read() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .normal
        }
        return MemoryPressure(rawValue: level) ?? .normal
    }
}

/// Tải trung bình trong 1 phút.
func loadAverage() -> Double {
    var loads = [0.0]
    return getloadavg(&loads, 1) == 1 ? loads[0] : 0
}

func gigabytes(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
}

struct ProcessUsage {
    let path: String
    var name: String { (path as NSString).lastPathComponent }
    let cpu: Double
    let memory: UInt64
}

/// Danh sách tiến trình lấy từ `ps` (đọc được cả tiến trình của user khác).
func runningProcesses() -> [ProcessUsage] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-Aeo", "pcpu=,rss=,comm="]
    task.environment = ["LC_ALL": "en_US.UTF-8", "LC_NUMERIC": "C"]
    let pipe = Pipe()
    task.standardOutput = pipe
    do {
        try task.run()
    } catch {
        NSLog("Cannot run ps: \(error)")
        return []
    }
    // Đọc hết pipe trước khi chờ, tránh ps bị nghẽn khi output dài.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()

    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3, let cpu = Double(parts[0]), let rss = UInt64(parts[1]) else {
            return nil
        }
        return ProcessUsage(path: String(parts[2]), cpu: cpu, memory: rss * 1024)
    }
}

// MARK: - Status bar

/// Vẽ hai cột "nhãn nhỏ trên, số dưới" thành một ảnh template, macOS tự đổi màu theo thanh menu.
func statusImage(cpu: Double, memory: Double) -> NSImage {
    // Chữ số đều nhau và cột đủ rộng cho "100%", để các icon bên cạnh không bị xê dịch.
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
    ]
    let columnWidth = ceil(("100%" as NSString).size(withAttributes: attributes).width)
    let columnGap: CGFloat = 5
    let labelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 7.5, weight: .bold), .kern: 0.4,
    ]
    let columns = [("CPU", cpu), ("RAM", memory)].map {
        (label, value) -> (label: NSString, text: NSAttributedString) in
        // Dấu % nhỏ hơn số để số nổi hơn.
        let text = NSMutableAttributedString(
            string: String(format: "%.0f%%", value), attributes: attributes)
        text.addAttribute(
            .font, value: NSFont.systemFont(ofSize: 7, weight: .medium),
            range: NSRange(location: text.length - 1, length: 1))
        return (label: label as NSString, text: text)
    }

    let size = NSSize(width: columnWidth * 2 + columnGap, height: 22)
    let image = NSImage(size: size, flipped: false) { _ in
        for (index, column) in columns.enumerated() {
            let x = CGFloat(index) * (columnWidth + columnGap)
            column.label.draw(at: NSPoint(x: x, y: 12.5), withAttributes: labelAttributes)
            column.text.draw(at: NSPoint(x: x, y: 1))
        }
        return true
    }
    image.isTemplate = true
    return image
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let sampler = CPUSampler()
    private var timer: Timer?
    private let model = DashboardModel()
    private let loginItem = NSMenuItem()
    private var intervalItems: [NSMenuItem] = []

    private var interval: TimeInterval {
        get {
            let saved = UserDefaults.standard.double(forKey: "interval")
            return saved > 0 ? saved : 2
        }
        set { UserDefaults.standard.set(newValue, forKey: "interval") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.menu = buildMenu()
        update()
        startTimer()
        enableLoginOnFirstLaunch()
    }

    /// Bật "Mở cùng máy" đúng một lần, để sau này người dùng tắt thì không bị bật lại.
    private func enableLoginOnFirstLaunch() {
        let key = "didEnableLogin"
        // Chỉ áp dụng cho bản đã cài, không đăng ký bản chạy thử trong build/.
        guard !UserDefaults.standard.bool(forKey: key),
            Bundle.main.bundlePath.contains("/Applications/")
        else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            NSLog("Cannot enable login item: \(error)")
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let dashboard = NSHostingView(rootView: DashboardView(model: model))
        dashboard.frame.size = dashboard.fittingSize
        let dashboardItem = NSMenuItem()
        dashboardItem.view = dashboard
        menu.addItem(dashboardItem)
        menu.addItem(.separator())

        let monitor = NSMenuItem(
            title: "Mở Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        monitor.target = self
        monitor.image = menuIcon("waveform.path.ecg")
        menu.addItem(monitor)

        let settingsMenu = NSMenu()
        let intervalMenu = NSMenu()
        for seconds in [1, 2, 5] {
            let item = NSMenuItem(
                title: "\(seconds) giây", action: #selector(changeInterval), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            item.state = Double(seconds) == interval ? .on : .off
            intervalMenu.addItem(item)
            intervalItems.append(item)
        }
        let intervalRoot = NSMenuItem(title: "Chu kỳ cập nhật", action: nil, keyEquivalent: "")
        intervalRoot.submenu = intervalMenu
        settingsMenu.addItem(intervalRoot)

        loginItem.title = "Mở cùng máy"
        loginItem.action = #selector(toggleLogin)
        loginItem.target = self
        settingsMenu.addItem(loginItem)

        let settingsRoot = NSMenuItem(title: "Tuỳ chọn", action: nil, keyEquivalent: "")
        settingsRoot.submenu = settingsMenu
        settingsRoot.image = menuIcon("gearshape")
        menu.addItem(settingsRoot)

        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "Thoát Vitals", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        quit.image = menuIcon("power")
        menu.addItem(quit)
        return menu
    }

    private func menuIcon(_ symbol: String) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.update() }
        timer.tolerance = interval * 0.1
        // .common để số vẫn chạy khi menu đang mở.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func update() {
        let cpu = sampler.sample()
        let memory = MemoryUsage.read()
        model.record(cpu: cpu, memory: memory)

        statusItem.button?.image = statusImage(cpu: cpu.total, memory: memory.percent)
        statusItem.button?.setAccessibilityLabel(
            String(format: "CPU %.0f%%, RAM %.0f%%", cpu.total, memory.percent))
    }

    /// Chỉ chạy `ps` khi người dùng mở menu.
    func menuWillOpen(_ menu: NSMenu) {
        // Menu con dùng menu khác nên không kích hoạt hàm này.
        model.record(processes: runningProcesses())
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func changeInterval(_ sender: NSMenuItem) {
        interval = TimeInterval(sender.tag)
        intervalItems.forEach { $0.state = $0 === sender ? .on : .off }
        startTimer()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Cannot change login item: \(error)")
            NSAlert(error: error).runModal()
        }
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(
            URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
}

// MARK: - Khởi động

// `--print`: in số liệu ra terminal rồi thoát, để đối chiếu mà không cần giao diện.
if CommandLine.arguments.contains("--print") {
    let sampler = CPUSampler()
    Thread.sleep(forTimeInterval: 1)
    let cpu = sampler.sample()
    let memory = MemoryUsage.read()
    print(String(format: "CPU %.1f%% (user %.1f, system %.1f)", cpu.total, cpu.user, cpu.system))
    print("RAM \(gigabytes(memory.used)) / \(gigabytes(memory.total))"
        + String(format: " (%.0f%%), swap ", memory.percent) + gigabytes(memory.swap))
    print("Processes: \(runningProcesses().count)")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
