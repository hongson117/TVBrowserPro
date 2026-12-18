import Foundation
import os
import TVBrowserCore
import UIKit

/// Central runtime telemetry and diagnostic logger for TV Browser Pro.
/// Stores bounded logs in memory, persists crash reports across launches,
/// captures stdout/stderr, and fans out live entries to SSE subscribers on port :8090.
final class TVBPLogger: @unchecked Sendable {
    static let shared = TVBPLogger()

    let buffer = LogRingBuffer(capacity: 2500)
    let crashLogPath: String
    private(set) var previousCrashReport: String?

    private let osLogger = os.Logger(subsystem: "vn.tvbrowserpro.appletv", category: "runtime")
    private let subscriberLock = NSLock()
    private var subscribers: [UUID: @Sendable (LogEntry) -> Void] = [:]
    private var healthProvider: (@Sendable () -> [String: Any])?
    private var started = false

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.crashLogPath = docs.appendingPathComponent("last_crash.log").path
    }

    func bootstrap() {
        guard !started else { return }
        started = true

        previousCrashReport = TVBPReadPreviousCrashLog(crashLogPath)
        TVBPInstallCrashHandlers(crashLogPath)

        TVBPStartStdioLogCapture { [weak self] streamName, line in
            let level: LogLevel = (streamName == "STDERR") ? .warn : .debug
            self?.recordInternal(level: level, category: streamName, message: line, mirrorToOSLog: false)
        }

        let dev = UIDevice.current
        info("BOOT", "TV Browser Pro starting on \(dev.model) / \(dev.systemName) \(dev.systemVersion)")
        let wkInfo = TVBPWebKitView.runtimeInfo()
        if wkInfo.available {
            info("WEBKIT", "Runtime ready: \(wkInfo.diagnosticSummary)")
        } else {
            error("WEBKIT", "Runtime unavailable: \(wkInfo.diagnosticSummary)")
        }
        if let crash = previousCrashReport, !crash.isEmpty {
            warn("CRASH", "Previous session crash report detected (\(crash.count) chars). Read via GET /crash")
        }
    }

    func setHealthProvider(_ provider: @escaping @Sendable () -> [String: Any]) {
        subscriberLock.lock()
        healthProvider = provider
        subscriberLock.unlock()
    }

    func collectHealthSnapshot(logPort: UInt16, remotePort: UInt16) -> [String: Any] {
        subscriberLock.lock()
        let custom = healthProvider?() ?? [:]
        subscriberLock.unlock()

        let wkInfo = TVBPWebKitView.runtimeInfo()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

        var base: [String: Any] = [
            "app": "TV Browser Pro",
            "version": version,
            "build": build,
            "lanIP": LANAddressResolver.localIPv4Address() ?? "unknown",
            "logPort": Int(logPort),
            "remotePort": Int(remotePort),
            "memoryMB": round(TVBPCurrentMemoryUsageMB() * 10) / 10,
            "bufferedLogs": buffer.count,
            "hasPreviousCrash": (previousCrashReport != nil && !(previousCrashReport?.isEmpty ?? true)),
            "webkitAvailable": wkInfo.available,
            "webkitPath": wkInfo.loadedFrameworkPath,
            "webkitMediaFlags": wkInfo.enabledMediaFlags,
            "privacyStanceShimInstalled": TVBPPrivacyStanceShimInstalled(),
            "timestamp": LogRingBuffer.formatTimestamp(Date())
        ]
        for (k, v) in custom {
            base[k] = v
        }
        return base
    }

    func clearCrashReport() {
        TVBPClearCrashLog(crashLogPath)
        previousCrashReport = nil
        info("CRASH", "Cleared stored previous crash report")
    }

    func debug(_ category: String, _ message: String) {
        recordInternal(level: .debug, category: category, message: message, mirrorToOSLog: true)
    }

    func info(_ category: String, _ message: String) {
        recordInternal(level: .info, category: category, message: message, mirrorToOSLog: true)
    }

    func warn(_ category: String, _ message: String) {
        recordInternal(level: .warn, category: category, message: message, mirrorToOSLog: true)
    }

    func error(_ category: String, _ message: String) {
        recordInternal(level: .error, category: category, message: message, mirrorToOSLog: true)
    }

    func log(level: LogLevel, category: String, message: String) {
        recordInternal(level: level, category: category, message: message, mirrorToOSLog: true)
    }

    func subscribe(_ handler: @escaping @Sendable (LogEntry) -> Void) -> UUID {
        let id = UUID()
        subscriberLock.lock()
        subscribers[id] = handler
        subscriberLock.unlock()
        return id
    }

    func unsubscribe(_ id: UUID) {
        subscriberLock.lock()
        subscribers.removeValue(forKey: id)
        subscriberLock.unlock()
    }

    private func recordInternal(level: LogLevel, category: String, message: String, mirrorToOSLog: Bool) {
        let entry = buffer.append(level: level, category: category, message: message)

        if mirrorToOSLog {
            let line = "[\(entry.category)] \(entry.message)"
            switch level {
            case .debug: osLogger.debug("\(line, privacy: .public)")
            case .info:  osLogger.info("\(line, privacy: .public)")
            case .warn:  osLogger.warning("\(line, privacy: .public)")
            case .error: osLogger.error("\(line, privacy: .public)")
            }
        }

        subscriberLock.lock()
        let activeSubscribers = Array(subscribers.values)
        subscriberLock.unlock()

        for callback in activeSubscribers {
            callback(entry)
        }
    }
}

enum LANAddressResolver {
    static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if rc == 0 {
                    let ip = String(cString: host)
                    let ifName = String(cString: current.pointee.ifa_name)
                    if ifName == "en0" || ifName == "en1" {
                        return ip
                    }
                    if fallbackIP == nil {
                        fallbackIP = ip
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return fallbackIP
    }
}
