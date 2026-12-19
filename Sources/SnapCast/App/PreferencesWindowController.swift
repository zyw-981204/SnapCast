import AppKit
import SnapCastCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case shortcuts
    case capture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .shortcuts: return "快捷键"
        case .capture: return "截图与录屏"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "command"
        case .capture: return "camera.viewfinder"
        }
    }
}

enum HotKeySlot: Equatable {
    case screenshot
    case recording
}

@MainActor
final class PreferencesViewModel: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
    @Published var settings: SnapCastSettings
    @Published var hasScreenPermission: Bool
    @Published var hasAccessibilityPermission: Bool
    @Published var micStatus: MicrophonePermissionStatus
    @Published var hotKeyResult: HotKeyRegistrationResult
    @Published var recordingSlot: HotKeySlot?
    @Published var recorderHint: String?

    private let onSettingsChanged: @MainActor (SnapCastSettings) -> Void
    private let onHotKeyRecordingChanged: @MainActor (Bool) -> Void
    private var keyMonitor: Any?

    init(
        settings: SnapCastSettings,
        hotKeyResult: HotKeyRegistrationResult,
        onSettingsChanged: @escaping @MainActor (SnapCastSettings) -> Void,
        onHotKeyRecordingChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.settings = settings
        self.hotKeyResult = hotKeyResult
        self.hasScreenPermission = PermissionManager.hasScreenCapturePermission()
        self.hasAccessibilityPermission = PermissionManager.hasAccessibilityPermission()
        self.micStatus = PermissionManager.microphonePermissionStatus()
        self.onSettingsChanged = onSettingsChanged
        self.onHotKeyRecordingChanged = onHotKeyRecordingChanged
    }

    func refreshPermissions() {
        hasScreenPermission = PermissionManager.hasScreenCapturePermission()
        hasAccessibilityPermission = PermissionManager.hasAccessibilityPermission()
        micStatus = PermissionManager.microphonePermissionStatus()
    }

    func syncSettings(_ newSettings: SnapCastSettings) {
        settings = newSettings
    }

    func syncHotKeyResult(_ result: HotKeyRegistrationResult) {
        hotKeyResult = result
    }

    func update(_ mutate: (inout SnapCastSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
        copy.save()
        onSettingsChanged(copy)
    }

    // MARK: - Interactive Hotkey Recorder

    func toggleRecording(for slot: HotKeySlot) {
        if recordingSlot == slot {
            stopRecording(restoreHotKeys: true)
            return
        }
        startRecording(for: slot)
    }

    func startRecording(for slot: HotKeySlot) {
        removeKeyMonitor()
        recordingSlot = slot
        recorderHint = "请按下新的组合键，按 Esc 取消"
        onHotKeyRecordingChanged(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleRecorderKeyEvent(event)
        }
    }

    func stopRecording(restoreHotKeys: Bool) {
        let wasRecording = recordingSlot != nil
        removeKeyMonitor()
        recordingSlot = nil
        recorderHint = nil
        if wasRecording && restoreHotKeys {
            onHotKeyRecordingChanged(false)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    @discardableResult
    func handleRecorderKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let activeSlot = recordingSlot else { return event }

        // Escape cancels recording immediately without changing the current shortcut.
        if event.keyCode == 53 {
            stopRecording(restoreHotKeys: true)
            return nil
        }

        guard let combo = HotKeyCombo.from(
            keyCode: event.keyCode,
            cocoaModifiers: event.modifierFlags
        ) else {
            recorderHint = "需搭配 ⌘ / ⌥ / ⌃ 键，或直接使用 F1–F12"
            return nil
        }

        let currentSlotCombo = (activeSlot == .screenshot) ? settings.screenshotHotKey : settings.recordingHotKey
        if combo == currentSlotCombo {
            stopRecording(restoreHotKeys: true)
            return nil
        }

        let otherCombo = (activeSlot == .screenshot) ? settings.recordingHotKey : settings.screenshotHotKey
        if combo.keyCode == otherCombo.keyCode && combo.carbonModifiers == otherCombo.carbonModifiers {
            recorderHint = "与另一项快捷键相同，请更换组合"
            return nil
        }

        stopRecording(restoreHotKeys: false)
        update { target in
            switch activeSlot {
            case .screenshot:
                target.screenshotHotKey = combo
            case .recording:
                target.recordingHotKey = combo
            }
        }
        return nil
    }

    func applyScreenshotPreset(_ combo: HotKeyCombo) {
        let willChange = settings.screenshotHotKey != combo
            || (settings.recordingHotKey.keyCode == combo.keyCode
                && settings.recordingHotKey.carbonModifiers == combo.carbonModifiers)
        stopRecording(restoreHotKeys: !willChange)
        update { target in
            target.screenshotHotKey = combo
            if target.recordingHotKey.keyCode == combo.keyCode
                && target.recordingHotKey.carbonModifiers == combo.carbonModifiers {
                target.recordingHotKey = .altControlRecording
            }
        }
    }

    func applyRecordingPreset(_ combo: HotKeyCombo) {
        let willChange = settings.recordingHotKey != combo
            || (settings.screenshotHotKey.keyCode == combo.keyCode
                && settings.screenshotHotKey.carbonModifiers == combo.carbonModifiers)
        stopRecording(restoreHotKeys: !willChange)
        update { target in
            target.recordingHotKey = combo
            if target.screenshotHotKey.keyCode == combo.keyCode
                && target.screenshotHotKey.carbonModifiers == combo.carbonModifiers {
                target.screenshotHotKey = .altOptionScreenshot
            }
        }
    }

    func resetDefaultHotKeys() {
        let willChange = settings.screenshotHotKey != .defaultScreenshot
            || settings.recordingHotKey != .defaultRecording
        stopRecording(restoreHotKeys: !willChange)
        update { target in
            target.screenshotHotKey = .defaultScreenshot
            target.recordingHotKey = .defaultRecording
        }
    }

    // MARK: - Permissions & Save Directory

    func requestScreenPermission() {
        PermissionManager.requestScreenCapturePermission()
        refreshPermissions()
        if !hasScreenPermission {
            PermissionManager.openScreenCaptureSettings()
        }
    }

    func chooseSaveDirectory(parentWindow: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: (settings.saveDirectoryPath as NSString).expandingTildeInPath)

        let handleURL: (URL) -> Void = { [weak self] url in
            self?.update { $0.saveDirectoryPath = url.path }
        }

        if let parentWindow {
            panel.beginSheetModal(for: parentWindow) { response in
                if response == .OK, let url = panel.url {
                    handleURL(url)
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            handleURL(url)
        }
    }

    func openSaveDirectory() {
        do {
            let dirURL = try settings.ensureSaveDirectoryURL()
            NSWorkspace.shared.open(dirURL)
        } catch {
            ToastHUD.shared.show("无法打开保存目录：\(error.localizedDescription)", style: .error)
        }
    }
}

@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    private let viewModel: PreferencesViewModel
    private var appActiveObserver: NSObjectProtocol?

    internal var testViewModel: PreferencesViewModel { viewModel }

    public init(
        settings: SnapCastSettings,
        hotKeyResult: HotKeyRegistrationResult = .clean,
        onSettingsChanged: @escaping @MainActor (SnapCastSettings) -> Void,
        onHotKeyRecordingChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        let vm = PreferencesViewModel(
            settings: settings,
            hotKeyResult: hotKeyResult,
            onSettingsChanged: onSettingsChanged,
            onHotKeyRecordingChanged: onHotKeyRecordingChanged
        )
        self.viewModel = vm

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 460, height: 340),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SnapCast 设置"
        window.isReleasedWhenClosed = false
        window.styleMask.remove(.resizable)

        super.init(window: window)
        window.delegate = self

        let rootView = PreferencesRootView(
            viewModel: vm,
            onChooseDirectory: { [weak self] in
                self?.viewModel.chooseSaveDirectory(parentWindow: self?.window)
            }
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.center()

        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel.refreshPermissions()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func present(selectingShortcuts: Bool = false) {
        viewModel.refreshPermissions()
        if selectingShortcuts {
            viewModel.selectedTab = .shortcuts
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func syncSettings(_ newSettings: SnapCastSettings) {
        viewModel.syncSettings(newSettings)
    }

    public func syncHotKeyResult(_ result: HotKeyRegistrationResult) {
        viewModel.syncHotKeyResult(result)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refreshPermissions()
    }

    public func windowDidResignKey(_ notification: Notification) {
        viewModel.stopRecording(restoreHotKeys: true)
    }

    public func windowWillClose(_ notification: Notification) {
        viewModel.stopRecording(restoreHotKeys: true)
    }
}

// MARK: - SwiftUI Compact 3-Tab Settings UI (460×340pt)

private struct PreferencesRootView: View {
    @ObservedObject var viewModel: PreferencesViewModel
    let onChooseDirectory: () -> Void

    @State private var isAccessibilityExpanded = false

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0) // #3370FF

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            Group {
                switch viewModel.selectedTab {
                case .general:
                    generalTab
                case .shortcuts:
                    shortcutsTab
                case .capture:
                    captureTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 460, height: 340)
        .onChange(of: viewModel.selectedTab) { _, _ in
            viewModel.stopRecording(restoreHotKeys: true)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = viewModel.selectedTab == tab
                let showBadge = tab == .shortcuts && viewModel.hotKeyResult.hasAnyConflict
                Button {
                    viewModel.selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 16, weight: .medium))
                            if showBadge {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text(tab.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    }
                    .foregroundStyle(isSelected ? Self.accentBlue : .secondary)
                    .frame(width: 82, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Self.accentBlue.opacity(0.12) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Tab 1: 通用

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !viewModel.hasScreenPermission {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    Text("尚未获得屏幕录制权限，截图与录屏功能将无法使用")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("前往授权") {
                        viewModel.requestScreenPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.accentBlue)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
                        )
                )
            }

            // Save Directory
            VStack(alignment: .leading, spacing: 6) {
                Text("默认保存目录")
                    .font(.system(size: 12.5, weight: .semibold))

                HStack(spacing: 6) {
                    Text(viewModel.settings.saveDirectoryPath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 0.5)
                        )

                    Button("更改...", action: onChooseDirectory)
                        .controlSize(.small)

                    Button {
                        viewModel.openSaveDirectory()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .controlSize(.small)
                    .help("在访达中打开")
                }
            }

            Divider()

            // Behavior switches
            VStack(alignment: .leading, spacing: 10) {
                Toggle("录屏结束后自动复制文件到剪贴板", isOn: Binding(
                    get: { viewModel.settings.autoCopyRecording },
                    set: { val in viewModel.update { $0.autoCopyRecording = val } }
                ))
                .font(.system(size: 12.5))

                Toggle("截图与录屏提示音效", isOn: Binding(
                    get: { viewModel.settings.soundEffectsEnabled },
                    set: { val in viewModel.update { $0.soundEffectsEnabled = val } }
                ))
                .font(.system(size: 12.5))
            }

            Divider()

            // Optional Accessibility collapsible helper
            DisclosureGroup(isExpanded: $isAccessibilityExpanded) {
                HStack(spacing: 8) {
                    Text("不开启也支持窗口与视觉边界吸附；开启后可进一步识别应用内按钮与局部控件。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button(viewModel.hasAccessibilityPermission ? "系统设置" : "前往开启") {
                        PermissionManager.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 6) {
                    Text("开启精细控件吸附（可选）")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    HStack(spacing: 4) {
                        Circle()
                            .fill(viewModel.hasAccessibilityPermission ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(viewModel.hasAccessibilityPermission ? "已开启" : "未开启")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: - Tab 2: 快捷键

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Screenshot hotkey row
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("区域截图")
                            .font(.system(size: 13, weight: .medium))
                        Text("智能吸附窗口与界面元素，支持标注、贴图与文字识别")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotKeyRecorderControl(
                        combo: viewModel.settings.screenshotHotKey,
                        isRecording: viewModel.recordingSlot == .screenshot,
                        hasConflict: viewModel.hotKeyResult.screenshotConflict
                    ) {
                        viewModel.toggleRecording(for: .screenshot)
                    }
                }

                if viewModel.hotKeyResult.screenshotConflict {
                    ConflictWarningBar(
                        message: "快捷键冲突，可能已被飞书占用",
                        presets: [
                            ("改用 ⌥⇧A", HotKeyCombo.altOptionScreenshot),
                            ("改用 ⌃⇧A", HotKeyCombo.altControlScreenshot)
                        ],
                        onSelect: { combo in
                            viewModel.applyScreenshotPreset(combo)
                        }
                    )
                }
            }

            Divider()

            // Recording hotkey row
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("屏幕录制")
                            .font(.system(size: 13, weight: .medium))
                        Text("框选或全屏录制 MP4 / GIF，再次按下即可停止")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotKeyRecorderControl(
                        combo: viewModel.settings.recordingHotKey,
                        isRecording: viewModel.recordingSlot == .recording,
                        hasConflict: viewModel.hotKeyResult.recordingConflict
                    ) {
                        viewModel.toggleRecording(for: .recording)
                    }
                }

                if viewModel.hotKeyResult.recordingConflict {
                    ConflictWarningBar(
                        message: "快捷键冲突，可能已被其他应用占用",
                        presets: [
                            ("改用 ⌃⇧R", HotKeyCombo.altControlRecording),
                            ("改用 ⌥⇧R", HotKeyCombo.defaultRecording)
                        ],
                        onSelect: { combo in
                            viewModel.applyRecordingPreset(combo)
                        }
                    )
                }
            }

            if let hint = viewModel.recorderHint {
                HStack(spacing: 5) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 11))
                        .foregroundStyle(Self.accentBlue)
                    Text(hint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Self.accentBlue)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 0)

            Divider()

            // 1-click quick preset swaps
            HStack(spacing: 6) {
                Text("一键切换：")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                PresetChipButton(
                    title: "截图 ⌥⇧A",
                    isActive: viewModel.settings.screenshotHotKey == .altOptionScreenshot
                ) {
                    viewModel.applyScreenshotPreset(.altOptionScreenshot)
                }

                PresetChipButton(
                    title: "截图 ⌃⇧A",
                    isActive: viewModel.settings.screenshotHotKey == .altControlScreenshot
                ) {
                    viewModel.applyScreenshotPreset(.altControlScreenshot)
                }

                PresetChipButton(
                    title: "录屏 ⌃⇧R",
                    isActive: viewModel.settings.recordingHotKey == .altControlRecording
                ) {
                    viewModel.applyRecordingPreset(.altControlRecording)
                }

                Spacer()

                Button("恢复默认") {
                    viewModel.resetDefaultHotKeys()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: - Tab 3: 截图与录屏

    private var captureTab: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Screenshot option
            VStack(alignment: .leading, spacing: 2) {
                Toggle("悬停选区时始终显示放大镜", isOn: Binding(
                    get: { viewModel.settings.showMagnifierOnHover },
                    set: { val in viewModel.update { $0.showMagnifierOnHover = val } }
                ))
                .font(.system(size: 12.5))
                Text("关闭后仅在拖拽、微调或按住 ⌥ 时显示，保持画面清爽")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }

            Divider()

            // Recording format & FPS
            HStack {
                Text("默认录屏格式")
                    .font(.system(size: 12))
                Spacer()
                Picker("", selection: Binding(
                    get: { viewModel.settings.defaultRecordingFormat },
                    set: { newValue in viewModel.update { $0.defaultRecordingFormat = newValue } }
                )) {
                    Text("MP4 视频").tag(RecordingFormat.mp4)
                    Text("GIF 动图").tag(RecordingFormat.gif)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 172)
            }

            HStack {
                Text(viewModel.settings.defaultRecordingFormat == .mp4 ? "MP4 帧率" : "GIF 帧率")
                    .font(.system(size: 12))
                Spacer()
                if viewModel.settings.defaultRecordingFormat == .mp4 {
                    Picker("", selection: Binding(
                        get: { viewModel.settings.mp4FPS },
                        set: { newValue in viewModel.update { $0.mp4FPS = newValue } }
                    )) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 172)
                } else {
                    Picker("", selection: Binding(
                        get: { viewModel.settings.gifFPS },
                        set: { newValue in viewModel.update { $0.gifFPS = newValue } }
                    )) {
                        Text("10 FPS").tag(10)
                        Text("12 FPS").tag(12)
                        Text("15 FPS").tag(15)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 172)
                }
            }

            Divider()

            // Compact 2-column grid for recording & Screen Studio toggles
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("录制系统声音（MP4）", isOn: Binding(
                        get: { viewModel.settings.recordSystemAudio },
                        set: { val in viewModel.update { $0.recordSystemAudio = val } }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("录制鼠标光标", isOn: Binding(
                        get: { viewModel.settings.showCursor },
                        set: { val in viewModel.update { $0.showCursor = val } }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    Toggle("录制麦克风（MP4）", isOn: Binding(
                        get: { viewModel.settings.recordMicrophone },
                        set: { val in
                            if val {
                                Task { @MainActor in
                                    let granted = await PermissionManager.requestMicrophonePermission()
                                    viewModel.refreshPermissions()
                                    if granted {
                                        viewModel.update { $0.recordMicrophone = true }
                                    } else {
                                        viewModel.update { $0.recordMicrophone = false }
                                        PermissionManager.openMicrophoneSettings()
                                    }
                                }
                            } else {
                                viewModel.update { $0.recordMicrophone = false }
                            }
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("开始前 3 秒倒计时", isOn: Binding(
                        get: { viewModel.settings.countdownEnabled },
                        set: { val in viewModel.update { $0.countdownEnabled = val } }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    Toggle("录屏点击光圈", isOn: Binding(
                        get: { viewModel.settings.showClickRipple },
                        set: { val in viewModel.update { $0.showClickRipple = val } }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("按键浮显（密码静默）", isOn: Binding(
                        get: { viewModel.settings.showKeystrokeHUD },
                        set: { val in viewModel.update { $0.showKeystrokeHUD = val } }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Toggle("摄像头画中画（按需请求摄像头权限）", isOn: Binding(
                    get: { viewModel.settings.showWebcamPiP },
                    set: { val in viewModel.update { $0.showWebcamPiP = val } }
                ))
            }
            .font(.system(size: 12))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

// MARK: - Interactive Hotkey Recorder & Conflict Components

private struct HotKeyRecorderControl: View {
    let combo: HotKeyCombo
    let isRecording: Bool
    let hasConflict: Bool
    let onTap: () -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)
    private static let conflictOrange = Color.orange

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                if isRecording {
                    Circle()
                        .fill(Self.accentBlue)
                        .frame(width: 6, height: 6)
                    Text("按下快捷键...")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Self.accentBlue)
                } else {
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Self.conflictOrange)
                    }
                    Text(combo.displayString)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(hasConflict ? Self.conflictOrange : .primary)
                }
            }
            .frame(minWidth: 104, minHeight: 26)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isRecording
                            ? Self.accentBlue.opacity(0.12)
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isRecording
                            ? Self.accentBlue
                            : (hasConflict ? Self.conflictOrange.opacity(0.75) : Color.secondary.opacity(0.28)),
                        lineWidth: isRecording ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(isRecording ? "按下组合键完成设置，或按 Esc 取消" : "点击录制新快捷键")
    }
}

private struct ConflictWarningBar: View {
    let message: String
    let presets: [(String, HotKeyCombo)]
    let onSelect: (HotKeyCombo) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)

            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.orange)
                .lineLimit(1)

            Spacer(minLength: 4)

            ForEach(presets, id: \.0) { label, combo in
                Button(label) {
                    onSelect(combo)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
        )
    }
}

private struct PresetChipButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Self.accentBlue : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(isActive ? Self.accentBlue.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isActive ? Self.accentBlue.opacity(0.55) : Color.secondary.opacity(0.22),
                            lineWidth: 0.75
                        )
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
