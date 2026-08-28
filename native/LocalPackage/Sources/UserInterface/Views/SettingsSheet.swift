import DataSource
import Model
import SwiftUI

// Port of SettingsPanel.tsx as an in-panel overlay (the React app renders
// it as an absolutely-positioned card over the dashboard, not a window
// sheet — a window-modal sheet would also drop the tray panel's key status
// and dismiss it).
struct SettingsSheet: View {
    @EnvironmentObject private var store: DashboardStore
    @EnvironmentObject private var quotaStore: QuotaStore
    @EnvironmentObject private var updates: UpdateService
    @Environment(\.colorScheme) private var colorScheme

    /// Serializes the Cursor-usage opt-in fetch (the toggle is disabled
    /// while the initial event fetch runs).
    @State private var cursorUsageBusy = false

    // Sample labels mirror TRAY_MODE_LABELS in src/lib/settings.ts.
    private static let trayModeLabels: [(TrayMode, String)] = [
        (.todayTokens, "今日 Token（5000 万）"),
        (.todayCost, "今日费用（$5.20）"),
        (.totalTokens, "累计 Token（15 亿）"),
        (.totalCost, "累计费用（$889）"),
        (.tokensPerMin, "每分钟 Token（1.24 万/分钟）"),
        (.planPercent, "套餐用量（42%）"),
        (.hidden, "仅图标"),
    ]

