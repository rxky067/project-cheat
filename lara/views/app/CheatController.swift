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
    // Attack[1], Defence[2], MaxHealth[3], AffinityRate[6],
    // PhysicalDamagePercentage[13], PhysicalDamageResistancePercentage[14],
    // PhysicalSpecializationBonus[15], DamagePercentage[16],
    // Invincible[215], StaminaMax[240], Health[241], Stamina[322],
    // AttackAddition[442], AttackMultiplier[443], IsInvincible[533]
    private let slotAttack: UInt64 = 1
    private let slotMaxHealth: UInt64 = 3
    private let slotPhysDamagePct: UInt64 = 13
    private let slotDamagePct: UInt64 = 16
    private let slotInvincible: UInt64 = 215
    private let slotStaminaMax: UInt64 = 240
    private let slotHealth: UInt64 = 241
    private let slotStamina: UInt64 = 322
    private let slotIsInvincible: UInt64 = 533
    private let cheatMaxHealth: Float = 999999

    private let queue = DispatchQueue(label: "com.roooot.lara.cheat")
    private var timer: DispatchSourceTimer?
    private var keepAliveHeld = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleFlagOn = false
    private var invincibleOriginal: UInt8?
    private var invincibleAttrOriginal: Float?
    private var isInvincibleAttrOriginal: Float?
    private var maxHealthOriginal: Float?
    private var healthOriginal: Float?
    private var unlimitedStaminaEnabled = false
    private var damage2xEnabled = false
    private var teleportEnabled = false
    private var gBaseAttack: Float = 0
    private var gBaseSnapshotAttack: Float = 0
    private var gSnapshotAttackValid = false
    private var lastPawn: UInt64 = 0
    private var lastAttrSet: UInt64 = 0
    private var lastApplyError: String = ""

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
            setStatus("[Cheat] RESULT: GAGAL - Attach game dulu.")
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
                t.schedule(deadline: .now(), repeating: .milliseconds(100))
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

    // MARK: - Attribute helpers

    private func readAttrRC(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64) -> (Float?, Int32) {
        let (buf, rc) = modReadBulk(&target, attrSet + 0x1ed8 + slot * 4, 4)
        guard rc == 0, buf.count >= 4 else { return (nil, rc) }
        let v = readFloatLE(buf, 0)
        return (v.isFinite ? v : nil, rc)
    }

    private func readAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64) -> Float? {
        readAttrRC(&target, attrSet, slot).0
    }

    @discardableResult
    private func writeAttrRC(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) -> Int32 {
        var v = value
        return pr_write_buf(&target, attrSet + 0x1ed8 + slot * 4, &v, 4)
    }

    private func writeAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) {
        _ = writeAttrRC(&target, attrSet, slot, value)
    }

    // Combat snapshot: pawn+0x5F8 -> component, component+0x410 -> snapshot.
    // Snapshot base attributes live at snapshot+0x28 + slot*4 (slots 0..210),
    // copied from attrSet+0x1ED8. Damage formula reads this snapshot, not live attrSet.
    private func readSnapAttrRC(_ target: inout pa_target_t, _ snapshot: UInt64, _ slot: UInt64) -> (Float?, Int32) {
        let (buf, rc) = modReadBulk(&target, snapshot + 0x28 + slot * 4, 4)
        guard rc == 0, buf.count >= 4 else { return (nil, rc) }
        let v = readFloatLE(buf, 0)
        return (v.isFinite ? v : nil, rc)
    }

    private func readSnapAttr(_ target: inout pa_target_t, _ snapshot: UInt64, _ slot: UInt64) -> Float? {
        readSnapAttrRC(&target, snapshot, slot).0
    }

    @discardableResult
    private func writeSnapAttrRC(_ target: inout pa_target_t, _ snapshot: UInt64, _ slot: UInt64, _ value: Float) -> Int32 {
        var v = value
        return pr_write_buf(&target, snapshot + 0x28 + slot * 4, &v, 4)
    }

    private func writeSnapAttr(_ target: inout pa_target_t, _ snapshot: UInt64, _ slot: UInt64, _ value: Float) {
        _ = writeSnapAttrRC(&target, snapshot, slot, value)
    }

    private func logApplyErrorOnce(_ text: String) {
        guard text != lastApplyError else { return }
        lastApplyError = text
        setStatus("[Cheat] \(text)")
    }

    private func captureInvincibleOriginals(_ target: inout pa_target_t, pawn: UInt64, attrSet: UInt64) {
        var flag: UInt8 = 0
        _ = pr_read_buf(&target, pawn + 0x260, &flag, 1)
        invincibleOriginal = flag
        invincibleAttrOriginal = readAttr(&target, attrSet, slotInvincible)
        isInvincibleAttrOriginal = readAttr(&target, attrSet, slotIsInvincible)
        maxHealthOriginal = readAttr(&target, attrSet, slotMaxHealth)
        healthOriginal = readAttr(&target, attrSet, slotHealth)
    }

    private func captureDamageBase(_ target: inout pa_target_t, attrSet: UInt64, snapshot: UInt64) {
        guard let atk = readAttr(&target, attrSet, slotAttack), atk > 0 else {
            gBaseAttack = 0
            gBaseSnapshotAttack = 0
            gSnapshotAttackValid = false
            return
        }
        gBaseAttack = atk
        let tol = max(1.0, atk * 0.05)
        if snapshot != 0, let snapAtk = readSnapAttr(&target, snapshot, slotAttack) {
            let matchesBase = abs(snapAtk - atk) <= tol
            let matchesDoubled = abs(snapAtk - atk * 2.0) <= max(1.0, atk * 0.10)
            gBaseSnapshotAttack = matchesBase ? snapAtk : atk
            gSnapshotAttackValid = matchesBase || matchesDoubled
        } else {
            gBaseSnapshotAttack = atk
            gSnapshotAttackValid = false
        }
    }

    private func applyActiveCheats() {
        guard hasActiveCheat else { return }
        guard let attached = attachGame() else { return }
        var target = attached.0
        let base = attached.1
        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            logApplyErrorOnce("pawn belum ketemu saat reapply: \(resolved.error ?? "unknown")")
            return
        }
        let attrSet = resolveAttrSet(&target, pawn: pawn)
        guard attrSet != 0 else {
            logApplyErrorOnce("attrSet belum ketemu saat reapply pawn=\(hex(pawn))")
            return
        }
        lastApplyError = ""

        // Loading screen / pindah map bisa membuat pawn & attrSet baru.
        // Reacquire base value dari pawn baru sebelum menulis cheat lagi.
        let pawnChanged = (lastPawn != 0 && (lastPawn != pawn || lastAttrSet != attrSet))
        if pawnChanged {
            let oldPawn = lastPawn
            let oldAttrSet = lastAttrSet
            lastPawn = pawn
            lastAttrSet = attrSet
            if invincibleFlagOn {
                captureInvincibleOriginals(&target, pawn: pawn, attrSet: attrSet)
            }
            if damage2xEnabled {
                let snapshot = resolveSnapshot(&target, pawn: pawn)
                captureDamageBase(&target, attrSet: attrSet, snapshot: snapshot)
            }
            setStatus("[Cheat] reacquire setelah loading: pawn \(hex(oldPawn)) -> \(hex(pawn)), attrSet \(hex(oldAttrSet)) -> \(hex(attrSet)); cheat diaktifkan ulang")
        } else if lastPawn == 0 {
            lastPawn = pawn
            lastAttrSet = attrSet
        }

        if invincibleFlagOn {
            var one: UInt8 = 1
            _ = pr_write_buf(&target, pawn + 0x260, &one, 1)
            writeAttr(&target, attrSet, slotInvincible, 1)
            writeAttr(&target, attrSet, slotIsInvincible, 1)
            writeAttr(&target, attrSet, slotMaxHealth, cheatMaxHealth)
            writeAttr(&target, attrSet, slotHealth, cheatMaxHealth)
        }

        if unlimitedStaminaEnabled {
            writeAttr(&target, attrSet, slotStaminaMax, 9999)
            writeAttr(&target, attrSet, slotStamina, 9999)
        }

        if damage2xEnabled, gBaseAttack > 0 {
            writeAttr(&target, attrSet, slotAttack, gBaseAttack * 2.0)
            let snapshot = resolveSnapshot(&target, pawn: pawn)
            if snapshot != 0 {
                let tol = max(1.0, gBaseAttack * 0.05)
                if let snapAtk = readSnapAttr(&target, snapshot, slotAttack),
                   abs(snapAtk - gBaseAttack) <= tol || abs(snapAtk - gBaseAttack * 2.0) <= max(1.0, gBaseAttack * 0.10) {
                    if abs(snapAtk - gBaseAttack) <= tol { gBaseSnapshotAttack = snapAtk }
                    gSnapshotAttackValid = true
                    let baseSnap = gBaseSnapshotAttack > 0 ? gBaseSnapshotAttack : gBaseAttack
                    writeSnapAttr(&target, snapshot, slotAttack, baseSnap * 2.0)
                } else {
                    gSnapshotAttackValid = false
                }
            }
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

    private func fmt(_ value: Float?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.2f", value)
    }

    private func isPtr(_ v: UInt64) -> Bool {
        v >= 0x100000000 && v < 0x0000800000000000 && (v & 7) == 0
    }

    private func resolveAttrSet(_ target: inout pa_target_t, pawn: UInt64) -> UInt64 {
        resolveAttrSetInfo(&target, pawn: pawn).0
    }

    // Attribute set on device log: pawn+0xFA0 -> component -> +0xD8 = attrSet,
    // slots at attrSet + 0x1ED8 + slot*4. Fallback to pawn+0xD8.
    private func resolveAttrSetInfo(_ target: inout pa_target_t, pawn: UInt64) -> (UInt64, String) {
        let (comp, rc1) = modRead64(&target, pawn + 0xFA0)
        var detail = "pawn+0xFA0=\(hex(comp)) rc=\(rc1)"
        if rc1 == 0, isPtr(comp) {
            let (a, rc2) = modRead64(&target, comp + 0xD8)
            detail += " -> comp+0xD8=\(hex(a)) rc=\(rc2)"
            if rc2 == 0, isPtr(a) { return (a, detail) }
        }
        let (a, rc3) = modRead64(&target, pawn + 0xD8)
        detail += " | fallback pawn+0xD8=\(hex(a)) rc=\(rc3)"
        if rc3 == 0, isPtr(a) { return (a, detail) }
        return (0, detail)
    }

    private func resolveSnapshot(_ target: inout pa_target_t, pawn: UInt64) -> UInt64 {
        resolveSnapshotInfo(&target, pawn: pawn).0
    }

    private func resolveSnapshotInfo(_ target: inout pa_target_t, pawn: UInt64) -> (UInt64, String) {
        let (comp, rc1) = modRead64(&target, pawn + 0x5F8)
        var detail = "pawn+0x5F8=\(hex(comp)) rc=\(rc1)"
        if rc1 == 0, isPtr(comp) {
            let (snap, rc2) = modRead64(&target, comp + 0x410)
            detail += " -> comp+0x410=\(hex(snap)) rc=\(rc2)"
            if rc2 == 0, isPtr(snap) { return (snap, detail) }
        }
        return (0, detail)
    }

    // MARK: - Attach

    private func attachGame() -> (pa_target_t, UInt64)? {
        var target = pa_target_t()
        let rcAttach = pa_attach_by_pid(targetPid, &target)
        guard rcAttach == 0 else {
            setStatus("[Cheat] Attach game gagal rc=\(rcAttach)")
            return nil
        }
        guard target.proc == expectedProc else {
            setStatus("[Cheat] PID/proc game berubah; attach ulang di lara")
            return nil
        }
        var base: UInt64 = 0
        var size: UInt64 = 0
        let rcFind = gameImageName.withCString { cname in
            pr_find_image_base(&target, cname, &base, &size)
        }
        guard rcFind == 0, base != 0 else {
            setStatus("[Cheat] Image \(gameImageName) tidak ditemukan rc=\(rcFind)")
            return nil
        }
        return (target, base)
    }

    private func attachGameDetailed() -> (target: pa_target_t, base: UInt64, size: UInt64, step: String, error: String?) {
        var target = pa_target_t()
        let rcAttach = pa_attach_by_pid(targetPid, &target)
        guard rcAttach == 0 else {
            return (target, 0, 0, "pa_attach_by_pid(pid=\(targetPid)) rc=\(rcAttach)", "attach gagal rc=\(rcAttach)")
        }
        guard target.proc == expectedProc else {
            return (target, 0, 0, "proc berubah target.proc=\(hex(target.proc)) expected=\(hex(expectedProc))", "PID/proc game berubah; attach ulang di lara")
        }
        var base: UInt64 = 0
        var size: UInt64 = 0
        let rcFind = gameImageName.withCString { cname in
            pr_find_image_base(&target, cname, &base, &size)
        }
        let step = "attach pid=\(targetPid) rc=0 proc=\(hex(target.proc)) image=\(gameImageName) base=\(hex(base)) size=\(hex(size)) find_rc=\(rcFind)"
        guard rcFind == 0, base != 0 else {
            return (target, 0, 0, step, "image \(gameImageName) tidak ditemukan rc=\(rcFind)")
        }
        return (target, base, size, step, nil)
    }

    // MARK: - Toggles

    private func toggleInvincible() {
        var lines: [String] = []
        let turningOn = !invincibleFlagOn
        lines.append("[Invincible \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) pawn=\(hex(pawn))")

        let attr = resolveAttrSetInfo(&target, pawn: pawn)
        let attrSet = attr.0
        lines.append("step3 attrSet \(attr.1)")
        guard attrSet != 0 else {
            lines.append("RESULT: GAGAL - attrSet tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }

        let addr = pawn + 0x260
        var current: UInt8 = 0
        let rcRead = pr_read_buf(&target, addr, &current, 1)
        lines.append("step4 baca Pawn+0x260=\(current) rc=\(rcRead)")

        if turningOn {
            let invOld = readAttr(&target, attrSet, slotInvincible)
            let isInvOld = readAttr(&target, attrSet, slotIsInvincible)
            let maxH = readAttr(&target, attrSet, slotMaxHealth)
            let curH = readAttr(&target, attrSet, slotHealth)
            lines.append("step5 nilai awal Invincible[215]=\(fmt(invOld)) IsInvincible[533]=\(fmt(isInvOld)) MaxHealth[3]=\(fmt(maxH)) Health[241]=\(fmt(curH))")

            let snapInfo = resolveSnapshotInfo(&target, pawn: pawn)
            let snapshot = snapInfo.0
            lines.append("step5b snapshot \(snapInfo.1)")

            var one: UInt8 = 1
            let rcFlag = pr_write_buf(&target, addr, &one, 1)
            var flagBack: UInt8 = 0
            _ = pr_read_buf(&target, addr, &flagBack, 1)
            let rcInv = writeAttrRC(&target, attrSet, slotInvincible, 1)
            let backInv = readAttr(&target, attrSet, slotInvincible)
            let rcIs = writeAttrRC(&target, attrSet, slotIsInvincible, 1)
            let backIs = readAttr(&target, attrSet, slotIsInvincible)
            let rcMax = writeAttrRC(&target, attrSet, slotMaxHealth, cheatMaxHealth)
            let backMax = readAttr(&target, attrSet, slotMaxHealth)
            let rcHealth = writeAttrRC(&target, attrSet, slotHealth, cheatMaxHealth)
            let backHealth = readAttr(&target, attrSet, slotHealth)
            var snapOk = true
            if snapshot != 0 {
                let snapMax = readSnapAttr(&target, snapshot, slotMaxHealth)
                lines.append("step9 snapshot MaxHealth[3] sebelum=\(fmt(snapMax)) (tidak ditulis; cukup attrSet)")
            } else {
                lines.append("step9 snapshot TIDAK ketemu; MaxHealth hanya ditulis di attrSet")
            }
            lines.append("step6 tulis Pawn+0x260=1 rc=\(rcFlag) readback=\(flagBack)")
            lines.append("step7 tulis Invincible[215]=1 rc=\(rcInv) readback=\(fmt(backInv)); IsInvincible[533]=1 rc=\(rcIs) readback=\(fmt(backIs))")
            lines.append("step8 tulis MaxHealth[3]=\(fmt(cheatMaxHealth)) rc=\(rcMax) readback=\(fmt(backMax)); Health[241]=\(fmt(cheatMaxHealth)) rc=\(rcHealth) readback=\(fmt(backHealth))")

            invincibleOriginal = current
            invincibleAttrOriginal = invOld
            isInvincibleAttrOriginal = isInvOld
            maxHealthOriginal = maxH
            healthOriginal = curH
            invincibleFlagOn = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let ok = rcFlag == 0 && flagBack == 1 && rcInv == 0 && rcIs == 0 && (backInv ?? 0) > 0 && (backIs ?? 0) > 0 && rcMax == 0 && rcHealth == 0 && (backMax ?? 0) > cheatMaxHealth * 0.9 && (backHealth ?? 0) > cheatMaxHealth * 0.9 && snapOk
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Invincible ON (Pawn+0x260=1, Invincible[215]/IsInvincible[533]=1, MaxHealth[3]/Health[241]=999999)")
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
            let rcFlag = pr_write_buf(&target, addr, &restore, 1)
            var flagBack: UInt8 = 0
            _ = pr_read_buf(&target, addr, &flagBack, 1)
            let backInv = readAttr(&target, attrSet, slotInvincible)
            let backIs = readAttr(&target, attrSet, slotIsInvincible)
            let restoreMax = (maxHealthOriginal ?? 100) > 0 ? (maxHealthOriginal ?? 100) : 100
            let restoreHealth = min(max(healthOriginal ?? restoreMax, 0), restoreMax)
            let rcMax = writeAttrRC(&target, attrSet, slotMaxHealth, restoreMax)
            let backMax = readAttr(&target, attrSet, slotMaxHealth)
            let rcHealth = writeAttrRC(&target, attrSet, slotHealth, restoreHealth)
            let backHealth = readAttr(&target, attrSet, slotHealth)
            lines.append("step5 restore Pawn+0x260=\(restore) rc=\(rcFlag) readback=\(flagBack)")
            lines.append("step6 restore Invincible[215]=\(fmt(backInv)) IsInvincible[533]=\(fmt(backIs))")
            lines.append("step7 restore MaxHealth[3]=\(fmt(restoreMax)) rc=\(rcMax) readback=\(fmt(backMax)); Health[241]=\(fmt(restoreHealth)) rc=\(rcHealth) readback=\(fmt(backHealth))")
            invincibleFlagOn = false
            let ok = rcFlag == 0 && flagBack == restore && rcMax == 0 && rcHealth == 0
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Invincible OFF")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleUnlimitedStamina() {
        var lines: [String] = []
        let turningOn = !unlimitedStaminaEnabled
        lines.append("[Stamina MAX \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) pawn=\(hex(pawn))")

        let attr = resolveAttrSetInfo(&target, pawn: pawn)
        let attrSet = attr.0
        lines.append("step3 attrSet \(attr.1)")
        guard attrSet != 0 else {
            lines.append("RESULT: GAGAL - attrSet tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }

        let cur = readAttr(&target, attrSet, slotStamina)
        let maxV = readAttr(&target, attrSet, slotStaminaMax)
        lines.append("step4 baca awal Stamina[322]=\(fmt(cur)) StaminaMax[240]=\(fmt(maxV))")

        if turningOn {
            let rcMax = writeAttrRC(&target, attrSet, slotStaminaMax, 9999)
            let backMax = readAttr(&target, attrSet, slotStaminaMax)
            let rcSta = writeAttrRC(&target, attrSet, slotStamina, 9999)
            let backSta = readAttr(&target, attrSet, slotStamina)
            lines.append("step5 tulis StaminaMax[240]=9999 rc=\(rcMax) readback=\(fmt(backMax))")
            lines.append("step6 tulis Stamina[322]=9999 rc=\(rcSta) readback=\(fmt(backSta))")
            unlimitedStaminaEnabled = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let ok = rcMax == 0 && rcSta == 0 && (backMax ?? 0) > 9000 && (backSta ?? 0) > 9000
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Stamina MAX ON (Stamina[322]=StaminaMax[240]=9999)")
        } else {
            unlimitedStaminaEnabled = false
            lines.append("step5 timer 100ms dihentikan; Stamina kembali dikelola game")
            lines.append("RESULT: BERHASIL - Stamina MAX OFF")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleDamage2x() {
        var lines: [String] = []
        let turningOn = !damage2xEnabled
        lines.append("[Damage 2x \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) pawn=\(hex(pawn))")

        let attr = resolveAttrSetInfo(&target, pawn: pawn)
        let attrSet = attr.0
        lines.append("step3 attrSet \(attr.1)")
        guard attrSet != 0 else {
            lines.append("RESULT: GAGAL - attrSet tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }

        let snapInfo = resolveSnapshotInfo(&target, pawn: pawn)
        let snapshot = snapInfo.0
        lines.append("step4 snapshot \(snapInfo.1)")

        let atk = readAttr(&target, attrSet, slotAttack)
        let snapAtk = snapshot != 0 ? readSnapAttr(&target, snapshot, slotAttack) : nil
        let dmgPct = readAttr(&target, attrSet, slotDamagePct)
        let snapDmgPct = snapshot != 0 ? readSnapAttr(&target, snapshot, slotDamagePct) : nil
        let physPct = readAttr(&target, attrSet, slotPhysDamagePct)
        let snapPhysPct = snapshot != 0 ? readSnapAttr(&target, snapshot, slotPhysDamagePct) : nil
        lines.append("step5 baca Attack[1] attrSet=\(fmt(atk)) snapshot=\(fmt(snapAtk)); DamagePercentage[16] attrSet=\(fmt(dmgPct)) snapshot=\(fmt(snapDmgPct)); PhysicalDamagePercentage[13] attrSet=\(fmt(physPct)) snapshot=\(fmt(snapPhysPct))")

        if turningOn {
            guard let atk, atk > 0 else {
                lines.append("RESULT: GAGAL - Attack[1] tidak terbaca / <= 0")
                setStatus(lines.joined(separator: "\n"))
                return
            }
            gBaseAttack = atk
            gBaseSnapshotAttack = (snapAtk ?? 0) > 0 ? (snapAtk ?? atk) : atk
            let snapMatches = snapAtk != nil && abs((snapAtk ?? 0) - atk) <= max(1.0, atk * 0.05)
            gSnapshotAttackValid = snapshot != 0 && snapMatches

            let rcAttr = writeAttrRC(&target, attrSet, slotAttack, atk * 2.0)
            let backAttr = readAttr(&target, attrSet, slotAttack)
            lines.append("step6 tulis attrSet Attack[1]=\(fmt(atk * 2.0)) rc=\(rcAttr) readback=\(fmt(backAttr))")

            var snapOk = false
            if snapshot != 0 && snapMatches {
                let baseSnap = gBaseSnapshotAttack
                let rcSnap = writeSnapAttrRC(&target, snapshot, slotAttack, baseSnap * 2.0)
                let backSnap = readSnapAttr(&target, snapshot, slotAttack)
                lines.append("step7 tulis snapshot Attack[1]=\(fmt(baseSnap * 2.0)) rc=\(rcSnap) readback=\(fmt(backSnap))")
                snapOk = rcSnap == 0 && (backSnap ?? 0) > baseSnap * 1.5
            } else if snapshot != 0 {
                lines.append("step7 snapshot Attack[1]=\(fmt(snapAtk)) beda dgn attrSet Attack[1]=\(fmt(atk)); snapshot tidak ditulis biar aman")
            } else {
                lines.append("step7 snapshot TIDAK ketemu; damage formula kemungkinan tetap baca snapshot lama")
            }

            damage2xEnabled = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let attrOk = rcAttr == 0 && (backAttr ?? 0) > atk * 1.5
            let ok = attrOk && snapOk
            lines.append("step8 timer 100ms akan reassert attrSet Attack[1] + snapshot Attack[1]")
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Damage 2x ON (Attack[1] \(fmt(atk)) -> \(fmt(atk * 2.0)), snapshot \(fmt(snapAtk)) -> \(fmt(snapshot != 0 ? gBaseSnapshotAttack * 2.0 : nil)))")
        } else {
            let baseAtk = gBaseAttack > 0 ? gBaseAttack : (atk ?? 0)
            let baseSnap = gBaseSnapshotAttack > 0 ? gBaseSnapshotAttack : baseAtk
            let rcAttr = writeAttrRC(&target, attrSet, slotAttack, baseAtk)
            let backAttr = readAttr(&target, attrSet, slotAttack)
            lines.append("step6 restore attrSet Attack[1]=\(fmt(baseAtk)) rc=\(rcAttr) readback=\(fmt(backAttr))")

            var snapOk = true
            if snapshot != 0 {
                let rcSnap = writeSnapAttrRC(&target, snapshot, slotAttack, baseSnap)
                let backSnap = readSnapAttr(&target, snapshot, slotAttack)
                lines.append("step7 restore snapshot Attack[1]=\(fmt(baseSnap)) rc=\(rcSnap) readback=\(fmt(backSnap))")
                snapOk = rcSnap == 0
            } else {
                lines.append("step7 snapshot TIDAK ketemu; restore attrSet saja")
            }
            damage2xEnabled = false
            gSnapshotAttackValid = false
            let ok = rcAttr == 0 && snapOk
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Damage 2x OFF")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleTeleport() {
        var lines: [String] = []
        let turningOn = !teleportEnabled
        lines.append("[Teleport ke Marker \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = modResolvePawn(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) pawn=\(hex(pawn))")
        lines.append("step3 offset posisi player & marker masih pending (belum ditulis)")
        teleportEnabled = turningOn
        lines.append("RESULT: PENDING - Teleport \(turningOn ? "ON" : "OFF") (offset marker belum resolve)")
        setStatus(lines.joined(separator: "\n"))
    }
}

extension Notification.Name {
    static let cheatLog = Notification.Name("lara.cheat.log")
}
