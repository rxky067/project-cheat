import SwiftUI

struct RuntimePatcherView: View {
    @State private var targetName: String = "MHMobile-IOS-Shipping"
    @State private var targetPid: Int32 = 0
    @State private var attachedProc: UInt64 = 0
    @State private var attached: Bool = false
    @State private var patchedAnogs: Bool = false
    @State private var log: String = ""
    @State private var isBusy: Bool = false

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
                        Text("Patch ret di _AnoSDKInit, _AnoSDKIoctl, _AnoSDKGetReportData.")
                            .font(.caption).foregroundColor(.secondary)
                        Button(action: patchAnogs) {
                            Label("Patch Anogs (1.1.6)", systemImage: "wrench.and.screwdriver")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!attached || isBusy)
                        if patchedAnogs {
                            HStack {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                                Text("Anogs patched").font(.caption)
                            }
                        }
                    }
                }

                if patchedAnogs {
                    ModMenuView(pid: targetPid, expectedProc: attachedProc, log: $log) {
                        self.attached = false
                        self.targetPid = 0
                        self.attachedProc = 0
                        self.patchedAnogs = false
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

                Button("Clear Log") { log = "" }
                    .buttonStyle(.bordered).font(.caption)
            }
            .padding()
        }
        .navigationTitle("Runtime Patcher")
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
                    self.appendLog("attach OK pid=\(target.pid) proc=0x\(String(target.proc, radix: 16)) vm_map=0x\(String(target.vm_map, radix: 16))")
                } else {
                    self.targetPid = 0
                    self.attachedProc = 0
                    self.attached = false
                    self.patchedAnogs = false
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
                    self.appendLog("attach game OK pid=\(target.pid) name='\(self.targetName)'")
                } else {
                    self.targetPid = 0
                    self.attached = false
                    self.attachedProc = 0
                    self.patchedAnogs = false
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
        isBusy = true
        patchedAnogs = false
        appendLog("patching anogs 1.1.6 …")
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
            let rIoctl = UInt64(ANO_116_IOCTL)
            let rReport = UInt64(ANO_116_GET_REPORT)

            func inBounds(_ off: UInt64) -> Bool {
                guard off <= size, (size - off) >= 4 else { return false }
                return base <= UInt64.max - off
            }
            guard inBounds(rInit), inBounds(rIoctl), inBounds(rReport) else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.appendLog("patch: offset out of bounds (base=0x\(String(base, radix: 16)) size=0x\(String(size, radix: 16)))")
                }
                return
            }

            let rc1 = pe_patch_ret(&target, base + rInit)
            let rc2 = pe_patch_ret(&target, base + rIoctl)
            let rc3 = pe_patch_ret(&target, base + rReport)

            DispatchQueue.main.async {
                self.isBusy = false
                self.patchedAnogs = (rc1 == 0 && rc2 == 0 && rc3 == 0)
                self.appendLog("anogs base=0x\(String(base, radix: 16)) size=0x\(String(size, radix: 16))")
                self.appendLog("patch rc: init=\(rc1) ioctl=\(rc2) report=\(rc3)")
                if self.patchedAnogs {
                    self.appendLog("anogs patched OK ✓")
                }
            }
        }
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