    var body: some View {
        ZStack {
            // Dimmed backdrop; click closes, like .settings-overlay.
            Color.black.opacity(colorScheme == .dark ? 0.45 : 0.25)
                .onTapGesture { store.isSettingsPresented = false }

            VStack(spacing: 0) {
                HStack {
                    Text("设置")
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button {
                        store.isSettingsPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        menubarTitleSection
                        if store.settings.trayMode == .planPercent {
                            planSection
                        }
                        startupSection
                        menubarIconSection
                        liveTraceSection
                        cursorUsageSection
                        aboutSection
                        quitSection
                    }
                    .padding(16)
                }
            }
            .frame(width: 380)
            .frame(maxHeight: 520)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            )
        }
        .onAppear { store.syncAutostartFromSystem() }
    }

    // MARK: - Sections

    private var menubarTitleSection: some View {
        section(label: "菜单栏标题") {
            ForEach(Self.trayModeLabels, id: \.0) { mode, label in
                radioRow(label: label, active: store.settings.trayMode == mode) {
                    store.settings.trayMode = mode
                }
            }
        }
    }

    // MARK: - Plan source (shown for the plan_percent tray mode)

    // Mirror of PLAN_PROVIDER_OPTIONS in SettingsPanel.tsx.
    private static let planProviderOptions: [(PlanProvider, String)] = [
        (.auto, "自动 — 额度最紧张"),
        (.claude, "Claude"),
        (.codex, "Codex"),
        (.grok, "Grok"),
        (.cursor, "Cursor"),
        (.kimi, "Kimi Code"),
    ]

    /// Snapshots for plan-capable providers that actually have windows right
    /// now. Drives which providers are selectable and which windows can be
    /// pinned.
    private var planSnapshots: [String: AgentUsageSnapshot] {
        quotaStore.planSnapshots
    }

    private func windowLabels(for provider: PlanProvider) -> [String] {
        guard provider != .auto else { return [] }
        return planSnapshots[provider.rawValue]?.windows.map(\.label) ?? []
    }

    /// Pin a valid window for the chosen provider: keep the current one if
    /// it still exists, else default to the one closest to its cap.
    /// Defaulting to the first window can land on the emptiest pool.
    private func selectPlanProvider(_ provider: PlanProvider) {
        if provider == .auto {
            store.settings.planProvider = provider
            return
        }
        let labels = windowLabels(for: provider)
        let windows = planSnapshots[provider.rawValue]?.windows ?? []
        let fallback = PlanLogic.mostConstrained(windows)?.label
            ?? store.settings.planWindow
        let planWindow = labels.contains(store.settings.planWindow)
            ? store.settings.planWindow : fallback
        store.settings.planProvider = provider
        store.settings.planWindow = planWindow
    }

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            section(label: "额度来源") {
                ForEach(Self.planProviderOptions, id: \.0) { provider, label in
                    // Specific providers are only selectable once their
                    // quota has loaded; Auto is always available.
                    let available = provider == .auto
                        || planSnapshots[provider.rawValue] != nil
                    disableableRadioRow(
                        label: label,
                        meta: available ? nil : "暂无数据",
                        active: store.settings.planProvider == provider,
                        disabled: !available
                    ) {
                        selectPlanProvider(provider)
                    }
                }
            }

            if store.settings.planProvider != .auto {
                group {
                    let labels = windowLabels(for: store.settings.planProvider)
                    if labels.isEmpty {
                        Text("暂时没有可用额度周期")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(labels, id: \.self) { label in
                            radioRow(label: label,
                                     active: store.settings.planWindow == label) {
                                store.settings.planWindow = label
                            }
                        }
                    }
                }
            }

            section(label: "显示方式") {
                radioRow(label: "已使用百分比",
                         active: store.settings.planDisplayMode == .used) {
                    store.settings.planDisplayMode = .used
                }
                radioRow(label: "剩余百分比",
                         active: store.settings.planDisplayMode == .left) {
                    store.settings.planDisplayMode = .left
                }
            }
        }
    }

    // MARK: - Cursor usage (opt-in event fetch from cursor.com)

    private var cursorUsageSection: some View {
        section(label: "Cursor 用量") {
            toggleRow(
                label: "从 cursor.com 获取",
                isOn: Binding(
                    get: { store.settings.cursorUsage },
                    set: { setCursorUsage($0) }),
                disabled: cursorUsageBusy)
            if let error = quotaStore.cursorUsageError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
    }

    /// Mirror of the App.tsx cursorUsage effect: push the opt-in to the
    /// fetcher; on enable the backend fetches once, and if that fetch fails
    /// (Cursor signed out / offline) the toggle reverts so it reflects what
    /// actually happened.
    private func setCursorUsage(_ enabled: Bool) {
        guard !cursorUsageBusy else { return }
        store.settings.cursorUsage = enabled
        cursorUsageBusy = true
        Task {
            let ok = await quotaStore.setCursorUsageEnabled(enabled)
            if !ok && enabled {
                store.settings.cursorUsage = false
            } else if ok && enabled {
                // Mirror App.tsx's setRefreshTick: the fetch just wrote the
                // events cache, so rebuild the graph now instead of making
                // the user wait for ⌘R / the 30-min tick.
                store.refresh()
            }
            cursorUsageBusy = false
        }
    }

    private var startupSection: some View {
        section(label: "启动") {
            toggleRow(
                label: "登录时启动",
                isOn: Binding(
                    get: { store.settings.autostart },
                    set: { store.setAutostart($0) }),
                disabled: store.autostartBusy)
            if let error = store.autostartError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
    }

    private var menubarIconSection: some View {
        section(label: "菜单栏图标") {
            toggleRow(
                label: "根据 Token 用量播放动画",
                isOn: Binding(
                    get: { store.settings.animateTray },
                    set: { store.settings.animateTray = $0 }))
            if store.settings.animateTray {
                radioRow(label: "旋转小猫",
                         active: store.settings.animationStyle == .cat) {
                    store.settings.animationStyle = .cat
                }
                radioRow(label: "派对鹦鹉",
                         active: store.settings.animationStyle == .parrot) {
                    store.settings.animationStyle = .parrot
                }
            }
        }
    }

    private var liveTraceSection: some View {
        section(label: "实时追踪") {
            toggleRow(
                label: "按智能体/模型细分",
                isOn: Binding(
                    get: { store.settings.detailedTrace },
                    set: { store.settings.detailedTrace = $0 }))
        }
    }

    private var aboutSection: some View {
        section(label: "关于") {
            HStack {
                Text("版本")
                    .font(.system(size: 12))
                Spacer()
                Text(store.appVersion)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider().padding(.horizontal, 10)
            // SettingsPanel.tsx parity: the manual update check lives here
            // as well as in the tray menu / ⌘U. Automatic checks run on
            // launch + hourly regardless (Sparkle).
            Button {
                updates.checkForUpdates()
            } label: {
                HStack {
                    Text("检查更新…")
                        .font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!updates.canCheckForUpdates)
            .opacity(updates.canCheckForUpdates ? 1 : 0.5)
        }
    }

    private var quitSection: some View {
        Button {
            NSApp.terminate(nil)
        } label: {
            Text("退出 Tokcat")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.red.opacity(0.1))
        )
    }

    // MARK: - Building blocks

    private func section(
        label: String, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }

    /// A bare rounded group without the section label (the plan-window list
    /// in SettingsPanel.tsx renders as a second .settings-group).
    private func group(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    /// radioRow variant with a disabled state and an inline meta note
    /// ("· 暂无数据"), mirroring the plan-source rows.
    private func disableableRadioRow(
        label: String, meta: String?, active: Bool, disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if !disabled { action() }
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                if let meta {
                    Text("· \(meta)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }

    private func radioRow(
        label: String, active: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                Spacer()
                if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(
        label: String, isOn: Binding<Bool>, disabled: Bool = false
    ) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(disabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}
