import AppKit
import Darwin
import SwiftLogiCore

@main
struct SwiftLogiMain {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // Status probes must not initialize the GUI or open any HID devices.
        if arguments == ["--permission-status"] {
            print(InputMonitoringAccess.current.permissionStatus)
            return
        }
        let requestInput = arguments == ["--request-input-monitoring"]
        if !arguments.isEmpty && !requestInput { exit(CommandLineInterface.run(arguments)) }

        let app = NSApplication.shared
        guard !ToolHubBridge.hasEarlierInstance(of: "com.personal.swiftlogi") else { return }
        let lock: InstanceLock?
        do {
            lock = try InstanceLock()
        } catch let error as POSIXError where error.code == .EWOULDBLOCK {
            return
        } catch {
            NSLog("SwiftLogi could not acquire its instance lock: %@", error.localizedDescription)
            lock = nil
        }

        app.setActivationPolicy(.accessory)
        let controller = AppController()
        controller.requestInputOnLaunch = requestInput
        app.delegate = controller
        withExtendedLifetime((controller, lock)) { app.run() }
    }
}

private final class InstanceLock {
    private let descriptor: Int32

    init() throws {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SwiftLogi", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("instance.lock").path
        let file = open(path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(file)
            throw POSIXError(code)
        }
        descriptor = file
    }

    deinit { close(descriptor) }
}

private enum CommandLineInterface {
    static func run(_ arguments: [String]) -> Int32 {
        switch arguments {
        case ["--list"]:
            printList(HIDPPDeviceManager(commandLine: true).scan())
        case ["--json"]:
            let snapshot = HIDPPDeviceManager(commandLine: true).scan()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try encoder.encode(snapshot)
                print(String(decoding: data, as: UTF8.self))
            } catch {
                writeError(error.localizedDescription)
                return 1
            }
        case ["--help"], ["-h"]:
            print("Usage: SwiftLogi [--list | --json | --permission-status | --request-input-monitoring]")
        default:
            writeError("Usage: SwiftLogi [--list | --json | --permission-status | --request-input-monitoring]")
            return 64
        }
        return 0
    }

    private static func printList(_ snapshot: DeviceSnapshot) {
        for receiver in snapshot.receivers {
            var heading = "\(receiver.name) (vid=\(hex(receiver.vendorID)), pid=\(hex(receiver.productID))"
            if let serial = receiver.serial { heading += ", serial=\(serial)" }
            print(heading + ")")
            for device in snapshot.devices where device.interfaceID == receiver.id {
                print("  slot \(device.deviceIndex)  \(description(device))")
            }
        }
        for device in snapshot.devices where device.deviceIndex == 0xff {
            print("\(device.transport.rawValue) (vid=0x046D, pid=\(hex(device.productID)))  \(description(device))")
        }
        if snapshot.devices.isEmpty { print("No Logitech HID++ devices found.") }
        if snapshot.inputMonitoringRequired {
            writeError("HID access requires SwiftLogi in System Settings > Privacy & Security > Input Monitoring.")
        }
        if let error = snapshot.hidError { writeError(error) }
    }

    private static func description(_ device: LogitechDevice) -> String {
        var fields = [device.kind.rawValue, device.online ? "online" : "sleeping/offline"]
        if let wpid = device.wirelessProductID { fields.append("wpid=\(hex(wpid))") }
        if let battery = device.battery, let percent = battery.percent {
            let estimate = battery.estimated ? "~" : ""
            let freshness = device.batteryIsFresh ? "" : ", last reading"
            fields.append("battery=\(estimate)\(percent)% (\(battery.state.rawValue)\(freshness))")
        } else {
            fields.append("battery=unknown")
        }
        if let dpi = device.dpi { fields.append("DPI=\(dpi.current)") }
        if let rate = device.reportRate { fields.append("rate=\(rate.hertz) Hz") }
        if let locked = device.fnLock { fields.append("Fn-Lock=\(locked ? "on" : "off")") }
        if let backlight = device.backlight {
            let mode = backlight.automatic ? "auto" : "on"
            fields.append("Backlight=\(backlight.enabled ? mode : "off")")
        }
        if let hosts = device.hosts { fields.append("Easy-Switch=\(hosts.current)/\(hosts.count)") }
        if let profiles = device.onboardProfiles {
            let active = profiles.active.map { "profile \($0)/\(profiles.count)" } ?? "host mode"
            fields.append("Onboard=\(active)")
        }
        return "\(device.name) · \(fields.joined(separator: " · "))"
    }

    private static func hex(_ value: UInt16) -> String { String(format: "0x%04X", value) }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
