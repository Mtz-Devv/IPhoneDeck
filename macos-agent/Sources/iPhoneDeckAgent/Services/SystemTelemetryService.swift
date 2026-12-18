import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Reads real macOS Apple Silicon CPU, RAM, thermal, battery, network, and audio telemetry with demand-driven sleep.
final class SystemTelemetryService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.iphonedeck.telemetry", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var intervalSeconds: TimeInterval = 2.0
    private var isActive = false

    private var prevUser: UInt32 = 0
    private var prevSystem: UInt32 = 0
    private var prevIdle: UInt32 = 0
    private var prevNice: UInt32 = 0
    private var hasPreviousCPUSample = false

    private var prevNetRxBytes: UInt64 = 0
    private var prevNetTxBytes: UInt64 = 0
    private var prevNetSampleTime: Date?

    private let thermalReader = AppleSiliconThermalReader()
    private let audioService: SystemAudioService
    private let onUpdate: @Sendable (SystemMetricsPayload) -> Void

    init(audioService: SystemAudioService, onUpdate: @escaping @Sendable (SystemMetricsPayload) -> Void) {
        self.audioService = audioService
        self.onUpdate = onUpdate
    }

    func start(intervalSeconds: TimeInterval = 2.0) {
        queue.async { [weak self] in
            guard let self else { return }
            self.intervalSeconds = intervalSeconds
            _ = self.readCPUPercent()
            if self.isActive {
                self.scheduleTimerLocked()
            }
        }
    }

    func setActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self, self.isActive != active else { return }
            self.isActive = active
            if active {
                _ = self.readCPUPercent()
                let initial = self.sampleNow()
                self.onUpdate(initial)
                self.scheduleTimerLocked()
            } else {
                self.timer?.cancel()
                self.timer = nil
            }
        }
    }

    func refreshAudioNow() {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.sampleNow()
            self.onUpdate(snapshot)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.isActive = false
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    private func scheduleTimerLocked() {
        timer?.cancel()
        let newTimer = DispatchSource.makeTimerSource(queue: queue)
        newTimer.schedule(deadline: .now() + intervalSeconds, repeating: intervalSeconds, leeway: .milliseconds(250))
        newTimer.setEventHandler { [weak self] in
            guard let self, self.isActive else { return }
            let metrics = self.sampleNow()
            self.onUpdate(metrics)
        }
        newTimer.resume()
        timer = newTimer
    }

    func sampleNow() -> SystemMetricsPayload {
        let cpu = readCPUPercent()
        let (ramUsed, ramTotal) = readMemoryGB()
        let temp = thermalReader.readTemperatureCelsius(cpuFallbackLoad: cpu)
        let audio = audioService.readSnapshot()
        let (batteryPct, charging) = readBatteryStatus()
        let (rxKBps, txKBps) = readNetworkKBps()

        return SystemMetricsPayload(
            cpuPercent: (cpu * 10.0).rounded() / 10.0,
            ramUsedGb: (ramUsed * 100.0).rounded() / 100.0,
            ramTotalGb: (ramTotal * 100.0).rounded() / 100.0,
            tempCelsius: (temp * 10.0).rounded() / 10.0,
            outputVolume: audio.outputVolume,
            isMicMuted: audio.isMicMuted,
            batteryPercent: batteryPct,
            isCharging: charging,
            netRxKBps: (rxKBps * 10.0).rounded() / 10.0,
            netTxKBps: (txKBps * 10.0).rounded() / 10.0
        )
    }

    private func readNetworkKBps() -> (rxKBps: Double, txKBps: Double) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }

        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            if let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let rawData = iface.ifa_data {
                let name = String(cString: iface.ifa_name)
                if name.hasPrefix("en") {
                    let netData = rawData.assumingMemoryBound(to: if_data.self).pointee
                    totalRx &+= UInt64(netData.ifi_ibytes)
                    totalTx &+= UInt64(netData.ifi_obytes)
                }
            }
            ptr = iface.ifa_next
        }

        let now = Date()
        defer {
            prevNetRxBytes = totalRx
            prevNetTxBytes = totalTx
            prevNetSampleTime = now
        }

        guard let prevTime = prevNetSampleTime else { return (0, 0) }
        let dt = now.timeIntervalSince(prevTime)
        guard dt > 0.1 else { return (0, 0) }

        let rxDiff = totalRx >= prevNetRxBytes ? Double(totalRx - prevNetRxBytes) : 0
        let txDiff = totalTx >= prevNetTxBytes ? Double(totalTx - prevNetTxBytes) : 0
        return ((rxDiff / 1024.0) / dt, (txDiff / 1024.0) / dt)
    }

    private func readBatteryStatus() -> (percent: Int?, isCharging: Bool?) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, nil)
        }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else {
                continue
            }
            let pct = min(100, max(0, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool)
                ?? ((desc[kIOPSPowerSourceStateKey as String] as? String) == (kIOPSACPowerValue as String))
            return (pct, isCharging)
        }
        return (nil, nil)
    }

    private func readCPUPercent() -> Double {
        var cpuLoad = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let result = withUnsafeMutablePointer(to: &cpuLoad) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }

        guard result == KERN_SUCCESS else { return 0.0 }

        let user = cpuLoad.cpu_ticks.0
        let system = cpuLoad.cpu_ticks.1
        let idle = cpuLoad.cpu_ticks.2
        let nice = cpuLoad.cpu_ticks.3

        defer {
            prevUser = user
            prevSystem = system
            prevIdle = idle
            prevNice = nice
            hasPreviousCPUSample = true
        }

        guard hasPreviousCPUSample else { return 0.0 }

        let userDiff = Double(user &- prevUser)
        let systemDiff = Double(system &- prevSystem)
        let idleDiff = Double(idle &- prevIdle)
        let niceDiff = Double(nice &- prevNice)

        let total = userDiff + systemDiff + idleDiff + niceDiff
        guard total > 0 else { return 0.0 }

        let used = userDiff + systemDiff + niceDiff
        return min(max((used / total) * 100.0, 0.0), 100.0)
    }

    private func readMemoryGB() -> (used: Double, total: Double) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824.0

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return (0.0, totalGB)
        }

        let pageSize = Double(sysconf(_SC_PAGESIZE))
        let appPages = Double(vmStats.internal_page_count) - Double(vmStats.purgeable_count)
        let wiredPages = Double(vmStats.wire_count)
        let compressedPages = Double(vmStats.compressor_page_count)
        let usedBytes = max(0.0, (appPages + wiredPages + compressedPages) * pageSize)
        let usedGB = min(usedBytes / 1_073_741_824.0, totalGB)

        return (usedGB, totalGB)
    }
}

