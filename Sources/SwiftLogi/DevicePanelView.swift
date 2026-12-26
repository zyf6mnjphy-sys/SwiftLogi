import SwiftUI
import SwiftLogiCore

private let indigo = Color(red: 0.66, green: 0.60, blue: 1.0)
private let ink = Color(red: 0.086, green: 0.079, blue: 0.122)
private let muted = Color(white: 0.71)
private let green = Color(red: 0.41, green: 0.86, blue: 0.66)
private let orange = Color(red: 1.0, green: 0.70, blue: 0.43)
private let red = Color(red: 1.0, green: 0.47, blue: 0.51)

struct DevicePanelView: View {
    @ObservedObject var state: LogiState
    var onBackToHub: (() -> Void)? = nil
    let onHeight: (CGFloat) -> Void

    var body: some View {
        VStack(spacing: 11) {
            header
            if state.snapshot.devices.isEmpty && !state.snapshot.inputMonitoringRequired {
                emptyView
            } else if !state.snapshot.devices.isEmpty {
                deviceSelector
                if let selected = state.selected { detail(selected) }
            }
            if state.legacyConflict { conflictBanner }
            if state.snapshot.inputMonitoringRequired && state.access != .granted { permissionsBanner }
            if let message = state.message ?? (state.snapshot.inputMonitoringRequired ? nil : state.snapshot.hidError) {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(12)
        .frame(width: MenuBarPanel.width)
        .fixedSize(horizontal: true, vertical: true)
        .foregroundStyle(.white)
        .tint(indigo)
        .background {
            RoundedRectangle(cornerRadius: 15)
                .fill(ink)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 15)
                        .fill(LinearGradient(colors: [indigo.opacity(0.11), .clear],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.13), lineWidth: 1) }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in onHeight(height) }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if let onBackToHub {
                Button(action: onBackToHub) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("返回 ToolHub")
                .accessibilityLabel("返回 ToolHub")
            }
            Image(systemName: state.selected?.kind.symbol ?? "keyboard")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(indigo)
                .frame(width: 30, height: 29)
                .background(indigo.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            Text("SwiftLogi").font(.system(size: 15, weight: .semibold))
            Text("\(state.snapshot.devices.count) 台设备")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(indigo)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(indigo.opacity(0.13), in: Capsule())
            Spacer(minLength: 0)
            Button {
                state.refresh(clearMessage: true)
            } label: {
                HStack(spacing: 4) {
                    if state.refreshing {
                        ProgressView().controlSize(.mini).scaleEffect(0.72).frame(width: 11, height: 11)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .medium))
                    }
                    Text("刷新")
                }
            }
            .buttonStyle(CompactAction())
            .disabled(state.refreshing || state.writing)
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(CompactAction())
        }
        .lineLimit(1)
    }

    private var deviceSelector: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: min(3, state.snapshot.devices.count)),
                  spacing: 6) {
            ForEach(state.snapshot.devices) { device in
                let selected = device.id == state.selected?.id
                Button {
                    state.preferredDeviceID = device.id
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: device.kind.symbol)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(selected ? indigo : muted)
                            Text(device.shortName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        HStack(spacing: 4) {
                            Circle().fill(device.online ? green : muted.opacity(0.45)).frame(width: 4, height: 4)
                            Text(device.online ? "在线" : "休眠")
                                .foregroundStyle(muted)
                                .font(.system(size: 9))
                            Spacer(minLength: 1)
                            Text(batteryLabel(device.battery))
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(batteryColor(device.battery?.percent))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(batteryColor(device.battery?.percent).opacity(0.11), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected ? indigo.opacity(0.16) : .white.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? indigo.opacity(0.58) : .white.opacity(0.06), lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(device.name)
            }
        }
    }

    private func detail(_ device: LogitechDevice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(device.transport.rawValue)
                        .font(.system(size: 10))
                        .foregroundStyle(muted)
                }
                Spacer(minLength: 6)
                if !device.online {
                    Label("休眠或离线", systemImage: "moon")
                        .font(.system(size: 10))
                        .foregroundStyle(muted)
                }
            }
            if let battery = device.battery {
                batteryRow(battery, fresh: device.batteryIsFresh)
            }
            if hasControls(device) {
                Divider().overlay(.white.opacity(0.05))
                controls(device)
                    .disabled(!device.online || state.writing || state.refreshing)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
    }

    private func batteryRow(_ battery: BatteryReading, fresh: Bool) -> some View {
        let color = batteryColor(battery.percent)
        return HStack(spacing: 7) {
            Image(systemName: battery.state == .charging ? "bolt.fill" : "battery.75percent")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            if let percent = battery.percent {
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.09))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: proxy.size.width * Double(percent) / 100)
                        }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            } else {
                Spacer()
            }
            Text(batteryLabel(battery)).font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(fresh ? battery.state.label : "上次读数")
                .font(.system(size: 10))
                .foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func hasControls(_ device: LogitechDevice) -> Bool {
        device.dpi != nil || device.reportRate != nil || device.wheel?.highResolution != nil ||
        device.wheel?.inverted != nil || device.fnLock != nil || device.backlight != nil ||
        device.hosts != nil || device.onboardProfiles != nil
    }

    @ViewBuilder
    private func controls(_ device: LogitechDevice) -> some View {
        if let dpi = device.dpi {
            DPIControl(settings: dpi) { state.apply(.dpi($0), to: device.id) }
                .id(device.id)
        }
        if let rate = device.reportRate {
            let onboard = device.onboardProfiles?.enabled == true
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("回报率").font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(onboard ? "由机载配置控制" : "Hz")
                        .font(.system(size: 10)).foregroundStyle(muted)
                }
                selections(rate.supported, selected: rate.hertz) {
                    state.apply(.reportRate($0), to: device.id)
                }
                .disabled(onboard)
            }
        }
        if let profiles = device.onboardProfiles {
            toggle("机载配置", value: profiles.enabled, detail: profiles.active.map { "\($0) / \(profiles.count)" }) {
                state.apply(.onboardMode($0), to: device.id)
            }
        }
        if let highResolution = device.wheel?.highResolution {
            toggle("高分辨率滚轮", value: highResolution) { state.apply(.highResolutionWheel($0), to: device.id) }
        }
        if let inverted = device.wheel?.inverted {
            toggle("滚轮反转", value: inverted) { state.apply(.invertedWheel($0), to: device.id) }
        }
        if let fn = device.fnLock {
            toggle("Fn 锁定（优先 F1–F12）", value: fn) { state.apply(.fnLock($0), to: device.id) }
        }
        if let backlight = device.backlight {
            toggle("键盘背光", value: backlight.enabled, detail: backlight.enabled && backlight.automatic ? "自动" : nil) {
                state.apply(.backlight($0), to: device.id)
            }
            if !backlight.levels.isEmpty, backlight.enabled {
                HStack(spacing: 8) {
                    Text("亮度").font(.system(size: 10)).foregroundStyle(muted)
                    selections(backlight.levels, selected: backlight.automatic ? nil : backlight.level) {
                        state.apply(.backlightLevel($0), to: device.id)
                    }
                }
            }
        }
        if let hosts = device.hosts {
            HStack(spacing: 8) {
                Text("Easy-Switch 主机").font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    ForEach(1...hosts.count, id: \.self) { host in
                        Button("\(host)") { state.apply(.host(host), to: device.id) }
                            .buttonStyle(ValuePill(selected: host == hosts.current))
                            .frame(width: min(32, 136 / CGFloat(hosts.count)))
                            .disabled(!hosts.switchable.contains(host))
                            .help(host == hosts.current ? "当前主机" : "切换至主机 \(host)")
                    }
                }
            }
        }
    }

    private var conflictBanner: some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(orange)
                .accessibilityHidden(true)
            Text("检测到 OpenLogi 后台正在运行，如写入配置冲突可先暂停 OpenLogi")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            Button("退出 OpenLogi") { state.quitLegacy() }.buttonStyle(CompactAction())
                .fixedSize()
        }
        .padding(7)
        .background(orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private var permissionsBanner: some View {
        HStack(spacing: 7) {
            Text(state.accessAction == .request
                 ? "需要输入监控权限才能读取罗技设备状态。"
                 : "请在「输入监控」中允许 SwiftLogi。若未列出，可从引导窗拖入图标。")
                .font(.system(size: 10))
                .foregroundStyle(orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(state.accessAction == .request ? "申请授权" : "打开设置") {
                state.openInputMonitoring()
            }.buttonStyle(CompactAction()).fixedSize()
        }
        .padding(7)
        .background(orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private var emptyView: some View {
        VStack(spacing: 7) {
            Image(systemName: "computermouse").font(.system(size: 22, weight: .light))
                .foregroundStyle(indigo)
                .accessibilityHidden(true)
            Text(state.refreshing ? "正在读取设备…" : "未检测到罗技设备")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private var footer: some View {
        HStack(spacing: 13) {
            toggle("低电量提醒", value: state.batteryAlerts, action: state.setBatteryAlerts)
            Divider().frame(height: 14)
            toggle("开机自启", value: state.launchAtLogin, action: state.setLaunchAtLogin)
            Button("检查更新…") { MacUpdater.shared.check() }
                .buttonStyle(CompactAction())
                .fixedSize()
        }
        .padding(.horizontal, 3)
        .foregroundStyle(muted)
    }

    private func toggle(_ title: String, value: Bool, detail: String? = nil,
                        action: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { value in
            MainActor.assumeIsolated { action(value) }
        })) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer(minLength: 1)
                if let detail {
                    Text(detail).foregroundStyle(muted).font(.system(size: 10)).monospacedDigit()
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }
}

private struct DPIControl: View {
    let settings: DPISettings
    let onSet: @MainActor @Sendable (Int) -> Void
    @State private var dragging = false
    @State private var draft: Int?

    private var slider: Binding<Double> {
        Binding {
            let current = draft ?? settings.current
            return Double(settings.supported.indices.min { lhs, rhs in
                abs(settings.supported[lhs] - current) < abs(settings.supported[rhs] - current)
            } ?? 0)
        } set: { index in
            let value = settings.supported[Int(index.rounded())]
            if dragging { draft = value }
            else if value != settings.current { onSet(value) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("DPI").font(.system(size: 11, weight: .medium))
                Spacer()
                Text("\(draft ?? settings.current)").font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(indigo)
            }
            if settings.supported.count > 1 {
                Slider(value: slider, in: 0...Double(settings.supported.count - 1), step: 1) {
                    Text("DPI")
                } onEditingChanged: { editing in
                    dragging = editing
                    guard !editing, let draft else { return }
                    self.draft = nil
                    if draft != settings.current { onSet(draft) }
                }
                .labelsHidden()
                .controlSize(.small)
                let presets = [800, 1_600, 2_400, 3_200].filter { settings.supported.contains($0) }
                if !presets.isEmpty { selections(presets, selected: draft ?? settings.current, action: onSet) }
            }
        }
    }
}

@MainActor
private func selections(_ values: [Int], selected: Int?, action: @escaping @MainActor (Int) -> Void) -> some View {
    HStack(spacing: 3) {
        ForEach(values, id: \.self) { value in
            Button("\(value)") { action(value) }
                .buttonStyle(ValuePill(selected: value == selected))
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ValuePill: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: selected ? .semibold : .medium))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 20)
            .padding(.horizontal, 4)
            .foregroundStyle(selected ? indigo : muted.opacity(enabled ? 1 : 0.55))
            .background(selected ? indigo.opacity(0.2) : .white.opacity(configuration.isPressed ? 0.13 : 0.06),
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
    }
}

private struct CompactAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color.white.opacity(enabled ? 0.85 : 0.45))
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(.white.opacity(configuration.isPressed ? 0.16 : 0.075),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }
}

private func batteryLabel(_ reading: BatteryReading?) -> String {
    guard let reading, let percent = reading.percent else { return "—" }
    return "\(reading.estimated ? "~" : "")\(percent)%"
}

private func batteryColor(_ percent: Int?) -> Color {
    guard let percent else { return muted }
    if percent <= 15 { return red }
    if percent <= 35 { return orange }
    return green
}

private extension BatteryState {
    var label: String {
        switch self {
        case .discharging: "放电中"
        case .charging: "充电中"
        case .full: "已充满"
        case .externalPower: "外接电源"
        case .fault: "充电异常"
        case .unknown: "状态未知"
        }
    }
}
