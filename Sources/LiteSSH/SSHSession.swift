import AppKit
import Combine
import Darwin
import LiteSSHCore
import SwiftTerm

final class SSHSession: Identifiable, ObservableObject {
    let id = UUID()
    let profile: SessionProfile
    let terminal = TerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))

    @Published private(set) var disconnected = false
    @Published private(set) var connectionStatus = "SSH 运行中"
    @Published private(set) var waitingFor: ZmodemDirection?
    @Published private(set) var transferring = false
    @Published private(set) var transferStatus = ""
    @Published private(set) var directUploadStarting = false

    private lazy var process = LocalProcess(delegate: self)
    private var detector = ZmodemDetector()
    private var pendingBytes: [UInt8] = []
    private var pendingID: UUID?
    private var transfer: ZmodemTransfer?
    private var panel: NSOpenPanel?
    private var lastProgressUpdate = DispatchTime(uptimeNanoseconds: 0)
    private var passwordPromptDetector = PasswordPromptDetector()
    private var injectedSavedPassword = false
    private var processWriter: SerialFileDescriptorWriter?
    private var queuedDirectUploadFiles: [URL]?
    private var directUploadRequest: UUID?

    var canAcceptDroppedFiles: Bool {
        guard !disconnected, process.running, !transferring, !directUploadStarting else { return false }
        return waitingFor == nil || waitingFor == .remoteReceives
    }

    init(profile: SessionProfile) {
        self.profile = profile
        terminal.terminalDelegate = self
        terminal.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.nativeBackgroundColor = WorkspaceTheme.terminal
        terminal.nativeForegroundColor = NSColor(srgbRed: 0.86, green: 0.9, blue: 0.93, alpha: 1)
    }

    func start(arguments: [String]) {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        process.startProcess(
            executable: SSHCommand.executable,
            args: arguments,
            environment: environment.map { "\($0.key)=\($0.value)" },
            currentDirectory: NSHomeDirectory()
        )
        if process.running {
            processWriter = SerialFileDescriptorWriter(fileDescriptor: process.childfd) { [weak self] in
                self?.process.running ?? false
            }
        } else {
            processTerminated(process, exitCode: nil)
        }
    }

    func focusTerminal() {
        terminal.window?.makeFirstResponder(terminal)
    }

    func findInTerminal() {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        terminal.performFindPanelAction(item)
    }

    func disconnect() {
        guard !disconnected else { return }
        close()
        terminal.feed(text: "\r\n[LiteSSH] 已断开 SSH 会话\r\n")
    }

    func close() {
        cancelTransfer()
        guard !disconnected else { return }
        disconnected = true
        connectionStatus = "SSH 已断开"
        let pid = process.shellPid
        process.terminate()
        if pid > 0 {
            // SwiftTerm cancels its process monitor on explicit termination.
            DispatchQueue.global(qos: .utility).async {
                for _ in 0..<10 {
                    guard waitpid(pid, nil, WNOHANG) == 0 else { return }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                if waitpid(pid, nil, WNOHANG) == 0 {
                    kill(pid, SIGKILL)
                    while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
                }
            }
        }
    }

    func chooseTransferFiles() {
        guard let direction = waitingFor, let request = pendingID,
              panel == nil, let window = terminal.window else { return }
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = direction == .remoteSends
        chooser.canChooseFiles = direction == .remoteReceives
        chooser.allowsMultipleSelection = direction == .remoteReceives
        chooser.canCreateDirectories = direction == .remoteSends
        chooser.prompt = direction == .remoteSends ? "保存到此处" : "上传"
        chooser.message = direction == .remoteSends ? "选择 ZMODEM 下载目录" : "选择要上传的文件"
        panel = chooser
        chooser.beginSheetModal(for: window) { [weak self, weak chooser] response in
            guard let self, let chooser, self.panel === chooser else { return }
            self.panel = nil
            guard self.pendingID == request else { return }
            if response == .OK {
                self.accept(chooser.urls)
            } else {
                self.cancelTransfer()
            }
            if let window = self.terminal.window {
                window.makeFirstResponder(self.terminal)
            }
        }
    }

    @discardableResult
    func dropFiles(_ files: [URL]) -> Bool {
        if waitingFor == .remoteReceives {
            return accept(files)
        }
        guard canAcceptDroppedFiles else { return false }
        guard files.allSatisfy({ $0.isFileURL && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else {
            transferStatus = "请选择常规文件"
            return false
        }
        let request = UUID()
        queuedDirectUploadFiles = files
        directUploadRequest = request
        directUploadStarting = true
        transferStatus = "正在启动远端 rz"
        writeAsyncToProcess(Array("rz\r".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(10)) { [weak self] in
            guard let self, self.directUploadRequest == request else { return }
            self.queuedDirectUploadFiles = nil
            self.directUploadRequest = nil
            self.directUploadStarting = false
            self.transferStatus = "无法启动上传：远端未进入 rz"
        }
        return true
    }

    @discardableResult
    func accept(_ files: [URL]) -> Bool {
        guard let direction = waitingFor, let first = files.first else { return false }
        if direction == .remoteSends {
            guard let transfer else { return false }
            transfer.setDownloadDestination(first)
            clearPending()
            return true
        }
        guard files.allSatisfy({ $0.isFileURL && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else {
            transferStatus = "请选择常规文件"
            return false
        }
        let initial = pendingBytes
        clearPending()
        return startTransfer(mode: .send(files: files), direction: direction, initial: initial)
    }

    private func startTransfer(mode: ZmodemTransfer.Mode, direction: ZmodemDirection, initial: [UInt8]) -> Bool {
        let next = ZmodemTransfer(mode: mode, waitsForDownloadDestination: direction == .remoteSends)
        transfer = next
        transferring = true
        transferStatus = direction == .remoteSends ? "下载中" : "上传中"
        lastProgressUpdate = .now()
        let action = transferStatus
        next.onSendToRemote = { [weak self] bytes in
            self?.processWriter?.writeBlocking(bytes) ?? false
        }
        next.onTrailingRemoteBytes = { [weak self] bytes in self?.terminal.feed(byteArray: bytes[...]) }
        next.onProgress = { [weak self] progress in
            guard let self, self.transfer?.isCancelled == false else { return }
            let now = DispatchTime.now()
            guard now.uptimeNanoseconds - self.lastProgressUpdate.uptimeNanoseconds >= 150_000_000 else { return }
            self.lastProgressUpdate = now
            let bytes = direction == .remoteSends ? progress.bytesFromRemote : progress.bytesToRemote
            let amount = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
            self.transferStatus = "\(action) · \(amount)"
        }
        next.onFinish = { [weak self, weak next] status in
            guard let self, let next, self.transfer === next else { return }
            self.transferring = false
            self.transfer = nil
            self.detector = ZmodemDetector()
            if self.waitingFor == .remoteSends {
                self.clearPending()
            }
            if next.isCancelled {
                self.transferStatus = "传输已取消"
            } else if status == 0 {
                self.transferStatus = "传输完成"
            } else if let failure = next.downloadSaveError {
                self.transferStatus = "无法保存下载：\(failure)"
            } else {
                self.transferStatus = "传输失败（退出状态 \(status)）"
            }
        }
        do {
            try next.start(initialRemoteBytes: initial)
            return true
        } catch {
            transferring = false
            transfer = nil
            writeAsyncToProcess(ZmodemDetector.cancelSequence)
            transferStatus = "无法启动传输：\(error.localizedDescription)"
            return false
        }
    }

    func cancelTransfer() {
        if waitingFor != nil {
            abortPending("传输已取消")
        } else if let transfer {
            transferStatus = "正在取消"
            transfer.cancel()
        } else if directUploadStarting {
            clearQueuedDirectUpload()
            writeAsyncToProcess([0x03])
            transferStatus = "传输已取消"
        }
    }

    private func abortPending(_ message: String) {
        clearQueuedDirectUpload()
        clearPending()
        if let transfer {
            transfer.cancel()
        } else {
            writeAsyncToProcess(ZmodemDetector.cancelSequence)
        }
        transferStatus = message
    }

    private func writeAsyncToProcess(_ bytes: [UInt8]) {
        processWriter?.writeAsync(bytes)
    }

    private func clearQueuedDirectUpload() {
        queuedDirectUploadFiles = nil
        directUploadRequest = nil
        directUploadStarting = false
    }

    private func clearPending() {
        waitingFor = nil
        pendingID = nil
        pendingBytes = []
        let chooser = panel
        panel = nil
        if let chooser, let window = chooser.sheetParent {
            window.endSheet(chooser, returnCode: .cancel)
        }
    }

    private func injectSavedPasswordIfNeeded(_ output: ArraySlice<UInt8>) {
        guard profile.savesPassword, !injectedSavedPassword, passwordPromptDetector.scan(output) else { return }
        injectedSavedPassword = true
        guard let password = try? PasswordStore.read(PasswordStore.account(for: profile)),
              !password.isEmpty else { return }
        writeAsyncToProcess(Array((password + "\r").utf8))
    }
}

extension SSHSession: LocalProcessDelegate {
    func getWindowSize() -> winsize {
        winsize(
            ws_row: UInt16(clamping: terminal.terminal.rows),
            ws_col: UInt16(clamping: terminal.terminal.cols),
            ws_xpixel: UInt16(clamping: Int(terminal.bounds.width)),
            ws_ypixel: UInt16(clamping: Int(terminal.bounds.height))
        )
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard !disconnected else { return }
        disconnected = true
        connectionStatus = "SSH 会话已结束"
        cancelTransfer()
        terminal.feed(text: "\r\n[LiteSSH] SSH 会话已结束\r\n")
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        if let transfer {
            transfer.receiveFromRemote(Array(slice))
        } else if waitingFor != nil {
            // Cap buffered output if the remote retries while the chooser is open.
            if pendingBytes.count + slice.count > 1_048_576 {
                abortPending("取消传输：等待选择时接收到过多数据")
            } else {
                pendingBytes.append(contentsOf: slice)
            }
        } else {
            let result = detector.scan(slice)
            terminal.feed(byteArray: result.passthrough[...])
            injectSavedPasswordIfNeeded(result.passthrough[...])
            guard !disconnected, let trigger = result.trigger else { return }
            let request = UUID()
            pendingID = request
            pendingBytes = trigger.bytes
            waitingFor = trigger.direction
            transferStatus = trigger.direction == .remoteSends ? "远端正在发送文件" : "远端正在等待文件"
            if trigger.direction == .remoteSends {
                // Start receiving into temporary storage immediately. The final directory is
                // only needed when the transfer completes, so a slow directory picker cannot
                // make the remote sz process time out while it waits for ZRINIT.
                let temporary = FileManager.default.temporaryDirectory
                if startTransfer(mode: .receive(into: temporary), direction: .remoteSends, initial: trigger.bytes) {
                    pendingBytes = []
                } else {
                    clearPending()
                    return
                }
            } else if let files = queuedDirectUploadFiles {
                clearQueuedDirectUpload()
                _ = accept(files)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(60)) { [weak self] in
                guard let self, self.pendingID == request else { return }
                self.abortPending("取消传输：文件选择超时")
            }
        }
    }
}

extension SSHSession: TerminalViewDelegate {
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard process.running else { return }
        var size = getWindowSize()
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &size)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if transferring || waitingFor != nil || directUploadStarting {
            if data.elementsEqual([0x03]) { cancelTransfer() }
        } else {
            writeAsyncToProcess(Array(data))
        }
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
