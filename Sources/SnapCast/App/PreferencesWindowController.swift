import AppKit
import SnapCastCore
import SwiftUI

@MainActor
final class PreferencesViewModel: ObservableObject {
    @Published var settings: SnapCastSettings
    @Published var hasScreenPermission: Bool
    @Published var micStatus: MicrophonePermissionStatus

    private let onSettingsChanged: @MainActor (SnapCastSettings) -> Void

    init(
        settings: SnapCastSettings,
        onSettingsChanged: @escaping @MainActor (SnapCastSettings) -> Void
    ) {
        self.settings = settings
        self.hasScreenPermission = PermissionManager.hasScreenCapturePermission()
        self.micStatus = PermissionManager.microphonePermissionStatus()
        self.onSettingsChanged = onSettingsChanged
    }

    func refreshPermissions() {
        hasScreenPermission = PermissionManager.hasScreenCapturePermission()
        micStatus = PermissionManager.microphonePermissionStatus()
    }

    func syncSettings(_ newSettings: SnapCastSettings) {
        settings = newSettings
    }

    func update(_ mutate: (inout SnapCastSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
        copy.save()
        onSettingsChanged(copy)
    }

    func requestScreenPermission() {
        PermissionManager.requestScreenCapturePermission()
        refreshPermissions()
        if !hasScreenPermission {
            PermissionManager.openScreenCaptureSettings()
        }
    }

    func requestMicrophonePermission() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await PermissionManager.requestMicrophonePermission()
            self.refreshPermissions()
            if !granted {
                PermissionManager.openMicrophoneSettings()
            }
        }
    }

    func chooseSaveDirectory(parentWindow: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择目录"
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

    public init(
        settings: SnapCastSettings,
        onSettingsChanged: @escaping @MainActor (SnapCastSettings) -> Void
    ) {
        let vm = PreferencesViewModel(settings: settings, onSettingsChanged: onSettingsChanged)
        self.viewModel = vm

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 560, height: 600),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SnapCast 权限与偏好设置"
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self

        let rootView = PreferencesView(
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

    public func present() {
        viewModel.refreshPermissions()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func syncSettings(_ newSettings: SnapCastSettings) {
        viewModel.syncSettings(newSettings)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refreshPermissions()
    }
}

private struct PreferencesView: View {
    @ObservedObject var viewModel: PreferencesViewModel
    let onChooseDirectory: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                permissionsSection
                storageSection
                recordingDefaultsSection
                shortcutsSection
            }
            .padding(20)
        }
        .frame(width: 560, height: 600)
    }

    private var permissionsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("屏幕录制权限")
                            .font(.system(size: 13, weight: .semibold))
                        Text("用于截图、窗口吸附、离线文字识别（OCR）和高清录屏")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PermissionBadge(
                        text: viewModel.hasScreenPermission ? "已授权" : "未授权",
                        isGranted: viewModel.hasScreenPermission
                    )
                    Button("打开系统设置") {
                        PermissionManager.openScreenCaptureSettings()
                    }
                    .controlSize(.small)
                    if !viewModel.hasScreenPermission {
                        Button("请求授权") {
                            viewModel.requestScreenPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("麦克风权限（可选）")
                            .font(.system(size: 13, weight: .semibold))
                        Text("用于 MP4 录屏时同步录入解说人声")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PermissionBadge(
                        text: viewModel.micStatus.displayText,
                        isGranted: viewModel.micStatus == .authorized
                    )
                    Button("打开系统设置") {
                        PermissionManager.openMicrophoneSettings()
                    }
                    .controlSize(.small)
                    if viewModel.micStatus != .authorized {
                        Button("请求授权") {
                            viewModel.requestMicrophonePermission()
                        }
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("提示：使用固定本地 Keychain 代码签名证书（SNAPCAST_SIGN_IDENTITY）打包，可避免重编译后重新授权。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        viewModel.refreshPermissions()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                }
            }
            .padding(8)
        } label: {
            Label("权限诊断", systemImage: "checkmark.shield")
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private var storageSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(viewModel.settings.saveDirectoryPath)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

                    Button("更改目录...", action: onChooseDirectory)
                    Button("在访达中打开") {
                        viewModel.openSaveDirectory()
                    }
                }
            }
            .padding(8)
        } label: {
            Label("导出与保存目录", systemImage: "folder")
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private var recordingDefaultsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("默认录屏格式")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { viewModel.settings.defaultRecordingFormat },
                        set: { newValue in viewModel.update { $0.defaultRecordingFormat = newValue } }
                    )) {
                        Text("MP4 高清视频").tag(RecordingFormat.mp4)
                        Text("GIF 动图").tag(RecordingFormat.gif)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                HStack {
                    Text("MP4 默认帧率")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { viewModel.settings.mp4FPS },
                        set: { newValue in viewModel.update { $0.mp4FPS = newValue } }
                    )) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }

                HStack {
                    Text("GIF 默认帧率")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { viewModel.settings.gifFPS },
                        set: { newValue in viewModel.update { $0.gifFPS = newValue } }
                    )) {
                        Text("10 FPS").tag(10)
                        Text("12 FPS").tag(12)
                        Text("15 FPS").tag(15)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                Divider()

                Toggle("默认录制系统声音（仅 MP4）", isOn: Binding(
                    get: { viewModel.settings.recordSystemAudio },
                    set: { val in viewModel.update { $0.recordSystemAudio = val } }
                ))

                Toggle("默认录制麦克风人声（仅 MP4）", isOn: Binding(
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

                Toggle("录屏时显示鼠标光标", isOn: Binding(
                    get: { viewModel.settings.showCursor },
                    set: { val in viewModel.update { $0.showCursor = val } }
                ))

                Toggle("开始录屏前显示 3 秒倒计时", isOn: Binding(
                    get: { viewModel.settings.countdownEnabled },
                    set: { val in viewModel.update { $0.countdownEnabled = val } }
                ))
            }
            .padding(8)
        } label: {
            Label("录屏默认参数", systemImage: "record.circle")
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private var shortcutsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                ShortcutRow(title: "区域截图 / 窗口吸附 / 标注 / OCR", keys: "⌘ ⇧ A")
                Divider()
                ShortcutRow(title: "开始 / 停止录屏（MP4 / GIF）", keys: "⌥ ⇧ R")
                Text("通过系统 Carbon 全局热键注册，零「辅助功能」权限依赖。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(8)
        } label: {
            Label("全局快捷键", systemImage: "keyboard")
                .font(.system(size: 13, weight: .semibold))
        }
    }
}

private struct PermissionBadge: View {
    let text: String
    let isGranted: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isGranted ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isGranted ? Color.green : Color.orange)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            (isGranted ? Color.green : Color.orange).opacity(0.14),
            in: Capsule()
        )
    }
}

private struct ShortcutRow: View {
    let title: String
    let keys: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
            Spacer()
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )
        }
    }
}
