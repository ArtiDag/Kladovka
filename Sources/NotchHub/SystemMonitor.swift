import AppKit
import IOKit
import IOKit.ps
import SwiftUI

// MARK: - Данные: процессор, память, диск, датчики, программы

struct ProcessUsage: Identifiable, Equatable {
    let pid: Int
    let name: String
    var cpu: Double      // % всего процессора (все ядра = 100 %)
    var mem: UInt64      // байты
    var id: Int { pid }
}

struct AppUsage: Identifiable, Equatable {
    let name: String
    var cpu: Double
    var mem: UInt64
    var processes: [ProcessUsage]   // свежие сверху по памяти
    var path: String? = nil         // сама программа .app; у служебных процессов её нет
    var id: String { path ?? name }

    /// «com.apple.quicklook.ThumbnailsAgent» → «ThumbnailsAgent»: начало служебного имени у всех одинаковое и ничего не говорит.
    var title: String {
        let parts = name.split(separator: ".")
        return parts.count > 2 && ["com", "org", "net", "io", "ru"].contains(parts[0].lowercased()) ? String(parts[parts.count - 1]) : name
    }
}

struct Temperatures: Equatable {
    var cpu: Double?
    var ssd: Double?
    var battery: Double?
}

struct BatteryHealth: Equatable {
    var health: Double   // 0…1: сколько держит сейчас от паспортной ёмкости
    var cycles: Int
}

struct SystemSnapshot: Equatable {
    var cpu: Double      // % занятости всего процессора
    var cores: Int
    var memTotal: UInt64
    var memUsed: UInt64
    var memWired: UInt64
    var memCompressed: UInt64
    var diskTotal: UInt64
    var diskFree: UInt64
    var temps: Temperatures
    var battery: BatteryHealth?
    var apps: [AppUsage]
    /// Сумма RSS доступных процессов: общие страницы могут учитываться несколько раз.
    /// Не равна физически занятой памяти и не используется для разбивки RAM.
    var appsMem: UInt64
    /// Те же группы, но первые 15 по загрузке процессора.
    var appsByCPU: [AppUsage] = []

    var memApps: UInt64 { memUsed.subtracting(memWired).subtracting(memCompressed) }
    var unlistedProcessMemory: UInt64 { unlistedMemory(besides: apps) }
    func unlistedMemory(besides shown: [AppUsage]) -> UInt64 { appsMem.subtracting(shown.reduce(0) { $0 + $1.mem }) }
    /// Загрузка вне списка: программы ниже первых 15 и служебные процессы macOS
    /// (отрисовка экрана, ядро), чьи цифры система отдельно не отдаёт.
    func unlistedCPU(besides shown: [AppUsage]) -> Double { max(cpu - shown.reduce(0) { $0 + $1.cpu }, 0) }
    var memAvailable: UInt64 { memTotal.subtracting(memUsed) }
    var diskUsed: UInt64 { diskTotal.subtracting(diskFree) }
}

extension UInt64 {
    func subtracting(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
}

enum SystemStats {
    /// Снимок без подпроцессов: процессор и память по процессам читаются напрямую через
    /// libproc (proc_pidinfo) — миллисекунды вместо `top -l 2 -s 1` (2–4 с на каждый тик).
    /// CPU считается дельтой тиков между соседними замерами, как Мониторинг системы.
    private struct ProcFns {
        let listPids: @convention(c) (UInt32, UInt32, UnsafeMutableRawPointer?, Int32) -> Int32
        let taskInfo: @convention(c) (Int32, Int32, UInt64, UnsafeMutableRawPointer?, Int32) -> Int32
        let procName: @convention(c) (Int32, UnsafeMutablePointer<CChar>?, UInt32) -> Int32
        let procPath: @convention(c) (Int32, UnsafeMutablePointer<CChar>?, UInt32) -> Int32
    }
    private static let fns: ProcFns? = {
        guard let h = dlopen(nil, RTLD_LAZY),
              let a = dlsym(h, "proc_listpids"), let b = dlsym(h, "proc_pidinfo"), let c = dlsym(h, "proc_name"), let d = dlsym(h, "proc_pidpath")
        else { return nil }
        return ProcFns(listPids: unsafeBitCast(a, to: (@convention(c) (UInt32, UInt32, UnsafeMutableRawPointer?, Int32) -> Int32).self),
                       taskInfo: unsafeBitCast(b, to: (@convention(c) (Int32, Int32, UInt64, UnsafeMutableRawPointer?, Int32) -> Int32).self),
                       procName: unsafeBitCast(c, to: (@convention(c) (Int32, UnsafeMutablePointer<CChar>?, UInt32) -> Int32).self),
                       procPath: unsafeBitCast(d, to: (@convention(c) (Int32, UnsafeMutablePointer<CChar>?, UInt32) -> Int32).self))
    }()

