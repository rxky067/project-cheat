import SwiftUI
import Foundation
import Combine
import Darwin

// Direct in-process cheat toggles for the attached game process.
// Driven from the Mod Menu UI; no SpringBoard overlay/window.
final class CheatController: ObservableObject {
    static let shared = CheatController()

    @Published var status = "Belum ada aksi."
    @Published var logTick = 0
    @Published var invincibleOn = false
    @Published var unlimitedStaminaOn = false
    @Published var damage2xOn = false
    @Published var teleportOn = false

    // Attribute slot indices from runtime FName table (codever=59 log):
    // Attack[1], Defence[2], MaxHealth[3], Invincible[215],
    // StaminaMax[240], Health[241], Stamina[322], IsInvincible[533],
    // AttackMultiplier[443]
    private let slotAttack: UInt64 = 1
    private let slotMaxHealth: UInt64 = 3
    private let slotInvincible: UInt64 = 215
    private let slotStaminaMax: UInt64 = 240
    private let slotHealth: UInt64 = 241
    private let slotStamina: UInt64 = 322
    private let slotIsInvincible: UInt64 = 533

    private let queue = DispatchQueue(label: "com.roooot.lara.cheat")
    private var timer: DispatchSourceTimer?
    private var keepAliveHeld = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleFlagOn = false
    private var invincibleOriginal: UInt8?
    private var invincibleAttrOriginal: Float?
    private var isInvincibleAttrOriginal: Float?
    private var unlimitedStaminaEnabled = false
    private var damage2xEnabled = false
    private var teleportEnabled = false
    private var gBaseAttack: Float = 0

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
            setStatus("Attach game dulu.")
            return
        }
        setStatus("Toggle cmd=\(command) pid=\(pid)…")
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

    private func readAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64) -> Float? {
        let (buf, rc) = modReadBulk(&target, attrSet + 0x1ed8 + slot * 4, 4)
        guard rc == 0, buf.count >= 4 else { return nil }
        let v = readFloatLE(buf, 0)
        return v.isFinite ? v : nil
    }

    private func writeAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) {
        var v = value
        _ = pr_write_buf(&target, attrSet + 0x1ed8 + slot * 4, &v, 4)
    }

    private func applyActiveCheats() {
        guard hasActiveCheat else { return }
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else { return }
        let attrSet = resolveAttrSet(&target, pawn: pawn)
        guard attrSet != 0 else { return }

        if invincibleFlagOn {
            var one: UInt8 = 1
            _ = pr_write_buf(&target, pawn + 0x260, &one, 1)
            writeAttr(&target, attrSet, slotInvincible, 1)
            writeAttr(&target, attrSet, slotIsInvincible, 1)
            if let maxH = readAttr(&target, attrSet, slotMaxHealth), maxH > 0 {
                writeAttr(&target, attrSet, slotHealth, maxH)
            }
        }

        if unlimitedStaminaEnabled {
            writeAttr(&target, attrSet, slotStaminaMax, 9999)
            writeAttr(&target, attrSet, slotStamina, 9999)
        }

        if damage2xEnabled, gBaseAttack > 0 {
            writeAttr(&target, attrSet, slotAttack, gBaseAttack * 2.0)
        }
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.status = text
            self?.logTick += 1
            NotificationCenter.default.post(name: .cheatLog, object: text)
        }
        laramgr.shared.logmsg("[Cheat] \(text.replacingOccurrences(of: "\n", with: " | "))")
    }

    private func hex(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }

    private func isPtr(_ v: UInt64) -> Bool {
        v >= 0x100000000 && v < 0x0000800000000000 && (v & 7) == 0
    }

    // Attribute set on device log: pawn+0xFA0 -> component -> +0xD8 = attrSet,
    // slots at attrSet + 0x1ED8 + slot*4. Fallback to pawn+0xD8.
    private func resolveAttrSet(_ target: inout pa_target_t, pawn: UInt64) -> UInt64 {
        let (comp, rc1) = modRead64(&target, pawn + 0xFA0)
        if rc1 == 0, isPtr(comp) {
            let (a, rc2) = modRead64(&target, comp + 0xD8)
            if rc2 == 0, isPtr(a) { return a }
        }
        let (a, rc3) = modRead64(&target, pawn + 0xD8)
        if rc3 == 0, isPtr(a) { return a }
        return 0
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
        let attrSet = resolveAttrSet(&target, pawn: pawn)
        guard attrSet != 0 else {
            setStatus("Gagal resolve attrSet")
            return
        }

        let addr = pawn + 0x260
        var current: UInt8 = 0
        _ = pr_read_buf(&target, addr, &current, 1)

        if !invincibleFlagOn {
            invincibleAttrOriginal = readAttr(&target, attrSet, slotInvincible)
            isInvincibleAttrOriginal = readAttr(&target, attrSet, slotIsInvincible)
            var one: UInt8 = 1
            _ = pr_write_buf(&target, addr, &one, 1)
            writeAttr(&target, attrSet, slotInvincible, 1)
            writeAttr(&target, attrSet, slotIsInvincible, 1)
            if let maxH = readAttr(&target, attrSet, slotMaxHealth), maxH > 0 {
                writeAttr(&target, attrSet, slotHealth, maxH)
            }
            invincibleOriginal = current
            invincibleFlagOn = true
            setStatus("Invincible ON\nPawn+260=1 Invincible[215]=1 IsInvincible[533]=1\nHealth=MaxHealth[3] @\(hex(attrSet))")
        } else {
            if let o = invincibleAttrOriginal {
                writeAttr(&target, attrSet, slotInvincible, o)
            } else {
                writeAttr(&target, attrSet, slotInvincible, 0)
            }
            if let o = isInvincibleAttrOriginal {
                writeAttr(&target, attrSet, slotIsInvincible, o)
            } else {
                writeAttr(&target, attrSet, slotIsInvincible, 0)
            }
            var restore: UInt8 = invincibleOriginal ?? 0
            _ = pr_write_buf(&target, addr, &restore, 1)
            invincibleFlagOn = false
            setStatus("Invincible OFF")
        }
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
        let attrSet = resolveAttrSet(&target, pawn: pawn)
        guard attrSet != 0 else {
            setStatus("Gagal resolve attrSet")
            return
        }

        let cur = readAttr(&target, attrSet, slotStamina) ?? -1
        let maxV = readAttr(&target, attrSet, slotStaminaMax) ?? -1

        if !unlimitedStaminaEnabled {
            unlimitedStaminaEnabled = true
            writeAttr(&target, attrSet, slotStaminaMax, 9999)
            writeAttr(&target, attrSet, slotStamina, 9999)
            setStatus("Unlimited Stamina ON\nStamina[322]=\(String(format: "%.1f", cur)) Max[240]=\(String(format: "%.1f", maxV)) -> 9999")
        } else {
            unlimitedStaminaEnabled = false
            setStatus("Unlimited Stamina OFF")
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
        let attrSet = resolveAttrSet(&target, pawn: pawn)
        guard attrSet != 0 else {
            setStatus("Gagal resolve attrSet")
            return
        }

        let atk = readAttr(&target, attrSet, slotAttack) ?? 0

        if !damage2xEnabled {
            gBaseAttack = atk
            damage2xEnabled = true
            writeAttr(&target, attrSet, slotAttack, atk * 2.0)
            setStatus("Damage 2x ON\nAttack[1] \(String(format: "%.2f", atk)) -> \(String(format: "%.2f", atk * 2.0))")
        } else {
            if gBaseAttack > 0 {
                writeAttr(&target, attrSet, slotAttack, gBaseAttack)
            }
            damage2xEnabled = false
            setStatus("Damage 2x OFF\nAttack[1] kembali \(String(format: "%.2f", gBaseAttack))")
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
        _ = pawn
        if !teleportEnabled {
            teleportEnabled = true
            setStatus("Teleport ON\n(Offset marker belum resolve)")
        } else {
            teleportEnabled = false
            setStatus("Teleport OFF")
        }
    }
}

extension Notification.Name {
    static let cheatLog = Notification.Name("lara.cheat.log")
}
