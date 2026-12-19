import AppKit
import Foundation
import SnapCastCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?

    private var settings: SnapCastSettings = .load()
    private var recentExports: [URL] = []
    private var hotKeyResult: HotKeyRegistrationResult = .clean

    private let hotKeyManager = HotKeyManager()
    private var screenshotCoordinator: ScreenshotSessionCoordinator?
    private var recordingCoordinator: RecordingSessionCoordinator?
    private var quickHistoryController: QuickHistoryPanelController?
    private var preferencesController: PreferencesWindowController?

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        loadInitialRecentExports()
        setupCoordinators()
        setupStatusBarItem()
        setupGlobalHotKeys()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregisterAll()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Setup

    private func setupCoordinators() {
        let recorder = RecordingSessionCoordinator(
            settingsProvider: { [weak self] in
                self?.settings ?? .load()
            },
            settingsUpdater: { [weak self] updated in
                self?.applySettingsUpdate(updated)
            },
            onExportCompleted: { [weak self] url, message in
                self?.handleExportCompleted(url: url, message: message)
            },
            onFileDeleted: { [weak self] deletedURL in
                self?.recentExports.removeAll { $0 == deletedURL }
                self?.quickHistoryController?.refresh()
            },
            onShowToast: { message, style in
                ToastHUD.shared.show(message, style: style)
            },
            onRecordingStateChanged: { [weak self] isRecording in
                self?.updateStatusItemAppearance(isRecording: isRecording)
            }
        )
        self.recordingCoordinator = recorder

        let screenshotter = ScreenshotSessionCoordinator(
            settingsProvider: { [weak self] in
                self?.settings ?? .load()
            },
            historyStore: .shared,
            onSwitchToRecord: { [weak self] globalRect, screen in
                self?.recordingCoordinator?.startRecordingSelection(
                    initialRect: globalRect,
                    initialScreen: screen
                )
            },
            onExportCompleted: { [weak self] url, message in
                self?.handleExportCompleted(url: url, message: message)
            }
        )
        self.screenshotCoordinator = screenshotter

        let history = QuickHistoryPanelController(
            store: .shared,
            onPinImage: { [weak self] image in
                self?.screenshotCoordinator?.showPinnedImage(image, initialRect: nil)
            },
            onOCRImage: { [weak self] image in
                self?.screenshotCoordinator?.showOCRPanel(for: image)
            },
            onReannotateImage: { [weak self] image in
                self?.screenshotCoordinator?.startReannotateSession(image: image)
            },
            onOpenRecording: { [weak self] url in
                RecordingPreviewWindowController.openRecordingFile(
                    url: url,
                    onFileDeleted: { [weak self] deletedURL in
                        self?.recentExports.removeAll { $0 == deletedURL }
                        self?.quickHistoryController?.refresh()
                    },
                    onShowToast: { message, style in
                        ToastHUD.shared.show(message, style: style)
                    },
                    onExportCreated: { [weak self] exportedURL, _ in
                        self?.handleExportCompleted(url: exportedURL, message: "")
                    }
                )
            },
            onFeedback: { message in
                if !message.isEmpty {
                    ToastHUD.shared.show(message, style: .success)
                }
            }
        )
        self.quickHistoryController = history
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.statusItem = item
        updateStatusItemAppearance(isRecording: false)

        let menu = NSMenu(title: "SnapCast")
        menu.delegate = self
        menu.autoenablesItems = false
        self.statusMenu = menu
        item.menu = menu
    }

    private func updateStatusItemAppearance(isRecording: Bool) {
        guard let button = statusItem?.button else { return }
        if isRecording {
            if let img = NSImage(
                systemSymbolName: "record.circle.fill",
                accessibilityDescription: "SnapCast 正在录屏"
            ) {
                let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
                button.image = img.withSymbolConfiguration(config)
                button.image?.isTemplate = false
            }
            button.toolTip = "SnapCast — 正在录屏（按 \(settings.recordingHotKey.displayString) 停止）"
        } else if hotKeyResult.hasAnyConflict {
            button.image = makeConflictStatusBarImage()
            button.toolTip = "SnapCast — 快捷键 \(conflictedHotKeySummary()) 冲突，请点击菜单一键更换"
        } else {
            if let img = NSImage(
                systemSymbolName: "camera.viewfinder",
                accessibilityDescription: "SnapCast"
            ) {
                img.isTemplate = true
                button.image = img
            }
            button.toolTip = "SnapCast — 截图 (\(settings.screenshotHotKey.displayString)) · 录屏 (\(settings.recordingHotKey.displayString))"
        }
    }

    private func makeConflictStatusBarImage() -> NSImage? {
        guard let base = NSImage(
            systemSymbolName: "camera.viewfinder",
            accessibilityDescription: "SnapCast 快捷键冲突"
        ) else {
            return nil
        }
        let size = NSSize(width: 18, height: 18)
        let composed = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.set()
            let baseImage = base.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            ) ?? base
            baseImage.isTemplate = true
            let iconSize = baseImage.size
            let iconOrigin = NSPoint(
                x: (rect.width - iconSize.width) / 2,
                y: (rect.height - iconSize.height) / 2
            )
            baseImage.draw(
                in: NSRect(origin: iconOrigin, size: iconSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )

            // Crisp orange conflict dot at bottom-right
            let dotRect = NSRect(x: rect.maxX - 6.5, y: 1.0, width: 5.5, height: 5.5)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        composed.isTemplate = false
        return composed
    }

    private func isFeishuRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            return bundle.contains("feishu") || bundle.contains("lark")
                || name.contains("feishu") || name.contains("lark") || name.contains("飞书")
        }
    }

    private func conflictedHotKeySummary() -> String {
        var parts: [String] = []
        if hotKeyResult.screenshotConflict {
            parts.append(settings.screenshotHotKey.displayString)
        }
        if hotKeyResult.recordingConflict {
            parts.append(settings.recordingHotKey.displayString)
        }
        return parts.joined(separator: " / ")
    }

    private func setupGlobalHotKeys() {
        hotKeyResult = hotKeyManager.reregister(
            screenshot: settings.screenshotHotKey,
            recording: settings.recordingHotKey
        ) { [weak self] action in
            guard let self else { return }
            switch action {
            case .screenshot:
                self.triggerScreenshot()
            case .record:
                self.triggerRecording()
            }
        }
        preferencesController?.syncHotKeyResult(hotKeyResult)
        updateStatusItemAppearance(isRecording: recordingCoordinator?.isRecording == true)

        if hotKeyResult.hasAnyConflict {
            let summary = conflictedHotKeySummary()
            let feishuHint = (hotKeyResult.screenshotConflict
                && settings.screenshotHotKey == .defaultScreenshot
                && isFeishuRunning())
                ? "（已被飞书占用）"
                : "（已被其他应用占用）"
            ToastHUD.shared.show(
                "快捷键 \(summary) 冲突\(feishuHint)，请从菜单栏「设置」一键切换",
                style: .warning,
                duration: 3.2
            )
        }
    }

    private func applySettingsUpdate(_ updated: SnapCastSettings) {
        let hotKeysChanged = updated.screenshotHotKey != settings.screenshotHotKey
            || updated.recordingHotKey != settings.recordingHotKey
        settings = updated
        preferencesController?.syncSettings(updated)

        if hotKeysChanged || hotKeyManager.isSuspended {
            hotKeyResult = hotKeyManager.reregister(
                screenshot: updated.screenshotHotKey,
                recording: updated.recordingHotKey
            )
            preferencesController?.syncHotKeyResult(hotKeyResult)
        }
        updateStatusItemAppearance(isRecording: recordingCoordinator?.isRecording == true)
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if hotKeyResult.hasAnyConflict {
            let summary = conflictedHotKeySummary()
            let feishuTag = (hotKeyResult.screenshotConflict
                && settings.screenshotHotKey == .defaultScreenshot
                && isFeishuRunning())
                ? "（飞书占用）"
                : ""
            let conflictItem = NSMenuItem(
                title: "快捷键 \(summary) 冲突\(feishuTag) — 点击切换",
                action: #selector(menuActionOpenPreferences),
                keyEquivalent: ""
            )
            conflictItem.target = self
            if let warnImg = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemOrange])) {
                warnImg.isTemplate = false
                conflictItem.image = warnImg
            }
            menu.addItem(conflictItem)
            menu.addItem(.separator())
        }

        let screenshotItem = NSMenuItem(
            title: hotKeyResult.screenshotConflict
                ? "截图（\(settings.screenshotHotKey.displayString) 冲突）"
                : "截图",
            action: #selector(menuActionScreenshot),
            keyEquivalent: hotKeyResult.screenshotConflict ? "" : settings.screenshotHotKey.menuKeyEquivalent
        )
        if !hotKeyResult.screenshotConflict {
            screenshotItem.keyEquivalentModifierMask = settings.screenshotHotKey.cocoaModifierFlags
        }
        screenshotItem.target = self
        screenshotItem.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
        menu.addItem(screenshotItem)

        let isRecording = recordingCoordinator?.isRecording == true
        let recordConflict = hotKeyResult.recordingConflict && !isRecording
        let recordItem = NSMenuItem(
            title: isRecording
                ? "停止录屏"
                : (recordConflict ? "录屏（\(settings.recordingHotKey.displayString) 冲突）" : "录屏"),
            action: #selector(menuActionRecord),
            keyEquivalent: recordConflict ? "" : settings.recordingHotKey.menuKeyEquivalent
        )
        if !recordConflict {
            recordItem.keyEquivalentModifierMask = settings.recordingHotKey.cocoaModifierFlags
        }
        recordItem.target = self
        recordItem.image = NSImage(
            systemSymbolName: isRecording ? "stop.circle.fill" : "record.circle",
            accessibilityDescription: nil
        )
        menu.addItem(recordItem)

        let historyItem = NSMenuItem(
            title: "历史记录",
            action: #selector(menuActionToggleHistory),
            keyEquivalent: ""
        )
        historyItem.target = self
        historyItem.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        menu.addItem(historyItem)

        let pinClipboardItem = NSMenuItem(
            title: "贴剪贴板内容",
            action: #selector(menuActionPinClipboard),
            keyEquivalent: ""
        )
        pinClipboardItem.target = self
        pinClipboardItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        menu.addItem(pinClipboardItem)

        menu.addItem(.separator())

        // Recent Exports submenu
        let recentParent = NSMenuItem(title: "最近导出", action: nil, keyEquivalent: "")
        recentParent.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        let recentSubmenu = NSMenu(title: "最近导出")
        let existingRecent = recentExports.filter { FileManager.default.fileExists(atPath: $0.path) }
        recentExports = existingRecent

        if existingRecent.isEmpty {
            let emptyItem = NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            recentSubmenu.addItem(emptyItem)
        } else {
            for url in existingRecent.prefix(10) {
                let item = NSMenuItem(
                    title: url.lastPathComponent,
                    action: #selector(menuActionRevealRecentFile(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = url
                let ext = url.pathExtension.lowercased()
                let symbol = (ext == "mp4" || ext == "mov")
                    ? "film"
                    : (ext == "gif" ? "sparkles.rectangle.stack" : "photo")
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                recentSubmenu.addItem(item)
            }
            recentSubmenu.addItem(.separator())
            let clearItem = NSMenuItem(
                title: "清空记录",
                action: #selector(menuActionClearRecent),
                keyEquivalent: ""
            )
            clearItem.target = self
            recentSubmenu.addItem(clearItem)
        }
        recentParent.submenu = recentSubmenu
        menu.addItem(recentParent)

        // Color History submenu (shown cleanly when eyedropper history is non-empty)
        let savedColors = ColorHistoryStore.shared.load()
        if !savedColors.isEmpty {
            let colorParent = NSMenuItem(title: "取色历史", action: nil, keyEquivalent: "")
            colorParent.image = NSImage(systemSymbolName: "eyedropper", accessibilityDescription: nil)
            let colorSubmenu = NSMenu(title: "取色历史")

            for color in savedColors.prefix(12) {
                let hex = color.hexString
                let rgb = ColorHistoryStore.rgbString(for: color)
                let item = NSMenuItem(
                    title: "\(hex)  \(rgb)",
                    action: #selector(menuActionCopyColorHex(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = hex
                item.image = makeColorSwatchImage(for: color)
                colorSubmenu.addItem(item)
            }

            colorSubmenu.addItem(.separator())
            let clearColorsItem = NSMenuItem(
                title: "清空色板",
                action: #selector(menuActionClearColorHistory),
                keyEquivalent: ""
            )
            clearColorsItem.target = self
            colorSubmenu.addItem(clearColorsItem)

            colorParent.submenu = colorSubmenu
            menu.addItem(colorParent)
        }

        let openDirItem = NSMenuItem(
            title: "打开保存目录",
            action: #selector(menuActionOpenSaveDirectory),
            keyEquivalent: ""
        )
        openDirItem.target = self
        openDirItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.addItem(openDirItem)

        menu.addItem(.separator())

        let prefsItem = NSMenuItem(
            title: hotKeyResult.hasAnyConflict ? "设置...（快捷键冲突）" : "设置...",
            action: #selector(menuActionOpenPreferences),
            keyEquivalent: ","
        )
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        prefsItem.image = NSImage(
            systemSymbolName: hotKeyResult.hasAnyConflict ? "exclamationmark.triangle" : "gearshape",
            accessibilityDescription: nil
        )
        menu.addItem(prefsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 SnapCast",
            action: #selector(menuActionQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    private func triggerScreenshot() {
        if recordingCoordinator?.isInSelectionOrCountdown == true {
            recordingCoordinator?.cancelSession()
        }
        if !PermissionManager.hasScreenCapturePermission() {
            PermissionManager.requestScreenCapturePermission()
            ToastHUD.shared.show("请先授予屏幕录制权限", style: .warning, duration: 1.8)
            PermissionManager.openScreenCaptureSettings()
            return
        }
        screenshotCoordinator?.startScreenshotSession()
    }

    private func triggerRecording() {
        screenshotCoordinator?.cancelSession()
        recordingCoordinator?.startRecordingSelection()
    }

    private func handleExportCompleted(url: URL?, message: String) {
        if let url {
            recentExports.removeAll { $0 == url }
            recentExports.insert(url, at: 0)
            if recentExports.count > 12 {
                recentExports = Array(recentExports.prefix(12))
            }
        }
        if !message.isEmpty {
            ToastHUD.shared.show(message, style: .success)
        }
        if quickHistoryController?.isVisible == true {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                self?.quickHistoryController?.refresh()
            }
        }
    }

    private func loadInitialRecentExports() {
        let expanded = (settings.saveDirectoryPath as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: expanded, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let allowedExts: Set<String> = ["png", "jpg", "jpeg", "mp4", "gif"]
        let sorted = entries
            .filter { allowedExts.contains($0.pathExtension.lowercased()) }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }

        recentExports = Array(sorted.prefix(10))
    }

    @objc private func menuActionScreenshot() {
        triggerScreenshot()
    }

    @objc private func menuActionRecord() {
        triggerRecording()
    }

    @objc private func menuActionToggleHistory() {
        quickHistoryController?.toggle()
    }

    @objc private func menuActionPinClipboard() {
        let pinned = PinWindowController.pinFromClipboard(
            settingsProvider: { [weak self] in
                self?.settings ?? .load()
            },
            onOCR: { [weak self] image in
                self?.screenshotCoordinator?.showOCRPanel(for: image)
            },
            onReannotate: { [weak self] image in
                self?.screenshotCoordinator?.startReannotateSession(image: image)
            },
            onFeedback: { message in
                if !message.isEmpty {
                    ToastHUD.shared.show(message, style: .info)
                }
            }
        )
        if !pinned {
            // Feedback already presented via onFeedback closure above.
            return
        }
    }

    @objc private func menuActionRevealRecentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            ToastHUD.shared.show("文件已不存在：\(url.lastPathComponent)", style: .warning, duration: 1.5)
            recentExports.removeAll { $0 == url }
        }
    }

    @objc private func menuActionClearRecent() {
        recentExports.removeAll()
    }

    @objc private func menuActionCopyColorHex(_ sender: NSMenuItem) {
        guard let hex = sender.representedObject as? String else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hex, forType: .string)
        ToastHUD.shared.show("已复制色值 \(hex)", style: .success)
    }

    @objc private func menuActionClearColorHistory() {
        ColorHistoryStore.shared.clear()
        ToastHUD.shared.show("已清空取色历史", style: .info)
    }

    private func makeColorSwatchImage(for color: RGBAColor) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let insetRect = rect.insetBy(dx: 0.75, dy: 0.75)
            let path = NSBezierPath(roundedRect: insetRect, xRadius: 3.5, yRadius: 3.5)
            NSColor(
                srgbRed: color.r,
                green: color.g,
                blue: color.b,
                alpha: 1.0
            ).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.22).setStroke()
            path.lineWidth = 0.75
            path.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func menuActionOpenSaveDirectory() {
        do {
            let dirURL = try settings.ensureSaveDirectoryURL()
            NSWorkspace.shared.open(dirURL)
        } catch {
            ToastHUD.shared.show("无法打开保存目录：\(error.localizedDescription)", style: .error, duration: 1.8)
        }
    }

    @objc private func menuActionOpenPreferences() {
        if preferencesController == nil {
            preferencesController = PreferencesWindowController(
                settings: settings,
                hotKeyResult: hotKeyResult,
                onSettingsChanged: { [weak self] updated in
                    self?.applySettingsUpdate(updated)
                },
                onHotKeyRecordingChanged: { [weak self] isRecording in
                    guard let self else { return }
                    if isRecording {
                        self.hotKeyManager.suspendTemporarily()
                    } else {
                        self.hotKeyResult = self.hotKeyManager.resumeIfSuspended()
                        self.preferencesController?.syncHotKeyResult(self.hotKeyResult)
                        self.updateStatusItemAppearance(isRecording: self.recordingCoordinator?.isRecording == true)
                    }
                }
            )
        }
        preferencesController?.syncSettings(settings)
        preferencesController?.syncHotKeyResult(hotKeyResult)
        preferencesController?.present(selectingShortcuts: hotKeyResult.hasAnyConflict)
    }

    @objc private func menuActionQuit() {
        NSApp.terminate(nil)
    }
}