    /// struct proc_taskinfo из libproc.h — размер и порядок полей важны.
    private struct proc_taskinfo {
        var pti_virtual_size: UInt64 = 0, pti_resident_size: UInt64 = 0
        var pti_total_user: UInt64 = 0, pti_total_system: UInt64 = 0
        var pti_threads_user: UInt64 = 0, pti_threads_system: UInt64 = 0
        var pti_policy: Int32 = 0, pti_faults: Int32 = 0, pti_pageins: Int32 = 0
        var pti_copy_on_write_faults: Int32 = 0, pti_messages_sent: Int32 = 0, pti_messages_received: Int32 = 0
        var pti_syscalls_mach: Int32 = 0, pti_syscalls_unix: Int32 = 0, pti_csw: Int32 = 0
        var pti_threadnum: Int32 = 0, pti_numrunning: Int32 = 0, pti_priority: Int32 = 0
    }

    private static var prevProc: [Int: (user: UInt64, sys: UInt64)] = [:]
    private static var prevHost: (busy: UInt64, idle: UInt64)?
    private static var prevUptime: TimeInterval?
    // A recreated monitor can start while an earlier detached sample finishes.
    // Their shared counters must never be read or mutated concurrently.
    private static let sampleLock = NSLock()
    private static var timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t
    }()
    private static let cores = max(ProcessInfo.processInfo.activeProcessorCount, 1)

    static func sample() -> SystemSnapshot? {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard let fns else { return nil }
        let uptime = ProcessInfo.processInfo.systemUptime
        let dt = max(uptime - (prevUptime ?? uptime), 0.001)
        prevUptime = uptime

        // Общий процессор: тики host_statistics, дельта к прошлому замеру.
        var cpu = 0.0
        if let host = hostTicks() {
            let busy = (host.user &+ host.sys) &+ host.nice
            if let prev = prevHost {
                let dBusy = busy &- prev.busy, dIdle = host.idle &- prev.idle
                let total = dBusy &+ dIdle
                if total > 0 { cpu = Double(dBusy) / Double(total) * 100 }
            }
            prevHost = (busy, host.idle)
        }

        // Процессы: один проход по libproc. CPU — дельта mach-времени процесса.
        let count = fns.listPids(1, 0, nil, 0)   // PROC_ALL_PIDS
        guard count > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(count))
        let got = pids.withUnsafeMutableBytes { fns.listPids(1, 0, $0.baseAddress, Int32(count * 4)) }
        guard got > 0 else { return nil }

        var byPID: [Int: (cpu: Double, mem: UInt64)] = [:]
        for pid in pids where pid > 0 {
            var ti = proc_taskinfo()
            let sz = withUnsafeMutablePointer(to: &ti) {
                fns.taskInfo(pid, 4, 0, $0, Int32(MemoryLayout<proc_taskinfo>.size))   // PROC_PIDTASKINFO
            }
            guard sz == MemoryLayout<proc_taskinfo>.size else { continue }
            var usage = 0.0
            // A PID can be reused after its old process exits. A smaller CPU
            // counter starts a new baseline instead of wrapping to UInt64.max.
            if let prev = prevProc[Int(pid)], ti.pti_total_user >= prev.user, ti.pti_total_system >= prev.sys {
                let d = (ti.pti_total_user - prev.user) + (ti.pti_total_system - prev.sys)
                let sec = Double(d) * Double(timebase.numer) / Double(timebase.denom) / 1e9
                usage = sec / dt * 100 / Double(cores)   // доля всего процессора (100 % = все ядра)
            }
            prevProc[Int(pid)] = (ti.pti_total_user, ti.pti_total_system)
            if ti.pti_resident_size > 0 { byPID[Int(pid)] = (max(usage, 0), ti.pti_resident_size) }
        }
        prevProc = prevProc.filter { byPID[$0.key] != nil }   // умершие процессы выкидываем

