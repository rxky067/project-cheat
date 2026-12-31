import SwiftUI

struct RuntimePatcherView: View {
    @State private var targetName: String = "MHMobile-IOS-Shipping"
    @State private var targetPid: Int32 = 0
    @State private var attachedProc: UInt64 = 0
    @State private var attached: Bool = false
    @State private var patchedAnogs: Bool = false
    @State private var skipAnogsTest: Bool = false
    @State private var anogsMode: Int = 0
    @State private var log: String = ""
    @State private var isBusy: Bool = false
    @ObservedObject private var cheat = CheatController.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Runtime Patcher").font(.largeTitle).bold()
                Text("Attach ke proses game lalu patch fungsi anti-cheat di memori.")
                    .font(.caption).foregroundColor(.secondary)

                GroupBox(label: Label("Target", systemImage: "target")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Process name:")
                            TextField("MHMobile-IOS-Shipping", text: $targetName)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                        HStack {
                            Button(action: attach) {
                                Label("Attach", systemImage: "link")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isBusy)

                            Button(action: attachGame) {
                                Label("Attach Game", systemImage: "gamecontroller")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBusy)
                        }
                        if attached {
                            HStack {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                                Text("Attached: pid=\(targetPid) name=\(targetName)").font(.caption)
                            }
                        }
                    }
                }

                GroupBox(label: Label("Anogs 1.1.6", systemImage: "shield.slash")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Patch return value _AnoSDKInit / _AnoSDKIoctl / _AnoSDKGetReportData (RET polos bikin game keluar).")
                            .font(.caption).foregroundColor(.secondary)
                        Picker("Mode patch", selection: $anogsMode) {
                            Text("Semua return 0").tag(0)
                            Text("Init=1, lain=0").tag(1)
                            Text("Semua return 1").tag(2)
                            Text("GetReport+Ioctl=0 (Init asli)").tag(3)
                            Text("Ioctl=0 saja").tag(4)
                            Text("Init=1 saja").tag(5)
                            Text("GetReport=0 saja").tag(6)
                            Text("GetReport=1 saja").tag(7)
                        }
                        .pickerStyle(.menu)
                        .disabled(isBusy)
                        Button(action: patchAnogs) {
                            Label("Patch Anogs (1.1.6)", systemImage: "wrench.and.screwdriver")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!attached || isBusy)
                        Button(action: testModWithoutAnogs) {
                            Label("Test Mod tanpa Anogs", systemImage: "exclamationmark.triangle")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!attached || isBusy)
                        if patchedAnogs {
                            HStack {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                                Text("Anogs patched").font(.caption)
                            }
                        }
                        if skipAnogsTest {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                                Text("TEST: anogs TIDAK dipatch").font(.caption)
                            }
                        }
                    }
                }

                if patchedAnogs || skipAnogsTest {
                    ModMenuView(pid: targetPid, expectedProc: attachedProc, log: $log) {
                        self.attached = false
                        self.targetPid = 0
                        self.attachedProc = 0
                        self.patchedAnogs = false
                        self.skipAnogsTest = false
                    }
                }

                GroupBox(label: Label("Test", systemImage: "testtube.2")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Button(action: testReadImage) {
                            Label("Test Read Image (anogs base)", systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!attached || isBusy)
                    }
                }

                GroupBox(label: Label("Cheat", systemImage: "bolt.fill")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Aktif langsung tanpa panel overlay. Butuh Attach Game dulu.")
                            .font(.caption).foregroundColor(.secondary)
                        HStack(spacing: 8) {
                            Button {
                                cheat.directToggle(1, pid: targetPid, expectedProc: attachedProc)
                            } label: {
                                Label(cheat.invincibleOn ? "Invincible: ON" : "Invincible: OFF", systemImage: "shield")
                            }
                            .buttonStyle(.bordered)
                            .disabled(!attached || isBusy)

                            Button {
                                cheat.directToggle(4, pid: targetPid, expectedProc: attachedProc)
                            } label: {
                                Label(cheat.unlimitedStaminaOn ? "Stamina: ON" : "Stamina: MAX", systemImage: "figure.run")
                            }
                            .buttonStyle(.bordered)
                            .disabled(!attached || isBusy)
                        }
                        HStack(spacing: 8) {
                            Button {
                                cheat.directToggle(5, pid: targetPid, expectedProc: attachedProc)
                            } label: {
                                Label(cheat.damage2xOn ? "Damage: 2x" : "Damage: 1x", systemImage: "bolt")
                            }
                            .buttonStyle(.bordered)
                            .disabled(!attached || isBusy)

                            Button {
                                cheat.directToggle(6, pid: targetPid, expectedProc: attachedProc)
                            } label: {
                                Label(cheat.teleportOn ? "Teleport: ON" : "Teleport: OFF", systemImage: "location")
                            }
                            .buttonStyle(.bordered)
                            .disabled(!attached || isBusy)
                        }
                    }
                }

                GroupBox(label: Label("Log", systemImage: "doc.text")) {
                    ScrollView {
                        Text(log.isEmpty ? "(empty)" : log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                    }
                    .frame(minHeight: 160)
                }

                HStack(spacing: 10) {
                    Button {
                        #if targetEnvironment(macCatalyst)
                        NSPasteboard.general.setString(log, forType: .string)
                        #else
                        UIPasteboard.general.string = log
                        #endif
                        appendLog("log: di-copy ke clipboard")
                    } label: {
                        Label("Copy All Log", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered).font(.caption)

                    Button("Clear Log") { log = "" }
                        .buttonStyle(.bordered).font(.caption)
                }
            }
            .padding()
        }
        .navigationTitle("Runtime Patcher")
        .onChange(of: cheat.logTick) { _ in
            let line = cheat.status.replacingOccurrences(of: "\n", with: " | ")
            appendLog("[Cheat] \(line)")
        }
    }

    private func appendLog(_ s: String) {
        let ts = Self.timeFmt.string(from: Date())
        log += "[\(ts)] \(s)\n"
    }

    private static func procName(_ target: inout pa_target_t) -> String {
        withUnsafeBytes(of: &target.name) { raw in
            let end = raw.firstIndex(of: 0) ?? raw.endIndex
            return String(decoding: raw[..<end], as: UTF8.self)
        }
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func attach() {
        guard !isBusy else { return }
        let name = targetName
        isBusy = true
        appendLog("attach name=\(name)")
        DispatchQueue.global(qos: .userInitiated).async {
            var target = pa_target_t()
            let rc = name.withCString { cname in
                pa_attach_by_name(cname, &target)
            }
            DispatchQueue.main.async {
                self.isBusy = false
                if rc == 0 {
                    self.targetPid = target.pid
                    self.attachedProc = target.proc
                    self.targetName = Self.procName(&target)
                    self.attached = true
                    self.patchedAnogs = false
                    self.skipAnogsTest = false
                    self.appendLog("attach OK pid=\(target.pid) proc=0x\(String(target.proc, radix: 16)) vm_map=0x\(String(target.vm_map, radix: 16))")
                } else {
                    self.targetPid = 0
                    self.attachedProc = 0
                    self.attached = false
                    self.patchedAnogs = false
                    self.skipAnogsTest = false
                    if rc == -3 {
                        self.appendLog("attach FAILED rc=-3: proses '\(name)' tidak ditemukan (buka game dulu)")
                    } else {
                        self.appendLog("attach FAILED rc=\(rc)")
                    }
                }
            }
        }
    }

    private func attachGame() {
        guard !isBusy else { return }
        isBusy = true
        appendLog("attach game (by name/bundle fallback)")
        DispatchQueue.global(qos: .userInitiated).async {
            var target = pa_target_t()
            let rc = pa_attach_game(&target)
            DispatchQueue.main.async {
                self.isBusy = false
                if rc == 0 {
                    self.targetPid = target.pid
                    self.attachedProc = target.proc
                    self.targetName = Self.procName(&target)
                    self.attached = true
                    self.patchedAnogs = false
                    self.skipAnogsTest = false
                    self.appendLog("attach game OK pid=\(target.pid) name='\(self.targetName)'")
                } else {
                    self.targetPid = 0
                    self.attached = false
                    self.attachedProc = 0
                    self.patchedAnogs = false
                    self.skipAnogsTest = false
                    if rc == -5 {
                        self.appendLog("attach game FAILED rc=-5: process game tidak ditemukan (buka game dulu)")
                    } else {
                        self.appendLog("attach game FAILED rc=\(rc)")
                    }
                }
            }
        }
    }

    private func patchAnogs() {
        guard !isBusy, attached, targetPid > 0, attachedProc != 0 else { return }
        let pid = targetPid
        let expectedProc = attachedProc
        let mode = anogsMode
        isBusy = true
        patchedAnogs = false
        skipAnogsTest = false
        appendLog("patching anogs 1.1.6 mode=\(mode) …")
        DispatchQueue.global(qos: .userInitiated).async {
            var target = pa_target_t()
            let rcAttach = pa_attach_by_pid(pid, &target)
            guard rcAttach == 0 else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    if rcAttach == -3 {
                        // PID hilang: jangan biarkan UI tetap mengaku attached.
                        self.attached = false
                        self.targetPid = 0
                        self.attachedProc = 0
                        self.patchedAnogs = false
                        self.appendLog("patch: PID \(pid) sudah tidak ada (game restart/tertutup); tekan Attach lalu Patch Anogs lagi")
                    } else {
                        self.appendLog("patch: attach failed pid=\(pid) rc=\(rcAttach)")
                    }
                }
                return
            }
            guard target.proc == expectedProc else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.attached = false
                    self.targetPid = 0
                    self.attachedProc = 0
                    self.patchedAnogs = false
                    self.appendLog("patch: target pid/proc berubah (pid=\(pid)); tekan Attach lalu Patch Anogs lagi")
                }
                return
            }

            var base: UInt64 = 0
            var size: UInt64 = 0
            let rcFind = pr_find_image_base(&target, "anogs", &base, &size)
            guard rcFind == 0 else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.appendLog("patch: anogs image not found rc=\(rcFind)")
                }
                return
            }

            let rInit = UInt64(ANO_116_INIT)
            let rReport = UInt64(ANO_116_GET_REPORT)
            // _AnoSDKIoctl is only a 4-byte thunk (b 0x28443c), so patch the
            // real implementation entry to fit "mov w0,#0; ret" (8 bytes).
            let rIoctlReal = UInt64(ANO_116_IOCTL_REAL)

            func inBounds8(_ off: UInt64) -> Bool {
                guard off <= size, (size - off) >= 8 else { return false }
                return base <= UInt64.max - off
            }
            guard inBounds8(rInit), inBounds8(rIoctlReal), inBounds8(rReport) else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.appendLog("patch: offset out of bounds (base=0x\(String(base, radix: 16)) size=0x\(String(size, radix: 16)))")
                }
                return
            }

            var rcInit: Int32 = 0
            var rcIoctl: Int32 = 0
            var rcReport: Int32 = 0
            switch mode {
            case 0:
                rcInit = pe_patch_mov0_ret(&target, base + rInit)
                rcIoctl = pe_patch_mov0_ret(&target, base + rIoctlReal)
                rcReport = pe_patch_mov0_ret(&target, base + rReport)
            case 1:
                rcInit = pe_patch_mov1_ret(&target, base + rInit)
                rcIoctl = pe_patch_mov0_ret(&target, base + rIoctlReal)
                rcReport = pe_patch_mov0_ret(&target, base + rReport)
            case 2:
                rcInit = pe_patch_mov1_ret(&target, base + rInit)
                rcIoctl = pe_patch_mov1_ret(&target, base + rIoctlReal)
                rcReport = pe_patch_mov1_ret(&target, base + rReport)
            case 3:
                rcIoctl = pe_patch_mov0_ret(&target, base + rIoctlReal)
                rcReport = pe_patch_mov0_ret(&target, base + rReport)
            case 4:
                rcIoctl = pe_patch_mov0_ret(&target, base + rIoctlReal)
            case 5:
                rcInit = pe_patch_mov1_ret(&target, base + rInit)
            case 6:
                rcReport = pe_patch_mov0_ret(&target, base + rReport)
            case 7:
                rcReport = pe_patch_mov1_ret(&target, base + rReport)
            default:
                rcIoctl = pe_patch_mov0_ret(&target, base + rIoctlReal)
            }

            DispatchQueue.main.async {
                self.isBusy = false
                self.patchedAnogs = (rcInit == 0 && rcIoctl == 0 && rcReport == 0)
                self.appendLog("anogs base=0x\(String(base, radix: 16)) size=0x\(String(size, radix: 16)) mode=\(mode)")
                self.appendLog("patch rc: init=\(rcInit) ioctl=\(rcIoctl) report=\(rcReport)")
                if self.patchedAnogs {
                    self.appendLog("anogs patched OK ✓")
                }
            }
        }
    }

    private func testModWithoutAnogs() {
        guard !isBusy, attached, targetPid > 0, attachedProc != 0 else { return }
        patchedAnogs = false
        skipAnogsTest = true
        appendLog("TEST: anogs TIDAK dipatch; Mod Menu dibuka untuk tes game/mod")
    }

    private func testReadImage() {
        guard !isBusy, attached, targetPid > 0, attachedProc != 0 else { return }
        let pid = targetPid
        let expectedProc = attachedProc
        isBusy = true
        appendLog("test read anogs image base …")
        DispatchQueue.global(qos: .userInitiated).async {
            var target = pa_target_t()
            let rcAttach = pa_attach_by_pid(pid, &target)
            guard rcAttach == 0 else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    if rcAttach == -3 {
                        self.attached = false
                        self.targetPid = 0
                        self.attachedProc = 0
                        self.patchedAnogs = false
                        self.appendLog("test: PID \(pid) sudah tidak ada (game restart/tertutup); tekan Attach lalu Patch Anogs lagi")
                    } else {
                        self.appendLog("test: attach failed pid=\(pid) rc=\(rcAttach)")
                    }
                }
                return
            }
            guard target.proc == expectedProc else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.attached = false
                    self.targetPid = 0
                    self.attachedProc = 0
                    self.patchedAnogs = false
                    self.appendLog("test: target pid/proc berubah (pid=\(pid)); tekan Attach lalu Patch Anogs lagi")
                }
                return
            }

            var base: UInt64 = 0
            var size: UInt64 = 0
            let rcFind = pr_find_image_base(&target, "anogs", &base, &size)

            var headerBytes: UInt64 = 0
            var readRc: Int32 = -99
            if rcFind == 0 && base != 0 {
                readRc = pr_read_buf(&target, base, &headerBytes, 8)
            }

            DispatchQueue.main.async {
                self.isBusy = false
                self.appendLog("find rc=\(rcFind) base=0x\(String(base, radix: 16)) size=0x\(String(size, radix: 16))")
                self.appendLog("read header rc=\(readRc) magic=0x\(String(headerBytes, radix: 16))")
            }
        }
    }
}

#Preview {
    NavigationView {
        RuntimePatcherView()
    }
}
