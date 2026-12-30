import AppKit
import IOKit.pwr_mgt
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
    var pid: pid_t = 0
    let path: String
    var name: String {
        let file = (path as NSString).lastPathComponent
        return file.hasSuffix(".app") ? String(file.dropLast(4)) : file
    }
    var cpu = 0.0
    var memory: UInt64 = 0
    /// Các tiến trình đã gộp vào app; rỗng với một tiến trình đơn.
    var processes: [ProcessUsage] = []
}

/// Gói .app ngoài cùng chứa file, nên tiến trình phụ được tính cho app mẹ.
func appBundle(_ path: String) -> String? {
    path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
}

/// pid của app "chịu trách nhiệm" cho một tiến trình, ví dụ Safari với các tiến trình WebKit.
/// Hàm này không công khai nên nạp bằng dlsym; không có thì chỉ gộp theo đường dẫn.
private let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
    let anyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    return dlsym(anyImage, "responsibility_get_pid_responsible_for_pid").map {
        unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self)
    }
}()

/// "Memory footprint", cùng số với cột Memory của Activity Monitor.
/// Trả về nil với tiến trình của user khác.
private func footprint(_ pid: pid_t) -> UInt64? {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    return result == 0 ? info.ri_phys_footprint : nil
}

/// Cộng CPU và RAM của các tiến trình thuộc cùng một app. Tiến trình không thuộc app nào
/// được gộp theo file chạy.
func usageByApp(_ processes: [ProcessUsage]) -> [ProcessUsage] {
    let paths = Dictionary(processes.map { ($0.pid, $0.path) }, uniquingKeysWith: { first, _ in first })
    var totals: [String: ProcessUsage] = [:]
    for process in processes {
        var app = appBundle(process.path)
        // Dịch vụ XPC của hệ thống nằm ngoài gói .app nên phải hỏi app nào đang dùng nó.
        // Không áp dụng cho tiến trình khác, để máy ảo chạy từ terminal không bị tính vào IDE.
        if app == nil, process.path.contains(".xpc/") {
            app = responsiblePID.flatMap { paths[$0(process.pid)] }.flatMap(appBundle)
        }
        let key = app ?? process.path
        var total = totals[key] ?? ProcessUsage(path: key)
        total.cpu += process.cpu
        var child = process
        child.memory = footprint(process.pid) ?? process.memory
        total.memory += child.memory
        total.processes.append(child)
        totals[key] = total
    }
    return Array(totals.values)
}

/// Danh sách tiến trình lấy từ `ps` (đọc được cả tiến trình của user khác).
func runningProcesses() -> [ProcessUsage] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-Aeo", "pid=,pcpu=,rss=,comm="]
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
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count == 4, let pid = pid_t(parts[0]), let cpu = Double(parts[1]),
            let rss = UInt64(parts[2])
        else { return nil }
        return ProcessUsage(pid: pid, path: String(parts[3]), cpu: cpu, memory: rss * 1024)
    }
}

// MARK: - Tắt ứng dụng

/// Chỉ tắt được tiến trình của mình. Chừa Vitals (đã có mục Thoát) và loginwindow (tắt là đăng xuất).
func canQuit(_ app: ProcessUsage) -> Bool {
    app.processes.contains { $0.pid == getpid() || $0.name == "loginwindow" } == false
        && app.processes.contains { kill($0.pid, 0) == 0 }
}

/// Tắt thường cho app cơ hội hỏi lưu file; `force` thì dừng ngay mọi tiến trình.
func quit(_ app: ProcessUsage, force: Bool) {
    // Đọc lại danh sách, vì pid lấy lúc mở menu có thể đã thuộc về tiến trình khác.
    guard let current = usageByApp(runningProcesses()).first(where: { $0.path == app.path }),
        canQuit(current)
    else { return }

    let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.path }
    if !force && !running.isEmpty {
        running.forEach { _ = $0.terminate() }
        return
    }
    for process in current.processes where kill(process.pid, force ? SIGKILL : SIGTERM) != 0 {
        NSLog("Cannot quit pid \(process.pid): \(String(cString: strerror(errno)))")
    }
}

// MARK: - Status bar

