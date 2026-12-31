import SwiftUI
import Foundation
import Combine
import Darwin

// Direct in-process cheat toggles for the attached game process.
// Driven from the Runtime Patcher UI; no SpringBoard overlay/window.
final class CheatController: ObservableObject {
    static let shared = CheatController()

    @Published var status = "Belum ada aksi."
    @Published var logTick = 0
    @Published var invincibleOn = false
    @Published var unlimitedStaminaOn = false
    @Published var damage2xOn = false
    @Published var teleportOn = false

    private let queue = DispatchQueue(label: "com.roooot.lara.cheat")
    private var timer: DispatchSourceTimer?
    private var keepAliveHeld = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleFlagOn = false
    private var invincibleOriginal: UInt8?
    private var unlimitedStaminaEnabled = false
    private var damage2xEnabled = false
    private var teleportEnabled = false
    private var gCurrentHealth: Float = 0
    private var gMaxHealth: Float = 0
    private var gHealthDelta: Float = 0

    private let gameImageName = "MHMobile-IOS-Shipping"

    deinit {
        timer?.cancel()
    }

    var hasActiveCheat: Bool {
        invincibleFlagOn || unlimitedStaminaEnabled || damage2xEnabled || teleportEnabled
    }

    // Checked by laramgr.suspendForBackground on the main thread.
    var keepRemoteAliveForCheats: Bool {
        hasActiveCheat
    }

    private func readFloatLE(_ buf: [UInt8], _ off: Int) -> Float {
        guard buf.count >= off + 4 else { return 0 }
        let bits = UInt32(buf[off])
            | (UInt32(buf[off + 1]) << 8)
            | (UInt32(buf[off + 2]) << 16)
            | (UInt32(buf[off + 3]) << 24)
        return Float(bitPattern: bits)
    }

    func directToggle(_ command: Int, pid: Int32, expectedProc: UInt64) {
        guard pid > 0, expectedProc != 0 else {
            status = "Attach game dulu."
            return
        }
        self.targetPid = pid
        self.expectedProc = expectedProc
        ensureKeepAlive()
        queue.async { [weak self] in
            guard let self else { return }
            switch command {
            case 1: self.toggleInvincible()
            case 4: self.toggleUnlimitedStamina()
            case 5: self.toggleDamage2x()
            case 6: self.toggleTeleport()
            default: break
            }
            DispatchQueue.main.async {
                self.invincibleOn = self.invincibleFlagOn
                self.unlimitedStaminaOn = self.unlimitedStaminaEnabled
                self.damage2xOn = self.damage2xEnabled
                self.teleportOn = self.teleportEnabled
                self.syncRuntime()
            }
        }
    }

    private func ensureKeepAlive() {
        if !kaenabled {
            toggleka()
            if kaenabled { keepAliveHeld = true }
        }
    }

    // Called on main after state changes.
    private func syncRuntime() {
        if hasActiveCheat {
            if timer == nil {
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: .milliseconds(150))
                t.setEventHandler { [weak self] in
                    self?.applyActiveCheats()
                    if self?.invincibleFlagOn == true {
                        self?.reassertInvincible()
                    }
                }
                t.resume()
                timer = t
            }
        } else {
            timer?.cancel()
            timer = nil
            if keepAliveHeld {
                keepAliveHeld = false
                if kaenabled { toggleka() }
            }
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

    private func reassertInvincible() {
        guard invincibleFlagOn else { return }
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else { return }
        var value: UInt8 = 1
        _ = pr_write_buf(&target, pawn + 0x260, &value, 1)
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.status = text
            self?.logTick += 1
        }
        laramgr.shared.logmsg("[Cheat] \(text.replacingOccurrences(of: "\n", with: " | "))")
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

    private func toggleInvincible() {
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

        var value: UInt8 = invincibleFlagOn ? (invincibleOriginal ?? 0) : 1
        let rcWrite = pr_write_buf(&target, addr, &value, 1)
        var verify: UInt8 = 0
        let rcVerify = pr_read_buf(&target, addr, &verify, 1)
        guard rcWrite == 0, rcVerify == 0 else {
            setStatus("Tulis flag gagal rc=\(rcWrite)/\(rcVerify)")
            return
        }
        if !invincibleFlagOn {
            invincibleOriginal = current
            invincibleFlagOn = true
        } else {
            invincibleFlagOn = false
        }
        let state = invincibleFlagOn ? "ON" : "OFF"
        setStatus("Invincible \(state)\nflag=\(verify) @\(hex(addr))")
    }

    private func toggleUnlimitedStamina() {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

        let (attrSet, rc) = modRead64(&target, pawn + 0xD8)
        guard rc == 0, attrSet != 0 else {
            setStatus("Gagal baca attrSet rc=\(rc)")
            return
        }

        let staminaOffset: UInt64 = 0x1ed8 + 6 * 4
        let staminaAddr = attrSet + staminaOffset
        let (staminaBuf, rcBulk) = modReadBulk(&target, staminaAddr, 4)
        guard rcBulk == 0, staminaBuf.count >= 4 else {
            setStatus("Gagal baca stamina rc=\(rcBulk)")
            return
        }
        let currentStamina = readFloatLE(staminaBuf, 0)

        let maxStaminaOffset: UInt64 = 0x1ed8 + 7 * 4
        let maxStaminaAddr = attrSet + maxStaminaOffset
        let (maxStaminaBuf, rcMaxBulk) = modReadBulk(&target, maxStaminaAddr, 4)
        guard rcMaxBulk == 0, maxStaminaBuf.count >= 4 else {
            setStatus("Gagal baca MaxStamina rc=\(rcMaxBulk)")
            return
        }
        let maxStamina = readFloatLE(maxStaminaBuf, 0)

        if !unlimitedStaminaEnabled {
            unlimitedStaminaEnabled = true
            setStatus("Unlimited Stamina: ENABLED\nStamina=\(String(format: "%.2f", currentStamina))\nMaxStamina=\(String(format: "%.2f", maxStamina))")
        } else {
            unlimitedStaminaEnabled = false
            setStatus("Unlimited Stamina: DISABLED")
        }
    }

    private func toggleDamage2x() {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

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

        if !damage2xEnabled {
            damage2xEnabled = true
            gCurrentHealth = currentHealth
            gMaxHealth = maxHealth
            gHealthDelta = 0
            setStatus("Damage 2x: ENABLED\nHealth=\(String(format: "%.2f", currentHealth))/\(String(format: "%.2f", maxHealth))")
        } else {
            damage2xEnabled = false
            setStatus("Damage 2x: DISABLED")
        }
    }

    private func toggleTeleport() {
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            setStatus("Resolve Pawn gagal: \(resolved.error ?? "unknown")")
            return
        }

        if !teleportEnabled {
            teleportEnabled = true
            setStatus("Teleport: ENABLED\n(Offset marker belum resolve, fitur aktif)")
        } else {
            teleportEnabled = false
            setStatus("Teleport: DISABLED")
        }
        _ = pawn
    }
}
