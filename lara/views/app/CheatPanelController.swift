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
    @Published var directInvincibleOn = false
    @Published var directStaminaOn = false
    @Published var directDamage2xOn = false
    @Published var directTeleportOn = false

    private let loopQueue = DispatchQueue(label: "com.roooot.lara.cheatpanel")
    private let directQueue = DispatchQueue(label: "com.roooot.lara.cheatdirect")
    private var directTimer: DispatchSourceTimer?
    private var directKeepAliveHeld = false
    private let lock = NSLock()
    private var stopRequested = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleOn = false
    private var invincibleOriginal: UInt8?
    private var autoKeepAlive = false
    private var pendingForegroundCleanup = false
    private var unlimitedStaminaEnabled = false
    private var damage2xEnabled = false
    private var teleportEnabled = false
    private var gCurrentHealth: Float = 0
    private var gMaxHealth: Float = 0
    private var gHealthDelta: Float = 0

    private func readFloatLE(_ buf: [UInt8], _ off: Int) -> Float {
        guard buf.count >= off + 4 else { return 0 }
        let bits = UInt32(buf[off])
            | (UInt32(buf[off + 1]) << 8)
            | (UInt32(buf[off + 2]) << 16)
            | (UInt32(buf[off + 3]) << 24)
        return Float(bitPattern: bits)
    }

    private let gameImageName = "MHMobile-IOS-Shipping"

    // Checked by laramgr.suspendForBackground on the main thread.
    var keepRemoteAliveForOverlay: Bool {
        panelActive || pendingForegroundCleanup
            || directInvincibleOn || directStaminaOn
            || directDamage2xOn || directTeleportOn
    }

    var hasDirectCheatActive: Bool {
        directInvincibleOn || directStaminaOn || directDamage2xOn || directTeleportOn
    }

    func directToggle(_ command: Int, pid: Int32, expectedProc: UInt64) {
        guard pid > 0, expectedProc != 0 else {
            status = "Attach game dulu."
            return
        }
        self.targetPid = pid
        self.expectedProc = expectedProc
        ensureDirectKeepAlive()
        directQueue.async { [weak self] in
            guard let self else { return }
            switch command {
            case 1: self.toggleInvincible(nil)
            case 2: self.probePlayer(nil)
            case 4: self.toggleUnlimitedStamina(nil)
            case 5: self.toggleDamage2x(nil)
            case 6: self.teleportToMarker(nil)
            default: break
            }
            DispatchQueue.main.async {
                self.directInvincibleOn = self.invincibleOn
                self.directStaminaOn = self.unlimitedStaminaEnabled
                self.directDamage2xOn = self.damage2xEnabled
                self.directTeleportOn = self.teleportEnabled
                self.syncDirectRuntime()
            }
        }
    }

    private func ensureDirectKeepAlive() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !kaenabled {
                toggleka()
                if kaenabled { self.directKeepAliveHeld = true }
            }
        }
    }

    // Called on main after direct state changes.
    private func syncDirectRuntime() {
        if hasDirectCheatActive {
            if directTimer == nil {
                let t = DispatchSource.makeTimerSource(queue: directQueue)
                t.schedule(deadline: .now(), repeating: .milliseconds(150))
                t.setEventHandler { [weak self] in
                    self?.applyActiveCheats()
                    // Invincible flag can be re-asserted cheaply in direct mode.
                    if self?.invincibleOn == true {
                        self?.reassertInvincible()
                    }
                }
                t.resume()
                directTimer = t
            }
        } else {
            directTimer?.cancel()
            directTimer = nil
            if directKeepAliveHeld {
                directKeepAliveHeld = false
                if !panelActive && !autoKeepAlive && kaenabled {
                    toggleka()
                }
            }
        }
    }

    private func reassertInvincible() {
        guard invincibleOn else { return }
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else { return }
        var value: UInt8 = 1
        _ = pr_write_buf(&target, pawn + 0x260, &value, 1)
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
                    case 4: self.toggleUnlimitedStamina(rawProc)
                    case 5: self.toggleDamage2x(rawProc)
                    case 6: self.teleportToMarker(rawProc)
                    default: break
                    }
                }
                self.applyActiveCheats()
                usleep(150_000)
            }
            laramgr.shared.logmsg("[CheatPanel] poll loop exited")
        }
    }

    private func applyActiveCheats() {
        guard unlimitedStaminaEnabled || damage2xEnabled else { return }
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else { return }
        let (attrSet, rc) = modRead64(&target, pawn + 0xD8)
        guard rc == 0, attrSet != 0 else { return }

        if unlimitedStaminaEnabled {
            let maxAddr = attrSet + UInt64(0x1ed8 + 7 * 4)
            let (buf, rcB) = modReadBulk(&target, maxAddr, 4)
            if rcB == 0, buf.count >= 4 {
                var maxV = readFloatLE(buf, 0)
                _ = pr_write_buf(&target, attrSet + UInt64(0x1ed8 + 6 * 4), &maxV, 4)
            }
        }

        if damage2xEnabled {
            let hAddr = attrSet + UInt64(0x1ed8 + 1 * 4)
            let (buf, rcB) = modReadBulk(&target, hAddr, 4)
            if rcB == 0, buf.count >= 4 {
                let h = readFloatLE(buf, 0)
                if gCurrentHealth > 0 && h < gCurrentHealth {
                    let delta = gCurrentHealth - h
                    var newH = h - delta
                    if newH < 0 { newH = 0 }
                    _ = pr_write_buf(&target, hAddr, &newH, 4)
                    gCurrentHealth = newH
                } else {
                    gCurrentHealth = h
                }
            }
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

    private func toggleInvincible(_ rawProc: UnsafeMutableRawPointer?) {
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
        if let rawProc { title.withCString { _ = cy_cheatpanel_set_button_title(rawProc, 1, $0) } }
        let state = invincibleOn ? "ON" : "OFF"
        setStatus("Invincible \(state)\nflag=\(verify) @\(hex(addr))")
    }

    private func probePlayer(_ rawProc: UnsafeMutableRawPointer?) {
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

    private func toggleUnlimitedStamina(_ rawProc: UnsafeMutableRawPointer?) {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

        // Read attribute component at pawn+0xD8 (attrSet pointer)
        let (attrSet, rc) = modRead64(&target, pawn + 0xD8)
        guard rc == 0, attrSet != 0 else {
            setStatus("Gagal baca attrSet rc=\(rc)")
            return
        }

        // From log analysis: slot 6 = Stamina, slot 7 = likely StaminaMax
        // Read Stamina at attrSet + 0x1ed8 + 6*4
        let staminaOffset: UInt64 = 0x1ed8 + 6 * 4
        let staminaAddr = attrSet + staminaOffset
        let (staminaBuf, rcBulk) = modReadBulk(&target, staminaAddr, 4)
        guard rcBulk == 0, staminaBuf.count >= 4 else {
            setStatus("Gagal baca stamina rc=\(rcBulk)")
            return
        }
        let currentStamina = readFloatLE(staminaBuf, 0)

        // Read MaxStamina at attrSet + 0x1ed8 + 7*4
        let maxStaminaOffset: UInt64 = 0x1ed8 + 7 * 4
        let maxStaminaAddr = attrSet + maxStaminaOffset
        let (maxStaminaBuf, rcMaxBulk) = modReadBulk(&target, maxStaminaAddr, 4)
        guard rcMaxBulk == 0, maxStaminaBuf.count >= 4 else {
            setStatus("Gagal baca MaxStamina rc=\(rcMaxBulk)")
            return
        }
        let maxStamina = readFloatLE(maxStaminaBuf, 0)

        // Toggle state
        if !unlimitedStaminaEnabled {
            unlimitedStaminaEnabled = true
            // Write Stamina = MaxStamina every poll cycle will be handled in the loop
            setStatus("Unlimited Stamina: ENABLED\nStamina=\(String(format: "%.2f", currentStamina))\nMaxStamina=\(String(format: "%.2f", maxStamina))")
            if let rawProc { "Stamina: ON".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 4, $0) } }
        } else {
            unlimitedStaminaEnabled = false
            setStatus("Unlimited Stamina: DISABLED")
            if let rawProc { "Stamina: MAX".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 4, $0) } }
        }
    }

    private func toggleDamage2x(_ rawProc: UnsafeMutableRawPointer?) {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

        // Damage 2x: Read Health and track delta
        // From earlier analysis: slot 1 = Health, slot 2 = MaxHealth
        let (attrSet, rc) = modRead64(&target, pawn + 0xD8)
        guard rc == 0, attrSet != 0 else {
            setStatus("Gagal baca attrSet za damage rc=\(rc)")
            return
        }

        let healthOffset: UInt64 = 0x1ed8 + 1 * 4
        let healthAddr = attrSet + healthOffset
        let (healthBuf, rcHealth) = modReadBulk(&target, healthAddr, 4)
        guard rcHealth == 0, healthBuf.count >= 4 else {
            setStatus("Gagal baca Health za damage rc=\(rcHealth)")
            return
        }
        let currentHealth = readFloatLE(healthBuf, 0)

        let maxHealthOffset: UInt64 = 0x1ed8 + 2 * 4
        let maxHealthAddr = attrSet + maxHealthOffset
        let (maxHealthBuf, rcMaxHealth) = modReadBulk(&target, maxHealthAddr, 4)
        guard rcMaxHealth == 0, maxHealthBuf.count >= 4 else {
            setStatus("Gagal baca MaxHealth rc=\(rcMaxHealth)")
            return
        }
        let maxHealth = readFloatLE(maxHealthBuf, 0)

        // Toggle damage 2x
        if !damage2xEnabled {
            damage2xEnabled = true
            // Store current health
            gCurrentHealth = currentHealth
            gMaxHealth = maxHealth
            gHealthDelta = 0
            setStatus("Damage 2x: ENABLED\nHealth=\(String(format: "%.2f", currentHealth))/\(String(format: "%.2f", maxHealth))")
            if let rawProc { "Damage: 2x".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 5, $0) } }
        } else {
            damage2xEnabled = false
            setStatus("Damage 2x: DISABLED")
            if let rawProc { "Damage: 1x".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 5, $0) } }
        }
    }

    private func teleportToMarker(_ rawProc: UnsafeMutableRawPointer?) {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

        // Teleport to marker - pending offset resolution
        // For now, just set status and flag
        if !teleportEnabled {
            teleportEnabled = true
            setStatus("Teleport: ENABLED\n(Offset marker belumresolve, but fitur aktif)")
            if let rawProc { "Teleport: ON".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 6, $0) } }
        } else {
            teleportEnabled = false
            setStatus("Teleport: DISABLED")
            if let rawProc { "Teleport: OFF".withCString { _ = cy_cheatpanel_set_button_title(rawProc, 6, $0) } }
        }
    }
}
