import SwiftUI
import Foundation
import Combine
import Darwin

// Runs the in-game SpringBoard overlay panel loop while lara is backgrounded.
// The panel itself only sets -tag on its root view; this controller polls that
// tag through RemoteCall and performs the game-process data reads/writes.
final class CheatPanelController: ObservableObject {
    static let shared = CheatPanelController()

    @Published var panelActive = false
    @Published var busy = false
    @Published var status = "Panel belum aktif."

    private let loopQueue = DispatchQueue(label: "com.roooot.lara.cheatpanel")
    private let lock = NSLock()
    private var stopRequested = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleOn = false
    private var invincibleOriginal: UInt8?
    private var autoKeepAlive = false
    private var pendingForegroundCleanup = false

    private let gameImageName = "MHMobile-IOS-Shipping"

    // Checked by laramgr.suspendForBackground on the main thread.
    var keepRemoteAliveForOverlay: Bool {
        panelActive || pendingForegroundCleanup
    }

    private var shouldStopLoop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    private func setStopRequested(_ value: Bool) {
        lock.lock()
        stopRequested = value
        lock.unlock()
    }

    func start(pid: Int32, expectedProc: UInt64) {
        guard !busy, !panelActive else { return }
        guard pid > 0, expectedProc != 0 else {
            status = "Attach game dulu."
            return
        }
        guard laramgr.shared.rcready, let proc = laramgr.shared.sbProc else {
            status = "RemoteCall SpringBoard belum siap. Inisialisasi dulu."
            return
        }

        if !kaenabled {
            toggleka()
            if kaenabled { autoKeepAlive = true }
        }
        guard kaenabled else {
            status = "Keepalive audio gagal; panel tidak bisa hidup di background."
            return
        }

        busy = true
        status = "Memasang panel…"
        self.targetPid = pid
        self.expectedProc = expectedProc
        invincibleOn = false
        invincibleOriginal = nil
        setStopRequested(false)

        let rawProc = Unmanaged.passUnretained(proc).toOpaque()
        loopQueue.async { [weak self] in
            let ok = cy_cheatpanel_start(rawProc)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if ok {
                    self.panelActive = true
                    self.pendingForegroundCleanup = false
                    self.status = "Panel aktif. Pindah ke game."
                    laramgr.shared.logmsg("[CheatPanel] start ok pid=\(pid) kaAuto=\(self.autoKeepAlive)")
                    self.startLoop(rawProc)
                } else {
                    self.finishKeepAliveIfNeeded()
                    self.status = "Gagal pasang panel. Cek log."
                    laramgr.shared.logmsg("[CheatPanel] start failed")
                }
            }
        }
    }

    func stop() {
        guard !busy, panelActive || pendingForegroundCleanup else { return }
        busy = true
        status = "Menutup panel…"
        setStopRequested(true)
        let rawProc = laramgr.shared.sbProc.map { Unmanaged.passUnretained($0).toOpaque() }
        loopQueue.async { [weak self] in
            if let rawProc {
                _ = cy_cheatpanel_stop(rawProc)
            }
            cy_cheatpanel_forget()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.panelActive = false
                self.pendingForegroundCleanup = false
                self.finishKeepAliveIfNeeded()
                self.status = "Panel ditutup."
                laramgr.shared.logmsg("[CheatPanel] stop ok")
            }
        }
    }

    // Called from laramgr.handleSceneBecameActive on main.
    func handleSceneBecameActiveCleanup() {
        if pendingForegroundCleanup && !panelActive {
            pendingForegroundCleanup = false
            finishKeepAliveIfNeeded()
            laramgr.shared.logmsg("[CheatPanel] foreground cleanup: keepalive released")
        }
    }

    private func finishKeepAliveIfNeeded() {
        if autoKeepAlive && kaenabled {
            toggleka()
        }
        autoKeepAlive = false
    }

    private func startLoop(_ rawProc: UnsafeMutableRawPointer) {
        loopQueue.async { [weak self] in
            guard let self else { return }
            while !self.shouldStopLoop {
                let cmd = cy_cheatpanel_poll(rawProc)
                if cmd != 0 {
                    switch cmd {
                    case 1: self.toggleInvincible(rawProc)
                    case 2: self.probePlayer(rawProc)
                    case 3: self.closeFromPanel(rawProc)
                    default: break
                    }
                }
                usleep(150_000)
            }
            laramgr.shared.logmsg("[CheatPanel] poll loop exited")
        }
    }

    private func closeFromPanel(_ rawProc: UnsafeMutableRawPointer) {
        setStopRequested(true)
        _ = cy_cheatpanel_stop(rawProc)
        cy_cheatpanel_forget()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panelActive = false
            self.pendingForegroundCleanup = true
            self.status = "Panel ditutup. Kembali ke lara untuk bersihkan."
            laramgr.shared.logmsg("[CheatPanel] closed from overlay; keepalive held until foreground")
        }
    }

    private func attachGame() -> (pa_target_t, UInt64)? {
        var target = pa_target_t()
        let rcAttach = pa_attach_by_pid(targetPid, &target)
        guard rcAttach == 0 else {
            setStatus("Attach game gagal rc=\(rcAttach)")
            return nil
        }
        guard target.proc == expectedProc else {
            setStatus("PID/proc game berubah; attach ulang di lara")
            return nil
        }
        var base: UInt64 = 0
        var size: UInt64 = 0
        let rcFind = gameImageName.withCString { cname in
            pr_find_image_base(&target, cname, &base, &size)
        }
        guard rcFind == 0, base != 0 else {
            setStatus("Image \(gameImageName) tidak ditemukan rc=\(rcFind)")
            return nil
        }
        return (target, base)
    }

    private func toggleInvincible(_ rawProc: UnsafeMutableRawPointer) {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }
        let addr = pawn + 0x260
        var current: UInt8 = 0
        let rcRead = pr_read_buf(&target, addr, &current, 1)
        guard rcRead == 0 else {
            setStatus("Baca flag gagal rc=\(rcRead)")
            return
        }

        var value: UInt8 = invincibleOn ? (invincibleOriginal ?? 0) : 1
        let rcWrite = pr_write_buf(&target, addr, &value, 1)
        var verify: UInt8 = 0
        let rcVerify = pr_read_buf(&target, addr, &verify, 1)
        guard rcWrite == 0, rcVerify == 0 else {
            setStatus("Tulis flag gagal rc=\(rcWrite)/\(rcVerify)")
            return
        }
        if !invincibleOn {
            invincibleOriginal = current
            invincibleOn = true
        } else {
            invincibleOn = false
        }
        let title = invincibleOn ? "Invincible: ON" : "Invincible: OFF"
        title.withCString { _ = cy_cheatpanel_set_button_title(rawProc, 1, $0) }
        let state = invincibleOn ? "ON" : "OFF"
        setStatus("Invincible \(state)\nflag=\(verify) @\(hex(addr))")
    }

    private func probePlayer(_ rawProc: UnsafeMutableRawPointer) {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Probe Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }
        let (vtable, _) = modRead64(&target, pawn)
        let (attr, _) = modRead64(&target, pawn + 0xA0)
        let (inv, _) = modRead32(&target, pawn + 0x260)
        let vtOk = (vtable == base + 0xC3181A0)
        let text = "pawn=\(hex(pawn))\nA0=\(hex(attr)) inv=\(inv) VT=\(vtOk ? "MATCH" : "MISMATCH")"
        setStatus(text)
        _ = rawProc
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.status = text
        }
        laramgr.shared.logmsg("[CheatPanel] \(text.replacingOccurrences(of: "\n", with: " | "))")
        if let proc = laramgr.shared.sbProc {
            let rawProc = Unmanaged.passUnretained(proc).toOpaque()
            text.withCString { ptr in
                _ = cy_cheatpanel_set_status(rawProc, ptr)
            }
        }
    }

    private func hex(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }
}