        // Служебные процессы лежат внутри своей программы .app — по этому пути их и собираем.
        var groups: [String: AppUsage] = [:]
        for (pid, v) in byPID {
            let path = procPathStr(fns, pid32: Int32(pid))
            let full = fullName(procNameStr(fns, pid32: Int32(pid)), path: path), app = appPath(path)
            let name = app.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? appName(full)
            var g = groups[app ?? name] ?? AppUsage(name: name, cpu: 0, mem: 0, processes: [], path: app)
            g.cpu += v.cpu
            g.mem += v.mem
            g.processes.append(ProcessUsage(pid: pid, name: full, cpu: v.cpu, mem: v.mem))
            groups[app ?? name] = g
        }
        let all = groups.values.filter { $0.mem > 0 }
            .map { a -> AppUsage in var a = a; a.processes.sort { $0.mem > $1.mem }; return a }
            .sorted { $0.mem > $1.mem }
        let apps = all.prefix(15)

        let appsMem = groups.values.reduce(UInt64(0)) { $0 + $1.mem }
        guard let m = memory(), m.used > 0 else { return nil }
        let disk = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])

        return SystemSnapshot(cpu: cpu, cores: cores, memTotal: ProcessInfo.processInfo.physicalMemory,
                              memUsed: m.used, memWired: m.wired, memCompressed: m.compressed,
                              diskTotal: UInt64(max(disk?.volumeTotalCapacity ?? 0, 0)),
                              diskFree: UInt64(max(disk?.volumeAvailableCapacityForImportantUsage ?? 0, 0)),
                              temps: Sensors.read(), battery: Battery.health(), apps: Array(apps), appsMem: appsMem,
                              appsByCPU: Self.topByCPU(all))
    }

    static func topByCPU(_ apps: [AppUsage]) -> [AppUsage] {
        Array(apps.sorted { $0.cpu == $1.cpu ? $0.mem > $1.mem : $0.cpu > $1.cpu }.prefix(15)).map { app in
            var app = app
            app.processes.sort { $0.cpu == $1.cpu ? $0.mem > $1.mem : $0.cpu > $1.cpu }
            return app
        }
    }

    private static func hostTicks() -> (user: UInt64, sys: UInt64, nice: UInt64, idle: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return (UInt64(info.cpu_ticks.0), UInt64(info.cpu_ticks.1), UInt64(info.cpu_ticks.3), UInt64(info.cpu_ticks.2))
    }

    private static func procNameStr(_ fns: ProcFns, pid32: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        let n = fns.procName(pid32, &buf, 256)
        guard n > 0 else { return "PID \(pid32)" }
        return (String(cString: buf) as NSString).lastPathComponent
    }

    private static func procPathStr(_ fns: ProcFns, pid32: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return fns.procPath(pid32, &buf, 4096) > 0 ? String(cString: buf) : ""
    }

    /// Самая внешняя .app на пути: «…/Google Chrome.app/…/Google Chrome Helper.app/…» → «…/Google Chrome.app».
    static func appPath(_ path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// Система обрезает имя процесса на 32 байтах, а русская буква занимает два: «Яндекс Музыка Helpe». Полное имя — в пути.
    static func fullName(_ name: String, path: String) -> String {
        let file = (path as NSString).lastPathComponent
        return name.utf8.count >= 30 && file.hasPrefix(name) ? file : name
    }

    /// Занятая память — как «Использовано памяти» в Мониторинге системы: память программ + системная + сжатая.
    private static func memory() -> (used: UInt64, wired: UInt64, compressed: UInt64)? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(vm.internal_page_count).subtracting(UInt64(vm.purgeable_count)) * page
        let wired = UInt64(vm.wire_count) * page
        let compressed = UInt64(vm.compressor_page_count) * page
        return (app + wired + compressed, wired, compressed)
    }

    private static func appName(_ name: String) -> String {
        if let r = name.range(of: " Helper") { return String(name[..<r.lowerBound]) }
        return name
    }
}

// MARK: - Датчики температуры (Apple Silicon)

/// Те же датчики, что читают похожие утилиты: IOHIDEventSystem, без пароля и разрешений.
/// Процессор — самый горячий из «PMU tdie», SSD — «NAND», батарея — «gas gauge battery». На Intel датчиков нет.
enum Sensors {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias FloatValueFn = @convention(c) (AnyObject, Int32) -> Double