/// Vẽ icon con chip (CPU) và thanh RAM đặc, số phần trăm khoét rỗng ở giữa. Ảnh template nên macOS tự đổi màu.
/// Khi đang giữ màn hình sáng thì có thêm cái cốc ở bên phải.
func statusImage(cpu: Double, memory: Double, awake: Bool) -> NSImage {
    let iconWidth: CGFloat = 23
    let iconGap: CGFloat = 5
    let height: CGFloat = 22
    // Hai thân cùng kích thước và cùng nằm giữa thanh menu để hai số thẳng hàng.
    let bodyHeight: CGFloat = 11
    let bodyY = (height - bodyHeight) / 2

    func pill(_ rect: NSRect, radius: CGFloat) {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Khoét số ra khỏi thân icon, canh giữa theo cả hai chiều.
    func punchValue(_ value: Double, in body: NSRect) {
        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let text = NSAttributedString(
            string: String(format: "%.0f", value), attributes: [.font: font])

        NSGraphicsContext.current?.compositingOperation = .destinationOut
        // Không có .usesLineFragmentOrigin thì y chính là đường chân chữ, nên số canh giữa chính xác.
        text.draw(with: NSRect(
            x: body.midX - text.size().width / 2, y: body.midY - font.capHeight / 2,
            width: 0, height: 0), options: [])
        NSGraphicsContext.current?.compositingOperation = .sourceOver
    }

    let cup = awake
        ? NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        : nil
    let cupX = iconWidth * 2 + iconGap * 2
    let width = cup.map { cupX + $0.size.width } ?? iconWidth * 2 + iconGap
    let size = NSSize(width: width, height: height)
    let image = NSImage(size: size, flipped: false) { _ in
        NSColor.black.set()

        // CPU: con chip với các chân bo tròn ở trên và dưới.
        let chip = NSRect(x: 0, y: bodyY, width: iconWidth, height: bodyHeight)
        pill(chip, radius: 3)
        for offset in [-7.5, -2.5, 2.5, 7.5] {
            let x = chip.midX + offset - 0.75
            pill(NSRect(x: x, y: chip.maxY - 1, width: 1.5, height: 2.5), radius: 0.75)
            pill(NSRect(x: x, y: chip.minY - 1.5, width: 1.5, height: 2.5), radius: 0.75)
        }
        punchValue(cpu, in: chip)

        // RAM: thanh nhớ có khuyết hai bên và hàng chân tiếp xúc ở đáy, chừa khe khoá ở giữa.
        let stick = NSRect(x: iconWidth + iconGap, y: bodyY, width: iconWidth, height: bodyHeight)
        pill(stick, radius: 2)
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        for x in [stick.minX, stick.maxX] {
            NSBezierPath(ovalIn: NSRect(x: x - 1.3, y: stick.midY - 1.3, width: 2.6, height: 2.6)).fill()
        }
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        for offset in [-7.5, -4.0, 4.0, 7.5] {
            pill(NSRect(x: stick.midX + offset - 1, y: stick.minY - 1.5, width: 2, height: 2.5), radius: 0.5)
        }
        punchValue(memory, in: stick)

        if let cup {
            cup.draw(in: NSRect(
                x: cupX, y: (height - cup.size.height) / 2,
                width: cup.size.width, height: cup.size.height))
        }
        return true
    }
    image.isTemplate = true
    return image
}

/// Swift không đọc được macro kIOPMMessageClamshellStateChange nên phải ghi thẳng giá trị.
let lidMessage: UInt32 = 0xE003_4100

/// macOS gọi hàm này khi nắp máy đóng hoặc mở; bit 0 của `argument` là 1 khi nắp đóng.
func lidCallback(
    context: UnsafeMutableRawPointer?, service: io_service_t, message: UInt32,
    argument: UnsafeMutableRawPointer?
) {
    guard message == lidMessage, let context else { return }
    let closed = Int(bitPattern: argument) & Int(kClamshellStateBit) != 0
    Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().lidChanged(closed: closed)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let sampler = CPUSampler()
    private var timer: Timer?
    private var refreshTimer: Timer?
    private let model = DashboardModel()
    private let loginItem = NSMenuItem()
    private let awakeItem = NSMenuItem()
    /// Khác nil khi đang giữ màn hình sáng. Không lưu lại, để không vô tình hao pin sau lần mở app sau.
    private var awakeActivity: NSObjectProtocol?
    private var lidClosed = false
    private var lidNotifier: io_object_t = 0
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
        model.onQuit = { [weak self] app, force in self?.quitKeepingMenu(app, force: force) }
        update()
        startTimer()
        // Khoá máy thì thôi giữ màn hình sáng. Cần .deliverImmediately vì app nền bị hoãn thông báo.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(screenLocked), name: .init("com.apple.screenIsLocked"),
            object: nil, suspensionBehavior: .deliverImmediately)
        watchLid()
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

        awakeItem.title = "Giữ màn hình luôn sáng"
        awakeItem.action = #selector(toggleAwake)
        awakeItem.target = self
        awakeItem.image = menuIcon("cup.and.saucer")
        menu.addItem(awakeItem)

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
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        let cpu = model.cpu.total
        let memory = model.memory.percent
        let awake = awakeActivity != nil
        statusItem.button?.image = statusImage(cpu: cpu, memory: memory, awake: awake)
        statusItem.button?.setAccessibilityLabel(
            String(format: "CPU %.0f%%, RAM %.0f%%", cpu, memory) + (awake ? ", đang giữ màn hình sáng" : ""))
    }

    /// Chỉ chạy `ps` khi người dùng mở menu.
    func menuWillOpen(_ menu: NSMenu) {
        // Menu con dùng menu khác nên không kích hoạt hàm này.
        model.record(processes: runningProcesses())
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    /// Lần mở sau bắt đầu lại với danh sách thu gọn.
    func menuDidClose(_ menu: NSMenu) {
        model.expanded = nil
        model.contextMenu = nil
        refreshTimer?.invalidate()
    }

    /// Tắt app mà vẫn giữ bảng mở. App lớn có thể mất vài giây mới thoát hết, nên đọc lại
    /// danh sách mỗi giây trong 15 giây, hoặc tới khi đóng bảng.
    private func quitKeepingMenu(_ app: ProcessUsage, force: Bool) {
        quit(app, force: force)
        refreshTimer?.invalidate()
        var remaining = 15
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            self?.model.record(processes: runningProcesses())
            remaining -= 1
            if remaining == 0 { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    @objc private func changeInterval(_ sender: NSMenuItem) {
        interval = TimeInterval(sender.tag)
        intervalItems.forEach { $0.state = $0 === sender ? .on : .off }
        startTimer()
    }

    /// Chặn màn hình tự tắt và máy tự ngủ khi để yên. macOS tự bỏ chặn khi app thoát.
    private func setAwake(_ awake: Bool) {
        if let activity = awakeActivity {
            ProcessInfo.processInfo.endActivity(activity)
            awakeActivity = nil
        }
        if awake {
            awakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                reason: "Vitals keep display on")
        }
        awakeItem.state = awake ? .on : .off
        updateStatusIcon()
    }

    @objc private func toggleAwake() {
        setAwake(awakeActivity == nil)
    }

    @objc private func screenLocked() {
        setAwake(false)
    }

    private func watchLid() {
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        let result = IOServiceAddInterestNotification(
            port, root, kIOGeneralInterest, lidCallback,
            Unmanaged.passUnretained(self).toOpaque(), &lidNotifier)
        IOObjectRelease(root)
        if result != KERN_SUCCESS { NSLog("Cannot watch lid: \(result)") }
    }

    /// Chỉ tắt đúng lúc nắp vừa đóng, để vẫn bật lại được khi gập máy dùng màn hình ngoài.
    func lidChanged(closed: Bool) {
        if closed && !lidClosed { setAwake(false) }
        lidClosed = closed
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
    let processes = runningProcesses()
    print("Processes: \(processes.count)")
    let apps = usageByApp(processes)
    print("Top CPU:")
    for app in apps.sorted(by: { $0.cpu > $1.cpu }).prefix(DashboardModel.processCount) {
        print(String(format: "  %.1f%% ", app.cpu) + app.name)
    }
    print("Top RAM:")
    for app in apps.sorted(by: { $0.memory > $1.memory }).prefix(DashboardModel.processCount) {
        print("  \(gigabytes(app.memory)) \(app.name) (\(app.processes.count) tiến trình)")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
