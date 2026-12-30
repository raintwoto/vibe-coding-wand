import SwiftUI
import AppKit

private let resources = Bundle.main.resourceURL!
private let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VibeWand")
private let mint = Color(red:0.42,green:0.94,blue:0.78)
private let peach = Color(red:1,green:0.7,blue:0.5)
private let blue = Color(red:0.57,green:0.78,blue:1)
private let cat = NSImage(contentsOf: resources.appendingPathComponent("cat.png"))!

private func query(_ path: String) async -> [String:Any]? {
    let url = URL(string:"http://127.0.0.1:8765/api/"+path)!
    guard let (data,_) = try? await URLSession.shared.data(for: URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:1.5)) else { return nil }
    return try? JSONSerialization.jsonObject(with:data) as? [String:Any]
}

private func runPen(_ action: String) -> (Bool,String) {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath:"/bin/bash")
    task.arguments = [resources.appendingPathComponent("Pen/flash.sh").path,action,"--confirmed"]
    task.standardOutput = pipe
    task.standardError = pipe
    do { try task.run() } catch { return (false,error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return (task.terminationStatus == 0,String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines))
}

@MainActor final class Wand: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var service = false
    @Published var pairedPen = ""
    @Published var online = false
    @Published var trusted = false
    @Published var live = false
    @Published var busy = false
    @Published var battery = -1
    @Published var transport = ""
    @Published var error = ""
    @Published var message = "USB 仅在安装或恢复时需要。"
    @Published var failed = false
    @Published var driver = false
    @Published var downloading = false
    @Published var driverMessage = ""
    @Published var driverError = false
    @Published var showingADB = false

    @Published var updating = false
    @Published var updateMessage = ""
    @Published var updateFailed = false
    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    var canUpdate: Bool { !updating && !live && !busy && !saving && !downloading && !asking }

    func updateApp() {
        guard canUpdate else { return }
        updating = true
        updateFailed = false
        updateMessage = "正在检查 GitHub 正式版…"
        Task {
            defer { updating = false }
            let task = Process(), output = Pipe(), control = Pipe()
            task.executableURL = resources.appendingPathComponent("runtime/bin/WandBridge")
            task.arguments = ["-B","-s","-u",resources.appendingPathComponent("update.py").path]
            task.environment = ["HOME":NSHomeDirectory(), "PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
                                "PYTHONHOME":resources.appendingPathComponent("runtime").path]
            task.standardOutput = output
            task.standardInput = control
            do {
                try FileManager.default.createDirectory(at:support, withIntermediateDirectories:true)
                let logfile = support.appendingPathComponent("update.log")
                FileManager.default.createFile(atPath:logfile.path,contents:nil,attributes:[.posixPermissions:0o600])
                let log = try FileHandle(forWritingTo:logfile)
                task.standardError = log
                task.currentDirectoryURL = support
                try task.run()
                defer { try? control.fileHandleForWriting.close() }
                for try await line in output.fileHandleForReading.bytes.lines {
                    if line != "READY" { updateMessage = line; continue }
                    let mic = await query("mic")
                    guard !busy, !saving, !live, !downloading, !asking,
                          mic?["active"] as? Bool == false || (!service && mic == nil) else {
                        updateMessage = "请结束听写或设备操作后再更新。"
                        updateFailed = true
                        return
                    }
                    updateMessage = "正在安装并重启…"
                    try control.fileHandleForWriting.write(contentsOf:Data("install\n".utf8))
                    updating = false
                    NSApp.terminate(nil)
                    return
                }
                task.waitUntilExit()
                updateFailed = task.terminationStatus != 0
                if updateFailed && updateMessage.hasPrefix("正在") { updateMessage = "更新失败，请查看 update.log" }
            } catch {
                updateFailed = true
                updateMessage = "无法更新 · " + error.localizedDescription
            }
        }
    }

    func downloadDriver() {
        guard !downloading, !busy, !updating else { return }
        downloading = true
        driverError = false
        driverMessage = "正在下载并校验 BlackHole 2ch…"
        Task {
            defer { downloading = false }
            do {
                let downloads = try FileManager.default.url(for: .downloadsDirectory,
                    in: .userDomainMask, appropriateFor: nil, create: true)
                let pkg = try await BlackHoleInstaller.download(to: downloads)
                if NSWorkspace.shared.open(pkg) {
                    driverMessage = "已保存到「下载」。请在安装器中完成安装，按提示重启。"
                } else {
                    driverError = true
                    driverMessage = "无法打开安装器，请在「下载」中双击安装包。"
                    NSWorkspace.shared.activateFileViewerSelecting([pkg])
                }
            } catch {
                driverError = true
                driverMessage = "BlackHole 2ch · " + error.localizedDescription
            }
        }
    }

    @Published var labelDraft = ""
    @Published var savedLabel = ""
    @Published var labelSession = ""
    @Published var suffix = ""
    @Published var labelFeedback = ""
    @Published var saving = false
    var labelValid: Bool {
        labelDraft.isEmpty || (labelDraft.count <= 8 && labelDraft.allSatisfy {
            $0.unicodeScalars.count == 1 && $0.unicodeScalars.allSatisfy { scalar in
                (0x4E00...0x9FFF).contains(scalar.value) || (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar))
            }
        })
    }
    func saveLabel() {
        guard !updating, !saving, !labelSession.isEmpty, labelValid, labelDraft != savedLabel else { return }
        let session = labelSession, text = labelDraft
        saving = true
        labelFeedback = ""
        Task {
            defer { saving = false }
            var request = URLRequest(url: URL(string:"http://127.0.0.1:8765/api/pen-label")!, timeoutInterval:6)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField:"Content-Type")
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject:["session_id":session, "label":text])
                let (data,_) = try await URLSession.shared.data(for:request)
                guard session == labelSession else { return }
                let result = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                if result?["ok"] as? Bool == true {
                    savedLabel = text
                    labelFeedback = text.isEmpty ? "已恢复默认标题" : "已保存到笔上"
                } else { labelFeedback = result?["error"] as? String ?? "保存失败" }
            } catch {
                if session == labelSession { labelFeedback = "未收到确认，请重试" }
            }
        }
    }
    @Published var confirmation = "install"
    @Published var asking = false
    private var bridge: Process?
    private var recovery = BridgeRecovery()
    private var control: FileHandle?
    private var quitting = false
    private var loop: Task<Void,Never>?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let errorFile = support.appendingPathComponent("update-error")
        if let note = try? String(contentsOf:errorFile, encoding:.utf8) {
            updateFailed = true
            updateMessage = note
            try? FileManager.default.removeItem(at:errorFile)
        }
        NSApp.activate(ignoringOtherApps:true)
        loop = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for:.seconds(3))
            }
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if updating || busy || (live && bridge?.isRunning == true) { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        loop?.cancel()
        if bridge?.isRunning == true { bridge?.terminate() }
    }
    func refresh() async {
        let status = await query("status")
        let mic = await query("mic")
        service = status?["wand_online"] != nil
        pairedPen = status?["paired_pen"] as? String ?? ""
        online = status?["connected"] as? Bool ?? false
        let session = (status?["sessions_count"] as? Int == 1) ? (status?["label_session"] as? String ?? "") : ""
        let current = status?["pen_label"] as? String ?? ""
        if labelSession != session || (!saving && labelDraft == savedLabel && current != savedLabel) {
            labelSession = session
            savedLabel = current
            labelDraft = current
            labelFeedback = ""
        }
        suffix = status?["pen_suffix"] as? String ?? ""
        battery = status?["battery"] as? Int ?? -1
        transport = status?["transport"] as? String ?? ""
        live = mic?["active"] as? Bool ?? false
        trusted = mic?["accessibility_trusted"] as? Bool ?? false
        driver = FileManager.default.fileExists(atPath:"/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver")
        if service { error = mic?["last_error"] as? String ?? "" }
        guard !quitting, !Task.isCancelled else { return }
        let action = recovery.check(now: ProcessInfo.processInfo.systemUptime,
            owned: bridge?.isRunning == true, online: service || mic != nil,
            idle: mic?["active"] as? Bool == false,
            blocked: updating || busy || saving || asking || downloading || live,
            activationFailures: mic?["activation_failures"] as? Int ?? 0)
        switch action {
        case .launch: launchBridge()
        case .recycle:
            // The child rechecks its session lock before accepting a restart.
            if bridge?.isRunning == true {
                try? control?.write(contentsOf: Data([1]))
            }
        case .wait: break
        }
    }
    func launchBridge() {
        guard !quitting, !service, !updating, !busy, !live, bridge?.isRunning != true else { return }
        recovery.launched(at: ProcessInfo.processInfo.systemUptime)
        let p = Process()
        do {
            try FileManager.default.createDirectory(at:support,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let url = support.appendingPathComponent("bridge.log")
            FileManager.default.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600])
            let log = try FileHandle(forWritingTo:url)
            p.standardOutput = log
            p.standardError = log
            var env = ProcessInfo.processInfo.environment
            env["PYTHONHOME"] = resources.appendingPathComponent("runtime").path
            env["VIBEWAND_DATA_DIR"] = support.path
            env["PYTHONPATH"] = nil
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env["PYTHONNOUSERSITE"] = "1"
            env["VIBEWAND_OWNER_PID"] = String(ProcessInfo.processInfo.processIdentifier)
            let channel = Pipe()
            _ = fcntl(channel.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            p.standardInput = channel
            p.environment = env
            p.currentDirectoryURL = support
            p.executableURL = resources.appendingPathComponent("runtime/bin/WandBridge")
            p.arguments = ["-B","-s","-u",resources.appendingPathComponent("start.py").path,"--with-sogou-revival"]
            p.terminationHandler = { [weak self] finished in
                DispatchQueue.main.async {
                    guard let self, self.bridge === finished, !self.quitting else { return }
                    self.control = nil
                    self.error = "服务已停止，等待自动恢复。"
                }
            }
            try p.run()
            control = channel.fileHandleForWriting
            bridge = p
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    func pen(_ action:String) {
        guard !updating, !busy, !live else { return }
        busy = true
        failed = false
        message = action == "check" ? "正在检查 USB…" : "正在检查、写入并等待重启，请勿断开 USB。"
        Task {
            let (ok,info) = await Task.detached { runPen(action) }.value
            failed = !ok
            message = info.components(separatedBy:"\n").suffix(2).joined(separator:"\n")
            busy = false
        }
    }
}

struct Panel: View {
    @EnvironmentObject var model: Wand
    func link(_ url:String) { NSWorkspace.shared.open(URL(string:url)!) }
    func tag(_ text:String, _ ok:Bool) -> some View {
        HStack(spacing:6) {
            Circle().fill(ok ? mint : peach).frame(width:7,height:7)
            Text(text).font(.system(size:12,weight:.medium))
        }.padding(.vertical,6).padding(.horizontal,10).background(.white.opacity(0.06),in:Capsule())
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text("VibeWand").font(.system(size:23,weight:.bold,design:.rounded))
                Spacer()
                Text("v" + model.version).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { model.updateApp() } label: {
                    HStack(spacing:4) {
                        if model.updating { ProgressView().controlSize(.small) }
                        else { Image(systemName:"arrow.triangle.2.circlepath") }
                        Text(model.updating ? "更新中" : "检查更新")
                    }
                }.disabled(!model.canUpdate)
                    .help("从 GitHub 自动下载并安装最新正式版，完成后重启 VibeWand")
                tag(model.service ? "服务在线" : "等待服务",model.service)
            }
            if !model.updateMessage.isEmpty {
                Text(model.updateMessage).font(.caption)
                    .foregroundStyle(model.updateFailed ? peach : mint)
                    .fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:20) {
                Image(nsImage:cat).resizable().interpolation(.none).scaledToFit().frame(width:96,height:96)
                VStack(alignment:.leading,spacing:10) {
                    Text(model.pairedPen.isEmpty ? "TR205   /   未绑定" : "TR205   /   已绑定 · \(model.pairedPen)").font(.system(size:11,weight:.bold,design:.monospaced)).foregroundStyle(blue)
                    Text(model.live ? "正在听写" : model.online ? "词典笔已连接" : "等待词典笔").font(.system(size:24,weight:.semibold))
                    if model.online {
                        HStack(spacing:14) {
                            if model.transport == "bt" {
                                HStack(spacing: 5) {
                                    Path { p in
                                        p.move(to: CGPoint(x:1,y:4))
                                        for (x,y) in [(11,13),(6,17),(6,0),(11,4),(1,13)] {
                                            p.addLine(to:CGPoint(x:x,y:y))
                                        }
                                    }.stroke(style:StrokeStyle(lineWidth:1.8,lineCap:.round,lineJoin:.round))
                                        .frame(width:12,height:17).accessibilityHidden(true)
                                    Text("蓝牙")
                                }
                            } else if model.transport == "wifi" {
                                Label("Wi-Fi", systemImage:"wifi")
                            } else {
                                Text(model.transport.uppercased())
                            }
                            if model.battery >= 0 {
                                Label("\(model.battery)%",systemImage:model.battery < 20 ? "battery.25" : "battery.75").foregroundStyle(model.battery < 20 ? peach : mint)
                            }
                        }.font(.system(size:14,weight:.medium,design:.rounded))
                    } else { Text(model.pairedPen.isEmpty ? "请通过 USB 绑定这支笔。" : "请唤醒笔，检查蓝牙配对或连接同一 Wi-Fi。").foregroundStyle(.secondary) }
                }
                Spacer()
            }.padding(18).background(LinearGradient(colors:[Color(red:0.14,green:0.19,blue:0.28),Color(red:0.12,green:0.13,blue:0.19)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:18))
            HStack {
                Button { link("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") } label: {
                    tag(model.trusted ? "辅助功能已开启" : "开启辅助功能 ↗",model.trusted)
                }.buttonStyle(.plain)
                Button { model.downloadDriver() } label: {
                    tag(model.downloading ? "下载中…" : model.driver ? "BlackHole 2ch" : "安装 BlackHole ↓",model.driver)
                }.buttonStyle(.plain).disabled(model.downloading || model.busy || model.live || model.updating)
                    .help(model.driver ? "已安装。点击重新下载安装包" : "直接下载安装包并打开 macOS 安装器")
                Spacer()
                if model.service {
                    Button("控制台 ↗"){link("http://127.0.0.1:8765/")}.buttonStyle(.link)
                } else { Button("启动服务"){ model.launchBridge() } }
            }
            if !model.driverMessage.isEmpty {
                Text(model.driverMessage).font(.caption)
                    .foregroundStyle(model.driverError ? peach : Color.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:7) {
                HStack {
                    Text("本笔标签").font(.headline)
                    if !model.suffix.isEmpty { Text("#" + model.suffix).font(.caption.monospaced()).foregroundStyle(blue) }
                    Spacer()
                    Text("\(model.labelDraft.count)/8").font(.caption.monospacedDigit()).foregroundStyle(model.labelValid ? Color.secondary : peach)
                }
                HStack {
                    TextField("例如  办公室  或  Studio01", text:$model.labelDraft)
                        .disabled(model.updating || model.labelSession.isEmpty || model.saving)
                        .onSubmit { model.saveLabel() }
                        .onChange(of:model.labelDraft) { _,_ in model.labelFeedback = "" }
                    Button(model.saving ? "保存中…" : "保存到笔") { model.saveLabel() }
                        .disabled(model.updating || model.labelSession.isEmpty || model.saving || !model.labelValid || model.labelDraft == model.savedLabel)
                }.controlSize(.large)
                Text(!model.online ? "连接词典笔后即可编辑" : model.labelSession.isEmpty ? "请只连接一支笔，并通过 USB 更新到新版" : !model.labelValid ? "限 1–8 个汉字、字母或数字" : model.labelFeedback.isEmpty ? "亮屏时常显，留空保存可恢复默认标题" : model.labelFeedback)
                    .font(.caption).foregroundStyle(model.labelValid ? Color.secondary : peach)
            }
            if !model.error.isEmpty { Text(model.error).font(.caption).foregroundStyle(peach).lineLimit(2) }
            Divider()
            HStack {
                Label("笔端程序", systemImage:"cable.connector").font(.headline)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("如何开启 ADB？") { model.showingADB = true }
                    .buttonStyle(.link)
                    .popover(isPresented:$model.showingADB) {
                        VStack(alignment:.leading,spacing:12) {
                            Text("开启 USB 调试").font(.title3.bold())
                            Text("搜狗 S10 · TR205 · TMOS 1.5.1").foregroundStyle(blue)
                            Text("1. 正常开机，在原厂系统打开「设置」→「关于本机」，核对型号和版本。")
                            Text("2. 快速连点「序列号」，出现 9 位数字键盘后输入工程口令。")
                            Text("741258963").font(.title2.monospacedDigit().bold()).textSelection(.enabled)
                            Text("3. 打开「ADB 调试」或「USB 调试」，用 USB-C 数据线将这一支笔直连 Mac。")
                            Text("4. 点击「检查 USB」，看到环境检查通过后再绑定。")
                            Text("此固件的 ADB 具有 root 权限，请只连接可信电脑。")
                                .font(.caption).foregroundStyle(peach)
                        }.padding(20).frame(width:340).fixedSize(horizontal:false,vertical:true)
                    }
                Button("检查 USB"){model.pen("check")}.disabled(model.busy || model.live || model.updating)
            }
            HStack {
                Button("绑定或更新"){ model.confirmation = "install"; model.asking = true }.buttonStyle(.borderedProminent).tint(Color(red:0.24,green:0.43,blue:0.83))
                Button("恢复上一版"){model.confirmation = "restore"; model.asking = true}
                Spacer()
                Button("查看日志"){NSWorkspace.shared.open(support)}.buttonStyle(.link)
            }.controlSize(.large).disabled(model.busy || model.live || model.updating)
            Text(model.message).foregroundStyle(model.failed ? peach : Color.secondary).font(.system(size:12)).frame(maxWidth:.infinity,minHeight:34,alignment:.topLeading).textSelection(.enabled)
        }.padding(24).frame(width:478).background(Color(red:0.075,green:0.082,blue:0.116))
        .preferredColorScheme(.dark)
        .alert(model.confirmation=="restore" ? "恢复 USB 连接的词典笔？" : "将 USB 连接的笔绑定到这台 Mac？",isPresented:$model.asking) {
            Button("取消",role:.cancel){}
            Button("确认并重启词典笔"){ model.pen(model.confirmation) }
        } message: {
            Text("请只连接一支搜狗 S10（TR205），确保已开启 ADB。"+(model.confirmation=="restore" ? "将恢复上次安装前备份的程序和配对。" : "将备份旧版，并替换这支笔和这台 Mac 各自原有的绑定。")+"不会改写原厂系统分区。")
        }
    }
}

@main struct VibeWand:App {
    @NSApplicationDelegateAdaptor(Wand.self) var model
    @Environment(\.openWindow) private var openWindow
    var body:some Scene {
        Window("VibeWand", id:"main") { Panel().environmentObject(model) }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing:.newItem) { Button("显示主窗口"){openWindow(id:"main")}.keyboardShortcut("1") } }
        MenuBarExtra("VibeWand", systemImage:model.live ? "mic.fill" : "pencil.tip") {
            Text(model.online ? "TR205  ·  \(model.battery)%" : "等待词典笔")
            Button("显示 VibeWand") {
                openWindow(id:"main")
                NSApp.activate(ignoringOtherApps:true)
            }
            Divider()
            Button("检查更新"){ model.updateApp(); openWindow(id:"main"); NSApp.activate(ignoringOtherApps:true) }.disabled(!model.canUpdate)
            Button("退出 VibeWand") { NSApp.terminate(nil) }.disabled(model.busy || model.live || model.updating)
        }
    }
}