    private struct Fns {
        let create: CreateFn, setMatching: SetMatchingFn, copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn, copyEvent: CopyEventFn, floatValue: FloatValueFn
    }

    private static let fns: Fns? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func f<T>(_ name: String, _ t: T.Type) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: t) } }
        guard let a = f("IOHIDEventSystemClientCreate", CreateFn.self),
              let b = f("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let c = f("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let d = f("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let e = f("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let g = f("IOHIDEventGetFloatValue", FloatValueFn.self) else { return nil }
        return Fns(create: a, setMatching: b, copyServices: c, copyProperty: d, copyEvent: e, floatValue: g)
    }()

    static func read() -> Temperatures {
        guard let f = fns, let client = f.create(kCFAllocatorDefault)?.takeRetainedValue() else { return Temperatures() }
        f.setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = f.copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return Temperatures() }
        var cpu: [Double] = [], ssd: [Double] = [], battery: [Double] = []
        for s in services {
            guard let name = f.copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = f.copyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }   // 15 — температура
            let t = f.floatValue(event, 15 << 16)
            guard (1...130).contains(t) else { continue }   // выключенные датчики отдают −1 и мусор
            if name.contains("tdie") { cpu.append(t) }
            else if name.contains("NAND") { ssd.append(t) }
            else if name.contains("battery") { battery.append(t) }
        }
        return Temperatures(cpu: cpu.max(), ssd: ssd.max(), battery: battery.max())
    }
}

enum Battery {
    /// Здоровье и циклы из AppleSmartBattery. У Mac без батареи — nil.
    static func health() -> BatteryHealth? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        func prop(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        let data = prop("BatteryData") as? [String: Any]
        func int(_ key: String) -> Int? { (prop(key) as? Int) ?? (data?[key] as? Int) }
        guard let raw = int("AppleRawMaxCapacity"), let design = int("DesignCapacity"), design > 0 else { return nil }
        return BatteryHealth(health: min(Double(raw) / Double(design), 1), cycles: int("CycleCount") ?? 0)
    }
}

/// Опрос раз в 2 секунды — только пока открыта вкладка.
@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot: SystemSnapshot?
    /// Последние 10 минут загрузки процессора (замер раз в 2 с) — для графика, только в памяти.
    @Published private(set) var cpuHistory: [Double] = []
    /// Цвет и значок закреплены за программой, пока открыт монитор.
    @Published private(set) var colors = ShareColors()
    private var icons: [String: NSImage] = [:]
    private var timer: Timer?
    private var busy = false
    private let isSample: Bool

    init(sample: SystemSnapshot? = nil, history: [Double] = []) {
        isSample = sample != nil
        if let sample { snapshot = sample; cpuHistory = history; colors.update(sample.apps.map(\.id)) }
    }

    func icon(_ app: AppUsage) -> NSImage? {
        guard let path = app.path else { return nil }
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path).flattened(side: 16)
        icons[path] = icon
        return icon
    }

    func start() {
        guard timer == nil, !isSample else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard !busy else { return }
        busy = true
        Task {
            let s = await Shell.background { SystemStats.sample() }
            if let s {
                snapshot = s
                colors.update(s.apps.map(\.id))
                cpuHistory.append(s.cpu)
                if cpuHistory.count > 300 { cpuHistory.removeFirst(cpuHistory.count - 300) }
            }
            busy = false
        }
    }
}

/// Кому из пяти самых тяжёлых программ какой цвет. Он не меняется, когда программы меняются местами:
/// иначе полоса перекрашивалась бы каждые две секунды.
struct ShareColors: Equatable {
    private(set) var slots = [String?](repeating: nil, count: Theme.apps.count)

    /// programs — от самой тяжёлой к лёгкой.
    mutating func update(_ programs: [String]) {
        let top = programs.prefix(slots.count)
        for i in slots.indices where slots[i].map({ !top.contains($0) }) ?? false { slots[i] = nil }
        for id in top where !slots.contains(id) { if let free = slots.firstIndex(of: nil) { slots[free] = id } }
    }

    func color(_ id: String) -> Color { slots.firstIndex(of: id).map { Theme.apps[$0] } ?? Theme.otherShare }
}

