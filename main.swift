import AppKit
import ServiceManagement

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

func gigabytes(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
}

struct ProcessUsage {
    let name: String
    let cpu: Double
    let memory: UInt64
}

/// Danh sách tiến trình lấy từ `ps` (đọc được cả tiến trình của user khác).
func runningProcesses() -> [ProcessUsage] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-Aceo", "pcpu=,rss=,comm="]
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
        return ProcessUsage(name: String(parts[2]), cpu: cpu, memory: rss * 1024)
    }
}

// MARK: - Status bar

/// Vẽ "icon số%  icon số%" thành một ảnh template, macOS tự đổi màu theo thanh menu.
func statusImage(cpu: Double, memory: Double) -> NSImage {
    // Chữ số đều nhau và chừa sẵn chỗ cho hai chữ số, để các icon bên cạnh không bị xê dịch.
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    ]
    let minTextWidth = ("00%" as NSString).size(withAttributes: attributes).width
    let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    let parts = [("cpu", cpu), ("memorychip", memory)].map { symbol, value in
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) ?? NSImage()
        let text = String(format: "%.0f%%", value) as NSString
        let textWidth = max(minTextWidth, ceil(text.size(withAttributes: attributes).width))
        return (icon: icon, text: text, textWidth: textWidth)
    }

    let iconGap: CGFloat = 3
    let groupGap: CGFloat = 8
    let width = parts.reduce(groupGap) { $0 + $1.icon.size.width + iconGap + $1.textWidth }
    let image = NSImage(size: NSSize(width: ceil(width), height: 18), flipped: false) { rect in
        var x: CGFloat = 0
        for part in parts {
            let size = part.icon.size
            part.icon.draw(in: NSRect(
                x: x, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
            x += size.width + iconGap
            let textHeight = part.text.size(withAttributes: attributes).height
            part.text.draw(
                at: NSPoint(x: x, y: (rect.height - textHeight) / 2), withAttributes: attributes)
            x += part.textWidth + groupGap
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
    private var cpu = CPUUsage()
    private var memory = MemoryUsage.read()

    private let cpuItem = NSMenuItem()
    private let memoryItem = NSMenuItem()
    private let memoryDetailItem = NSMenuItem()
    private let swapItem = NSMenuItem()
    private let topCPUItems = (0..<5).map { _ in NSMenuItem() }
    private let topMemoryItems = (0..<5).map { _ in NSMenuItem() }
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

        [cpuItem, memoryItem, memoryDetailItem, swapItem].forEach(menu.addItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Tốn CPU nhất", action: nil, keyEquivalent: ""))
        topCPUItems.forEach(menu.addItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Tốn RAM nhất", action: nil, keyEquivalent: ""))
        topMemoryItems.forEach(menu.addItem)

        menu.addItem(.separator())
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
        menu.addItem(intervalRoot)

        loginItem.title = "Mở cùng máy"
        loginItem.action = #selector(toggleLogin)
        loginItem.target = self
        menu.addItem(loginItem)

        let monitor = NSMenuItem(
            title: "Mở Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        monitor.target = self
        menu.addItem(monitor)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(
            title: "Thoát SysBar", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        return menu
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
        cpu = sampler.sample()
        memory = MemoryUsage.read()

        statusItem.button?.image = statusImage(cpu: cpu.total, memory: memory.percent)
        statusItem.button?.setAccessibilityLabel(
            String(format: "CPU %.0f%%, RAM %.0f%%", cpu.total, memory.percent))

        cpuItem.title = String(
            format: "CPU %.1f%%  (user %.1f%% · system %.1f%%)", cpu.total, cpu.user, cpu.system)
        memoryItem.title = "RAM \(gigabytes(memory.used)) / \(gigabytes(memory.total))"
        memoryDetailItem.title = "App \(gigabytes(memory.app)) · Wired \(gigabytes(memory.wired))"
            + " · Nén \(gigabytes(memory.compressed))"
        swapItem.title = "Swap \(gigabytes(memory.swap))"
    }

    /// Chỉ chạy `ps` khi người dùng mở menu.
    func menuWillOpen(_ menu: NSMenu) {
        let processes = runningProcesses()

        let byCPU = processes.sorted { $0.cpu > $1.cpu }
        for (index, item) in topCPUItems.enumerated() {
            item.isHidden = index >= byCPU.count
            if !item.isHidden {
                item.title = String(format: "   %.1f%%  ", byCPU[index].cpu) + byCPU[index].name
            }
        }

        let byMemory = processes.sorted { $0.memory > $1.memory }
        for (index, item) in topMemoryItems.enumerated() {
            item.isHidden = index >= byMemory.count
            if !item.isHidden {
                let megabytes = Double(byMemory[index].memory) / 1_048_576
                item.title = String(format: "   %.0f MB  ", megabytes) + byMemory[index].name
            }
        }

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