private final class AppleSiliconThermalReader {
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> CFTypeRef?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> CFArray?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> CFTypeRef?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> CFTypeRef?
    private typealias GetFloatValueFn = @convention(c) (CFTypeRef, UInt32) -> Double

    private let ioKitHandle: UnsafeMutableRawPointer?
    private let createClient: CreateClientFn?
    private let setMatching: SetMatchingFn?
    private let copyServices: CopyServicesFn?
    private let copyProperty: CopyPropertyFn?
    private let copyEvent: CopyEventFn?
    private let getFloatValue: GetFloatValueFn?

    private var cachedHIDClient: CFTypeRef?

    init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        self.ioKitHandle = handle
        if let handle {
            self.createClient = Self.loadSymbol(handle, "IOHIDEventSystemClientCreate", as: CreateClientFn.self)
            self.setMatching = Self.loadSymbol(handle, "IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self)
            self.copyServices = Self.loadSymbol(handle, "IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self)
            self.copyProperty = Self.loadSymbol(handle, "IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self)
            self.copyEvent = Self.loadSymbol(handle, "IOHIDServiceClientCopyEvent", as: CopyEventFn.self)
            self.getFloatValue = Self.loadSymbol(handle, "IOHIDEventGetFloatValue", as: GetFloatValueFn.self)
        } else {
            self.createClient = nil
            self.setMatching = nil
            self.copyServices = nil
            self.copyProperty = nil
            self.copyEvent = nil
            self.getFloatValue = nil
        }
    }

    deinit {
        cachedHIDClient = nil
        if let ioKitHandle {
            dlclose(ioKitHandle)
        }
    }

    func readTemperatureCelsius(cpuFallbackLoad: Double) -> Double {
        if let hidTemp = readAppleSiliconHIDTemperature(), hidTemp > 10.0, hidTemp < 125.0 {
            return hidTemp
        }
        return thermalStateFallback(cpuLoad: cpuFallbackLoad)
    }

    private func getOrCreateClient() -> CFTypeRef? {
        if let cachedHIDClient {
            return cachedHIDClient
        }
        guard let createClient, let setMatching, let client = createClient(kCFAllocatorDefault) else {
            return nil
        }
        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xFF00,
            "PrimaryUsage": 0x0005
        ]
        setMatching(client, matching as CFDictionary)
        cachedHIDClient = client
        return client
    }

    private func readAppleSiliconHIDTemperature() -> Double? {
        guard let copyServices,
              let copyProperty,
              let copyEvent,
              let getFloatValue,
              let client = getOrCreateClient(),
              let servicesCF = copyServices(client) else {
            return nil
        }

        let count = CFArrayGetCount(servicesCF)
        guard count > 0 else { return nil }

        let tempEventType: Int64 = 15
        let tempField: UInt32 = 15 << 16

        var dieTemps: [Double] = []
        var allTemps: [Double] = []

        for index in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(servicesCF, index) else { continue }
            let service = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()

            guard let event = copyEvent(service, tempEventType, 0, 0) else { continue }
            let temp = getFloatValue(event, tempField)
            guard temp > 15.0 && temp < 120.0 else { continue }

            allTemps.append(temp)

            if let productRef = copyProperty(service, "Product" as CFString) as? String {
                let lower = productRef.lowercased()
                if lower.contains("tdie") || lower.contains("soc") || lower.contains("pacc") || lower.contains("eacc") {
                    dieTemps.append(temp)
                }
            }
        }

        let preferred = dieTemps.isEmpty ? allTemps : dieTemps
        guard !preferred.isEmpty else { return nil }
        return preferred.reduce(0.0, +) / Double(preferred.count)
    }

    private func thermalStateFallback(cpuLoad: Double) -> Double {
        let baseTemp: Double
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: baseTemp = 38.0
        case .fair: baseTemp = 58.0
        case .serious: baseTemp = 76.0
        case .critical: baseTemp = 92.0
        @unknown default: baseTemp = 42.0
        }
        return min(98.0, baseTemp + (cpuLoad * 0.18))
    }

    private static func loadSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
        guard let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }
}