// MARK: - Низкий заряд батареи

/// Внутренняя батарея упала до 15 / 10 / 5 % — «выезд» с предупреждением (включается в Настройках → События).
struct BatteryWarningThresholds {
    private var lastThreshold = 100

    /// На зарядке молчим, а как отключили — предупреждаем заново.
    mutating func consume(percent: Int, pluggedIn: Bool = false) -> Int? {
        guard (0...100).contains(percent) else { return nil }
        if percent > 20 || pluggedIn { lastThreshold = 100; return nil }
        guard let threshold = [5, 10, 15].first(where: { percent <= $0 }), threshold < lastThreshold else { return nil }
        lastThreshold = threshold
        return percent
    }
}

@MainActor
final class PowerMonitor {
    var onLow: (@MainActor (Int) -> Void)?

    private var warnings = BatteryWarningThresholds()
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        // The owner attaches onLow immediately after construction.
        Task { [weak self] in self?.check() }
    }

    private func check() {
        guard Prefs.bool(Prefs.batteryWarnings), let battery = Self.battery() else { return }
        if let warning = warnings.consume(percent: battery.percent, pluggedIn: battery.pluggedIn) { onLow?(warning) }
    }

    /// Заряд встроенной батареи и подключено ли питание; у Mac без батареи — nil.
    static func battery() -> (percent: Int, pluggedIn: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() else { return nil }
        // Элементы списка — внутренние дескрипторы источников питания, а не CF-объекты:
        // обходим массив через C-API, иначе ARC отпустит их как объекты и упадёт в CFRelease.
        for i in 0..<CFArrayGetCount(list) {
            let ps = unsafeBitCast(CFArrayGetValueAtIndex(list, i), to: CFTypeRef.self)
            // словарь описания нам не принадлежит (+0) — берём без retain
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (current * 100 / max, (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
        }
        return nil
    }
}

// MARK: - Вкладка «Мониторинг»

struct MonitorView: View {
    enum Page { case apps, cleanup }

    @StateObject private var monitor: SystemMonitor
    @StateObject private var cleaner = Cleaner()
    @StateObject private var page = Box(Page.apps)
    @StateObject private var openApp = Box<String?>(nil)
    @AppStorage(Prefs.monitorSortByCPU) private var sortByCPU = false

    /// Пример вместо живых цифр — для снимков.
    init(sample: SystemSnapshot? = nil, history: [Double] = []) {
        _monitor = StateObject(wrappedValue: SystemMonitor(sample: sample, history: history))
    }

    var body: some View {
        let s = monitor.snapshot
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                cpuBlock(s)
                memoryBlock(s)
                diskBlock(s)
                sensorsBlock(s)
                Spacer(minLength: 0)
                Button {
                    page.value = page.value == .cleanup ? .apps : .cleanup
                } label: {
                    Label(page.value == .cleanup ? tr("Назад к программам", "Back to apps") : tr("Очистка диска…", "Clean up disk…"),
                          systemImage: page.value == .cleanup ? "chevron.left" : "sparkles")
                }
                .buttonStyle(GlassButtonStyle())
            }
            .frame(width: 236)
            .frame(maxHeight: .infinity, alignment: .topLeading)

            Group {
                switch page.value {
                case .apps: appsBlock(s)
                case .cleanup: CleanupView(cleaner: cleaner)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: Слева

    private func header(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: TextSize.body, weight: .semibold))
            Spacer()
            Text(value).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary).monospacedDigit()
        }
    }

    private func cpuBlock(_ s: SystemSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            header(tr("Процессор", "Processor"),
                   s.map { String(format: "%.0f %%", $0.cpu) + " · " + tr("\($0.cores) ядер", "\($0.cores) cores") } ?? "—")
            StackBar(parts: [((s?.cpu ?? 0) / 100, Theme.load(s?.cpu ?? 0))])
            // ломаная за 10 минут: видно, когда нагрузка началась и как прошла
            Sparkline(values: monitor.cpuHistory, color: Theme.load(monitor.cpuHistory.last ?? 0), height: 18)
        }
    }

    private func memoryBlock(_ s: SystemSnapshot?) -> some View {
        let total = Double(max(s?.memTotal ?? 0, 1))
        // Из чего сложилась занятая память: один цвет, от яркого к приглушённому.
        let base = Theme.load(Double(s?.memUsed ?? 0) / total * 100), tones = [base, base.opacity(0.58), base.opacity(0.32)]
        return VStack(alignment: .leading, spacing: 5) {
            header(tr("Память", "Memory"), s.map { "\(memText($0.memUsed)) \(tr("из", "of")) \(memText($0.memTotal))" } ?? "—")
            StackBar(parts: [
                (Double(s?.memApps ?? 0) / total, tones[0]),
                (Double(s?.memWired ?? 0) / total, tones[1]),
                (Double(s?.memCompressed ?? 0) / total, tones[2]),
            ])
            HStack(spacing: 6) {
                memoryLegend(tr("Программы", "Apps"), bytes: s?.memApps, color: tones[0])
                Spacer(minLength: 0)
                memoryLegend(tr("Система", "System"), bytes: s?.memWired, color: tones[1])
                Spacer(minLength: 0)
                memoryLegend(tr("Сжатая", "Compressed"), bytes: s?.memCompressed, color: tones[2])
            }
            .padding(.top, 2)
        }
    }

    private func memoryLegend(_ title: String, bytes: UInt64?, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(Theme.secondary)
                Text(bytes.map(memText) ?? "—").foregroundStyle(Theme.text).monospacedDigit()
            }
        }
        .font(.system(size: TextSize.small)).lineLimit(1).fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func diskBlock(_ s: SystemSnapshot?) -> some View {
        let p = s.map { $0.diskTotal > 0 ? Double($0.diskUsed) / Double($0.diskTotal) * 100 : 0 } ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            header(tr("Диск", "Disk"), s.map { tr("свободно \(diskText($0.diskFree)) из \(diskText($0.diskTotal))", "\(diskText($0.diskFree)) free of \(diskText($0.diskTotal))") } ?? "—")
            StackBar(parts: [(p / 100, Theme.load(p))])
        }
        .help(s.map { tr("Занято \(diskText($0.diskUsed))", "\(diskText($0.diskUsed)) used") } ?? "")
    }

    private func sensorsBlock(_ s: SystemSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                tempChip(tr("ЦП", "CPU"), s?.temps.cpu)
                tempChip("SSD", s?.temps.ssd)
                tempChip(tr("Батарея", "Battery"), s?.temps.battery)
            }
            if let b = s?.battery {
                Text(tr("Батарея: здоровье \(Int((b.health * 100).rounded())) % · \(b.cycles) \(Self.cyclesRu(b.cycles))",
                        "Battery: \(Int((b.health * 100).rounded()))% health · \(b.cycles) cycles"))
                    .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).minimumScaleFactor(0.9)
            }
        }
    }

    /// Цветной сам градусник: спокойный зелёный не кричит, а жар красит и цифру.
    private func tempChip(_ title: String, _ t: Double?) -> some View {
        let color = t.map { Theme.load($0) } ?? Theme.tertiary
        return HStack(spacing: 3) {
            Image(systemName: "thermometer.medium").font(.system(size: TextSize.mini, weight: .medium)).foregroundStyle(color)
            Text("\(title) \(t.map { "\(Int($0.rounded()))°" } ?? "—")").foregroundStyle((t ?? 0) >= 70 ? color : Theme.text)
                .font(.system(size: TextSize.small, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 6).frame(height: 22)
        .background(Capsule().fill(Theme.fill))
    }

    /// «1 цикл», «3 цикла», «5 циклов».
    static func cyclesRu(_ n: Int) -> String {
        let d = n % 10, dd = n % 100
        if d == 1 && dd != 11 { return "цикл" }
        if (2...4).contains(d) && !(12...14).contains(dd) { return "цикла" }
        return "циклов"
    }

    // MARK: Справа — программы

    private func appsBlock(_ s: SystemSnapshot?) -> some View {
        let apps = (sortByCPU ? s?.appsByCPU : s?.apps) ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("Память по программам", "Memory by app")).font(.system(size: TextSize.body, weight: .semibold))
            if let s { shareBar(s) }
            HStack(spacing: 6) {   // тот же шаг, что в строках списка
                Spacer()
                sortHeader(tr("Память", "Memory"), active: !sortByCPU, width: 64) { sortByCPU = false }
                    .help(tr("Сколько памяти занимает программа. Нажми, чтобы отсортировать", "How much memory the app uses. Click to sort"))
                Text(tr("доля", "share")).frame(width: 40, alignment: .trailing)
                    .help(tr("Какая часть памяти всех программ приходится на эту", "This app's part of the memory used by all apps"))
                sortHeader(tr("ЦП", "CPU"), active: sortByCPU, width: 44) { sortByCPU = true }
                    .help(tr("Нажми, чтобы отсортировать по загрузке процессора", "Click to sort by processor load"))
            }
            .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary).padding(.trailing, 6)
            if apps.isEmpty {
                Text(tr("Считаю…", "Measuring…")).font(.system(size: TextSize.small)).foregroundStyle(.secondary)
            }
            ThinScrollView(axis: .vertical) {
                VStack(spacing: 1) {
                    ForEach(apps) { a in
                        appRow(a)
                    }
                    if let s, !apps.isEmpty {
                        HStack(spacing: 6) {
                            Text(tr("Остальное и macOS", "Everything else and macOS")).lineLimit(1)
                                .help(tr("Программы вне списка и служебные процессы macOS, например отрисовка экрана. Память служебных процессов macOS не показывает.", "Apps outside this list and macOS services such as screen drawing. macOS does not report memory for its services."))
                            Spacer(minLength: 4)
                            Text(memText(s.unlistedMemory(besides: apps))).monospacedDigit()
                            Text(share(s.unlistedMemory(besides: apps), of: s.appsMem)).frame(width: 40, alignment: .trailing)
                            Text(cpuText(s.unlistedCPU(besides: apps))).monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                        .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .frame(minHeight: 24)
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }

    private func sortHeader(_ title: String, active: Bool, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(active ? title + " ↓" : title)
                .fontWeight(active ? .semibold : .regular)
                .foregroundStyle(.white.opacity(active ? 0.95 : 0.65))
                .frame(width: width, height: 16, alignment: .trailing).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Цвета совпадают с метками в списке; длины — доли RSS, без пересчёта в физическую RAM.
    private func shareBar(_ s: SystemSnapshot) -> some View {
        let all = Double(max(s.appsMem, 1))
        let top = monitor.colors.slots.compactMap { id in s.apps.first { $0.id == id } }
        let topSum = top.reduce(UInt64(0)) { $0 + $1.mem }
        return StackBar(parts: top.map { (Double($0.mem) / all, monitor.colors.color($0.id)) } + [(Double(s.appsMem.subtracting(topSum)) / all, Theme.otherShare)], height: 4).padding(.vertical, 1)
            .help(tr("Кто сколько занимает из памяти всех программ. Общую память нескольких программ macOS считает у каждой, поэтому сумма бывает больше занятой", "How the memory of all apps is split. macOS counts shared memory once per app, so the sum can exceed the memory in use"))
    }

    @ViewBuilder private func appIcon(_ a: AppUsage) -> some View {
        if let icon = monitor.icon(a) { Image(nsImage: icon).resizable().frame(width: 16, height: 16) } else {
            Image(systemName: "gearshape.fill").font(.system(size: TextSize.small)).foregroundStyle(Theme.tertiary).frame(width: 16, height: 16)
        }
    }

    @ViewBuilder private func appRow(_ a: AppUsage) -> some View {
        let isOpen = openApp.value == a.id
        let expandable = a.processes.count > 1
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: TextSize.mini, weight: .bold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .opacity(expandable ? 0.5 : 0).frame(width: 8)
                RoundedRectangle(cornerRadius: 1.5).fill(monitor.colors.color(a.id)).frame(width: 2, height: 14)
                appIcon(a)
                Text(a.title).lineLimit(1).help(a.name)
                if expandable {
                    Text("\(a.processes.count)").font(.system(size: TextSize.mini)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(memText(a.mem)).frame(width: 64, alignment: .trailing)
                Text(share(a.mem, of: monitor.snapshot?.appsMem ?? 0)).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                Text(cpuText(a.cpu)).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            }
            .font(.system(size: TextSize.small)).monospacedDigit()
            .padding(.vertical, 3).padding(.horizontal, 6)
            .frame(minHeight: 24)
            .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Color.white.opacity(isOpen ? 0.08 : 0)))
            .contentShape(Rectangle())
            .onTapGesture {
                guard expandable else { return }
                withAnimation(.easeOut(duration: 0.2)) { openApp.value = isOpen ? nil : a.id }
            }
            if isOpen {
                ForEach(a.processes.prefix(8)) { p in
                    HStack(spacing: 6) {
                        Text(processLabel(p.name, app: a.name)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(memText(p.mem)).frame(width: 64, alignment: .trailing)
                        Text(share(p.mem, of: monitor.snapshot?.appsMem ?? 0)).frame(width: 40, alignment: .trailing)
                        Text(cpuText(p.cpu)).frame(width: 44, alignment: .trailing)
                    }
                    .font(.system(size: TextSize.small)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.leading, 49).padding(.trailing, 6)
                    .frame(minHeight: 20)
                }
                if a.processes.count > 8 {
                    Text(tr("и ещё \(a.processes.count - 8)", "and \(a.processes.count - 8) more"))
                        .font(.system(size: TextSize.small)).foregroundStyle(.secondary).padding(.leading, 49)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// «Google Chrome Helper (Renderer)» в списке Chrome → «Helper (Renderer)»; сама программа → «основной процесс».
    private func processLabel(_ name: String, app: String) -> String {
        guard name.hasPrefix(app) else { return name }
        let rest = name.dropFirst(app.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? tr("основной процесс", "main process") : rest
    }

    private func share(_ bytes: UInt64, of total: UInt64) -> String {
        let p = Double(bytes) / Double(max(total, 1)) * 100
        return p < 1 ? "<1 %" : percent(p, digits: 0)
    }

    private func cpuText(_ cpu: Double) -> String {
        cpu < 0.1 ? "0 %" : percent(cpu, digits: cpu < 10 ? 1 : 0)
    }

    private func percent(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(Lang.locale)) + " %"
    }
}

/// Полоска, разбитая на части (доли от целого).
struct StackBar: View {
    let parts: [(Double, Color)]
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                HStack(spacing: 0) {
                    ForEach(0..<parts.count, id: \.self) { i in
                        // Оттенки соседей близки, поэтому доли разделяет просвет.
                        let width = g.size.width * CGFloat(min(max(parts[i].0, 0), 1)), split = i < parts.count - 1 && width > 2
                        Rectangle().fill(parts[i].1).frame(width: split ? width - 1 : width).padding(.trailing, split ? 1 : 0)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.4), value: parts.map(\.0))
    }
}

/// Память — в двоичных единицах, место на диске — в десятичных, как в Finder.
func memText(_ bytes: UInt64) -> String { sizeText(bytes, .memory) }
func diskText(_ bytes: UInt64) -> String { sizeText(bytes, .file) }

/// «12,92 ГБ» на языке Кладовки: он бывает не таким, как язык системы. Ноль — цифрой.
private func sizeText(_ bytes: UInt64, _ style: ByteCountFormatStyle.Style) -> String {
    Int64(clamping: bytes).formatted(ByteCountFormatStyle(style: style, allowedUnits: .all, spellsOutZero: false, includesActualByteCount: false, locale: Lang.locale))
        .replacingOccurrences(of: "кБ", with: "КБ").replacingOccurrences(of: "kB", with: "KB")
}

/// Тонкий график последних значений (0…100) — мини-история нагрузки.
struct Sparkline: View {
    let values: [Double]
    var color: Color = .white
    var height: CGFloat = 22

    var body: some View {
        GeometryReader { g in
            let n = values.count
            Path { p in
                guard n > 1 else { return }
                let w = g.size.width, h = g.size.height
                for (i, v) in values.enumerated() {
                    let x = CGFloat(i) / CGFloat(n - 1) * w
                    let y = h - CGFloat(min(max(v, 0), 100)) / 100 * h
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(color.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            // заливка под линией — аккуратнее смотрится на чёрном
            Path { p in
                guard n > 1 else { return }
                let w = g.size.width, h = g.size.height
                p.move(to: CGPoint(x: 0, y: h))
                for (i, v) in values.enumerated() {
                    let x = CGFloat(i) / CGFloat(n - 1) * w
                    let y = h - CGFloat(min(max(v, 0), 100)) / 100 * h
                    p.addLine(to: CGPoint(x: x, y: y))
                }
                p.addLine(to: CGPoint(x: w, y: h))
                p.closeSubpath()
            }
            .fill(color.opacity(0.12))
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.3), value: values.count)
    }
}
