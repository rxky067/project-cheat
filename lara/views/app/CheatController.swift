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
    @Published var unlimitedEnergyOn = false
    @Published var damage2xOn = false
    @Published var damageMultiplier = 2
    @Published var teleportOn = false

    static let damageMultiplierOptions = [2, 4, 6, 8, 10, 100, 1000, 10000, 100000, 1000000, 5000000]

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
    private let slotRedHealth: UInt64 = 242
    private let slotStamina: UInt64 = 322
    private let slotCurHealth: UInt64 = 472
    private let slotCurStamina: UInt64 = 477
    private let slotMaxStamina: UInt64 = 541
    private let slotAttackAddition: UInt64 = 442
    private let slotAttackMultiplier: UInt64 = 443
    private let slotIsInvincible: UInt64 = 533
    private let slotHealthRegen: UInt64 = 212
    private let slotRedHealthRestore: UInt64 = 214
    private let slotStaminaRegen: UInt64 = 236
    private let slotStaminaConsumption: UInt64 = 239
    private let slotStaminaForReplication: UInt64 = 324
    private let slotCurFlyStamina: UInt64 = 471
    private let slotMaxFlyStamina: UInt64 = 536
    private let energyRechargeSlots: [UInt64] = [243, 244, 648, 382]
    // Pasangan current/max energy di attrSet utama. Toggle Energy akan
    // menyamakan current ke max tiap 16ms tanpa mengubah max-nya.
    // Nama slot dari enum EArashiAttribute (index = urutan enum):
    // BowExtraEnergy[373]/MaxBowExtraEnergy[374] dipakai bow,
    // BowEnergy[265] tetap diisi MaxBowExtraEnergy[374] sebagai fallback.
    private let energyPairs: [(name: String, cur: UInt64, max: UInt64)] = [
        ("CommonCombatEnergy", 370, 371),
        ("UltimateAbilityEnergy", 381, 383),
        ("CombineSkillEnerge", 249, 250),
        ("RSEnergy", 330, 331),
        ("RSSSEnergy", 332, 333),
        ("PamelaEnergy", 339, 340),
        ("JetGliderEnergy", 361, 362),
        ("GreatSwordEnergy", 363, 364),
        ("BowEnergy", 265, 374),
        ("BowExtraEnergy", 373, 374),
        ("PhialEnergy", 377, 376)
    ]
    private let extraDamageAttrSlots: [UInt64] = [13, 16, 442, 443]
    // Element Damage Up: tiap grup berisi [base element, element %, specialization, result %].
    // Water[108/421/111/112], Fire[124/422/127/128], Ice[141/423/144/145],
    // Thunder[159/424/162/165], Dragon[177/425/180/181].
    // Cuma grup yang punya nilai nonzero yang di-scale (elemen aktif).
    private let elementDamageGroups: [(name: String, slots: [UInt64])] = [
        ("Water", [108, 421, 111, 112]),
        ("Fire", [124, 422, 127, 128]),
        ("Ice", [141, 423, 144, 145]),
        ("Thunder", [159, 424, 162, 165]),
        ("Dragon", [177, 425, 180, 181])
    ]
    private let elementBaseSlots: Set<UInt64> = [108, 124, 141, 159, 177]
    private let elementPctSlots: Set<UInt64> = [421, 422, 423, 424, 425]
    private let elementSpecSlots: Set<UInt64> = [111, 127, 144, 162, 180]
    private let elementResultPctSlots: Set<UInt64> = [112, 128, 145, 165, 181]
    // Faktor shared tambahan di factor array attrSet+0x3F0:
    // F40 PhysicalDamagePercentage, F43 DamagePercentage;
    // elemen: [base, %, bonus, spec, result%].
    private let physicalExtraFactorIndices: [UInt64] = [40, 43]
    private let elementFactorGroups: [(name: String, slots: [UInt64])] = [
        ("Water", [147, 148, 149, 152, 153]),
        ("Fire", [167, 168, 169, 172, 173]),
        ("Ice", [188, 189, 190, 193, 194]),
        ("Thunder", [210, 211, 212, 215, 216]),
        ("Dragon", [232, 233, 234, 237, 238])
    ]
    private var allExtraDamageAttrSlots: [UInt64] {
        extraDamageAttrSlots + elementDamageGroups.flatMap { $0.slots }
    }
    // Faktor pengali extra attr dibatasi 100x; effective attack utama dibagi
    // budget ini supaya gabungan primary + extra attr tetap <= maxDamageValue.
    private let maxExtraDamageFactor: Float = 100
    // Mode Free Hunt saja: tetap tanpa scan attrSet kedua (penyebab restart
    // codever=97/98). Factor array + Attack[1] + snapshot jalur utama; element
    // damage hanya di-scale di attrSet utama (tanpa layer/secondary scan).
    private let freeHuntOnlyMode = true
    // Effective attack dibatasi 1 miliar supaya setelah dikali multiplier
    // skill game, final damage tetap di bawah 2 miliar dan tidak overflow
    // (x5.000.000 yang mentok 2 miliar bikin damage harder hunt tidak keluar).
    private let maxDamageValue: Float = 1_000_000_000

    // ArashiAttributeComponent factor array at attrSet+0x3F0.
    // EArashiAttributeFactor: 1..4 = AttackCharacter/Weapon/Armor/ArtifactBasis,
    // 5 = AttackBonus. Combat damage snapshot copies these factors, not attrSet Attack[1].
    private let factorArrayOffset: UInt64 = 0x3F0
    private let attackFactorIndices: [UInt64] = [1, 2, 3, 4, 5]
    private let attackPctFactorIndices: [UInt64] = [6, 7, 8, 9, 10]

    private let queue = DispatchQueue(label: "com.roooot.lara.cheat")
    private let pauseLock = NSLock()
    private var pausedForBackground = false
    private var targetResetInProgress = false
    private var timer: DispatchSourceTimer?
    private var keepAliveHeld = false
    private var sessionKeepAlive = false
    private var targetPid: Int32 = 0
    private var expectedProc: UInt64 = 0
    private var invincibleFlagOn = false
    private var invincibleOriginal: UInt8?
    private var invincibleAttrOriginal: Float?
    private var isInvincibleAttrOriginal: Float?
    private var maxHealthOriginal: Float?
    private var healthOriginal: Float?
    private var unlimitedStaminaEnabled = false
    private var unlimitedEnergyEnabled = false
    private var damage2xEnabled = false
    private var gDamageMultiplier = 2
    private var teleportEnabled = false
    private var gBaseAttack: Float = 0
    private var gBaseAttackFactors: [Float] = []
    private var gBaseAttackFactorsRaw: [Float] = []
    private var gBaseAttackFactorsFallback = false
    private var gBaseAttackPctFactors: [Float] = []
    private var gBaseAttackFactorAttrSet: UInt64 = 0
    private var gBaseDamageExtraAttrs: [UInt64: Float] = [:]
    private var gBaseDamageExtraAttrSet: UInt64 = 0
    private var gBaseExtraFactors: [UInt64: Float] = [:]
    private var gBaseExtraFactorAttrSet: UInt64 = 0
    private var gDamageExtraApplied = false
    private var healthRegenOriginal: Float?
    private var redHealthRestoreOriginal: Float?
    private var healthOrigAttrSet: UInt64 = 0
    private var staminaConsumptionOriginal: Float?
    private var staminaRegenOriginal: Float?
    private var staminaOrigAttrSet: UInt64 = 0
    private var energyRechargeOriginals: [UInt64: Float] = [:]
    private var energyOrigAttrSet: UInt64 = 0
    private var gExtraFactorBudget: Float = 1
    private var gDamageAttrScanAttrSet: UInt64 = 0
    private var gDamageAttrScanNs: UInt64 = 0
    private var gDamageAttrScanDetail = ""

    private struct SecondaryAttrBase {
        let tag: String
        let baseAttack: Float
        let rawFactors: [Float]
        let extras: [UInt64: Float]
    }
    private var gSecondaryAttrBases: [UInt64: SecondaryAttrBase] = [:]
    private var gAppliedDamageScale: Float = 1
    private var gAttackComp: UInt64 = 0
    private var gDamageParam: UInt64 = 0
    private var gDamageParamPawnOffset: UInt64 = 0
    private var gDamageParamFieldOffset: UInt64 = 0
    private var lastDamageScanNs: UInt64 = 0
    private var gImageBase: UInt64 = 0
    private var gImageSize: UInt64 = 0
    private var gBaseSnapshotAttack: Float = 0
    private var gSnapshotAttackValid = false
    private var lastPawn: UInt64 = 0
    private var lastAttrSet: UInt64 = 0
    private var lastController: UInt64 = 0
    private var lastGameInstance: UInt64 = 0
    private var pendingPawn: UInt64 = 0
    private var pendingAttrSet: UInt64 = 0
    private var pendingSinceNs: UInt64 = 0
    private var lastAttrScanNs: UInt64 = 0
    private var lastApplyError: String = ""
    private var lastCombatDiagKey: String = ""
    private var lastCombatDiagNs: UInt64 = 0
    // Cache biar tick 16ms tidak hammer kernel R/W (tiap pr_read_buf = map page remote).
    private var cachedTarget = pa_target_t()
    private var cachedBase: UInt64 = 0
    private var cachedTargetAtNs: UInt64 = 0
    private var cachedTargetValid = false
    private var cachedPawn: UInt64 = 0
    private var cachedAttrSet: UInt64 = 0
    private var cachedResolveAtNs: UInt64 = 0
    private var cachedResolveValid = false
    private var attrCacheSet: UInt64 = 0
    private var attrCacheBuf: [UInt8] = []
    private var factorCacheSet: UInt64 = 0
    private var factorCacheBuf: [UInt8] = []
    private var lastNoParamTryNs: UInt64 = 0
    private var lastNoParamDetail = ""

    private let gameImageName = "MHMobile-IOS-Shipping"

    deinit {
        timer?.cancel()
    }

    var hasActiveCheat: Bool {
        invincibleFlagOn || unlimitedStaminaEnabled || unlimitedEnergyEnabled || damage2xEnabled || teleportEnabled
    }

    // Checked by laramgr.suspendForBackground on the main thread.
    // Sekali sesi cheat dipakai, tetap pegang RemoteCall selama foreground.
    // Saat background: kalau ada toggle ON carrier tetap hidup (keepCarrierAliveInBackground);
    // kalau tidak ada toggle ON carrier di-suspend biar app-switcher kill aman.
    var keepRemoteAliveForCheats: Bool {
        sessionKeepAlive || hasActiveCheat
    }

    // Kalau ada cheat ON, jangan suspend socket carrier / pause timer saat lara
    // background. Audio keepalive bikin app tetap jalan, jadi timer 16ms bisa
    // reacquire pawn/attrSet baru saat loading tanpa harus balik ke lara.
    var keepCarrierAliveInBackground: Bool {
        hasActiveCheat
    }

    var cachedGameInstance: UInt64 { lastGameInstance }

    // Pause timer cheat selama app background / carrier sedang di-suspend.
    // Saat pause, tunggu callback timer yang sedang jalan selesai dulu supaya
    // carrier tidak ditutup di tengah read/write.
    func setBackgroundPaused(_ paused: Bool) {
        pauseLock.lock()
        pausedForBackground = paused
        pauseLock.unlock()
        if paused { queue.sync {} }
    }

    private func readFloatLE(_ buf: [UInt8], _ off: Int) -> Float {
        guard buf.count >= off + 4 else { return 0 }
        let bits = UInt32(buf[off])
            | (UInt32(buf[off + 1]) << 8)
            | (UInt32(buf[off + 2]) << 16)
            | (UInt32(buf[off + 3]) << 24)
        return Float(bitPattern: bits)
    }

    private func readU64LE(_ buf: [UInt8], _ off: Int) -> UInt64 {
        guard buf.count >= off + 8 else { return 0 }
        var v: UInt64 = 0
        for j in 0..<8 { v |= UInt64(buf[off + j]) << UInt64(8 * j) }
        return v
    }

    private func readDoubleLE(_ buf: [UInt8], _ off: Int) -> Double {
        guard buf.count >= off + 8 else { return 0 }
        return Double(bitPattern: readU64LE(buf, off))
    }

    private func readDouble(_ target: inout pa_target_t, _ addr: UInt64) -> Double? {
        let (buf, rc) = modReadBulk(&target, addr, 8)
        guard rc == 0, buf.count >= 8 else { return nil }
        let v = readDoubleLE(buf, 0)
        return v.isFinite ? v : nil
    }

    private func readFloat(_ target: inout pa_target_t, _ addr: UInt64) -> Float? {
        let (buf, rc) = modReadBulk(&target, addr, 4)
        guard rc == 0, buf.count >= 4 else { return nil }
        let v = readFloatLE(buf, 0)
        return v.isFinite ? v : nil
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
            defer { ds_park_carrier() }
            switch command {
            case 1: self.toggleInvincible()
            case 4: self.toggleUnlimitedStamina()
            case 5: self.toggleDamage2x()
            case 6: self.toggleTeleport()
            case 7: self.toggleUnlimitedEnergy()
            default: break
            }
            DispatchQueue.main.async {
                self.invincibleOn = self.invincibleFlagOn
                self.unlimitedStaminaOn = self.unlimitedStaminaEnabled
                self.unlimitedEnergyOn = self.unlimitedEnergyEnabled
                self.damage2xOn = self.damage2xEnabled
                self.damageMultiplier = self.gDamageMultiplier
                self.teleportOn = self.teleportEnabled
                self.syncRuntime()
            }
        }
    }

    func setDamageMultiplier(_ value: Int, pid: Int32, expectedProc: UInt64) {
        guard Self.damageMultiplierOptions.contains(value) else { return }
        guard pid > 0, expectedProc != 0 else {
            setStatus("[Cheat] RESULT: GAGAL - Attach game dulu.")
            return
        }
        self.targetPid = pid
        self.expectedProc = expectedProc
        ensureKeepAlive()
        queue.async { [weak self] in
            guard let self else { return }
            defer { ds_park_carrier() }
            let oldMultiplier = self.gDamageMultiplier
            self.gDamageMultiplier = value
            DispatchQueue.main.async {
                self.damageMultiplier = value
            }
            if self.damage2xEnabled {
                self.applyDamageMultiplierChange(from: oldMultiplier, to: value)
            } else {
                self.setStatus("[Damage x\(value)] dipilih (toggle OFF; aktifkan toggle untuk pakai x\(value))")
            }
        }
    }

    // Dipanggil ModMenuView saat attach/target berubah. Kalau ini proses game
    // baru (restart), jangan bawa toggle/cache lama: timer lama bisa nulis ke
    // pid yang sudah mati atau ke proses baru dengan base pointer basi.
    func syncTarget(pid: Int32, expectedProc: UInt64) {
        guard pid > 0, expectedProc != 0 else { return }
        let changed = self.expectedProc != 0 && (self.expectedProc != expectedProc || self.targetPid != pid)
        if !changed {
            self.targetPid = pid
            self.expectedProc = expectedProc
            return
        }
        let oldPid = self.targetPid
        let oldProc = self.expectedProc
        pauseLock.lock()
        targetResetInProgress = true
        pauseLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.resetStateForTargetChange()
            self.targetPid = pid
            self.expectedProc = expectedProc
            self.setStatus("[Cheat] target game berubah pid=\(oldPid) proc=\(self.hex(oldProc)) -> pid=\(pid) proc=\(self.hex(expectedProc)); reset semua toggle/cache")
            self.pauseLock.lock()
            self.targetResetInProgress = false
            self.pauseLock.unlock()
            DispatchQueue.main.async {
                self.invincibleOn = false
                self.unlimitedStaminaOn = false
                self.unlimitedEnergyOn = false
                self.damage2xOn = false
                self.teleportOn = false
                self.syncRuntime()
            }
        }
    }

    private func resetStateForTargetChange() {
        invincibleFlagOn = false
        unlimitedStaminaEnabled = false
        unlimitedEnergyEnabled = false
        damage2xEnabled = false
        teleportEnabled = false
        invincibleOriginal = nil
        invincibleAttrOriginal = nil
        isInvincibleAttrOriginal = nil
        maxHealthOriginal = nil
        healthOriginal = nil
        gBaseAttack = 0
        gBaseAttackFactors = []
        gBaseAttackFactorsRaw = []
        gBaseAttackFactorsFallback = false
        gBaseAttackPctFactors = []
        gBaseAttackFactorAttrSet = 0
        gBaseDamageExtraAttrs = [:]
        gBaseDamageExtraAttrSet = 0
        gBaseExtraFactors = [:]
        gBaseExtraFactorAttrSet = 0
        gDamageExtraApplied = false
        healthRegenOriginal = nil
        redHealthRestoreOriginal = nil
        healthOrigAttrSet = 0
        staminaConsumptionOriginal = nil
        staminaRegenOriginal = nil
        staminaOrigAttrSet = 0
        energyRechargeOriginals = [:]
        energyOrigAttrSet = 0
        gExtraFactorBudget = 1
        gDamageAttrScanAttrSet = 0
        gDamageAttrScanNs = 0
        gDamageAttrScanDetail = ""
        gSecondaryAttrBases = [:]
        gAppliedDamageScale = 1
        gAttackComp = 0
        gDamageParam = 0
        gDamageParamPawnOffset = 0
        gDamageParamFieldOffset = 0
        lastDamageScanNs = 0
        gImageBase = 0
        gImageSize = 0
        gBaseSnapshotAttack = 0
        gSnapshotAttackValid = false
        lastPawn = 0
        lastAttrSet = 0
        lastController = 0
        lastGameInstance = 0
        pendingPawn = 0
        pendingAttrSet = 0
        pendingSinceNs = 0
        lastAttrScanNs = 0
        lastApplyError = ""
        lastCombatDiagKey = ""
        lastCombatDiagNs = 0
        cachedTarget = pa_target_t()
        cachedBase = 0
        cachedTargetAtNs = 0
        cachedTargetValid = false
        cachedPawn = 0
        cachedAttrSet = 0
        cachedResolveAtNs = 0
        cachedResolveValid = false
        attrCacheSet = 0
        attrCacheBuf = []
        factorCacheSet = 0
        factorCacheBuf = []
        lastNoParamTryNs = 0
        lastNoParamDetail = ""
    }

    private func ensureKeepAlive() {
        sessionKeepAlive = true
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
                t.schedule(deadline: .now(), repeating: .milliseconds(16))
                t.setEventHandler { [weak self] in
                    self?.applyActiveCheats()
                }
                t.resume()
                timer = t
            }
        } else {
            timer?.cancel()
            timer = nil
            // Tunggu callback timer yang mungkin masih jalan sebelum carrier boleh disentuh.
            queue.sync {}
            // Jangan matikan audio keepalive / carrier saat OFF; biarkan sesi tetap hidup.
            // Tapi park queue-nya supaya aman kalau lara di-force-quit di foreground.
            queue.async { ds_park_carrier() }
        }
    }

    // MARK: - Attribute helpers

    private func loadAttrCaches(_ target: inout pa_target_t, attrSet: UInt64) {
        attrCacheSet = 0
        factorCacheSet = 0
        let (abuf, arc) = modReadBulk(&target, attrSet + 0x1ed8, 0xA40)
        if arc == 0, abuf.count == 0xA40 {
            attrCacheBuf = abuf
            attrCacheSet = attrSet
        }
        let (fbuf, frc) = modReadBulk(&target, attrSet + factorArrayOffset, 0x550)
        if frc == 0, fbuf.count == 0x550 {
            factorCacheBuf = fbuf
            factorCacheSet = attrSet
        }
    }

    private func readAttrRC(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64) -> (Float?, Int32) {
        let off = Int(slot * 4)
        if attrCacheSet == attrSet, off + 4 <= attrCacheBuf.count {
            let v = readFloatLE(attrCacheBuf, off)
            return (v.isFinite ? v : nil, 0)
        }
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
        let rc = pr_write_buf(&target, attrSet + 0x1ed8 + slot * 4, &v, 4)
        if rc == 0, attrCacheSet == attrSet {
            let off = Int(slot * 4)
            if off + 4 <= attrCacheBuf.count {
                let bits = value.bitPattern
                attrCacheBuf[off] = UInt8(bits & 0xff)
                attrCacheBuf[off + 1] = UInt8((bits >> 8) & 0xff)
                attrCacheBuf[off + 2] = UInt8((bits >> 16) & 0xff)
                attrCacheBuf[off + 3] = UInt8((bits >> 24) & 0xff)
            }
        }
        return rc
    }

    private func writeAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) {
        _ = writeAttrRC(&target, attrSet, slot, value)
    }

    // Timer 16ms tidak perlu hammer write kalau nilainya sudah benar.
    // Selain hemat, ini mengecilkan jendela korupsi kalau objek transisi
    // sedang dibongkar game saat loading/pindah mode.
    private func writeAttrIfNeeded(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) -> Int32 {
        if let cur = readAttr(&target, attrSet, slot) {
            let tol = max(0.01, abs(value) * 0.005)
            if abs(cur - value) <= tol { return 0 }
        }
        return writeAttrRC(&target, attrSet, slot, value)
    }

    // Untuk Health/Stamina/Energy yang di-pin: toleransi ketat supaya bar
    // tidak sempat turun 0.5% (di MaxHealth 100 itu bisa terlihat 99.5).
    private func writePinnedAttr(_ target: inout pa_target_t, _ attrSet: UInt64, _ slot: UInt64, _ value: Float) -> Int32 {
        // Toleransi nol: setiap perubahan sekecil apa pun langsung ditimpa
        // supaya bar HP/stamina/energy tidak sempat turun walau 1 frame.
        if let cur = readAttr(&target, attrSet, slot), cur == value { return 0 }
        return writeAttrRC(&target, attrSet, slot, value)
    }

    private func ensureHealthOriginals(_ target: inout pa_target_t, attrSet: UInt64) {
        guard healthOrigAttrSet != attrSet else { return }
        healthOrigAttrSet = attrSet
        healthRegenOriginal = readAttr(&target, attrSet, slotHealthRegen)
        redHealthRestoreOriginal = readAttr(&target, attrSet, slotRedHealthRestore)
    }

    private func ensureStaminaOriginals(_ target: inout pa_target_t, attrSet: UInt64) {
        guard staminaOrigAttrSet != attrSet else { return }
        staminaOrigAttrSet = attrSet
        staminaConsumptionOriginal = readAttr(&target, attrSet, slotStaminaConsumption)
        staminaRegenOriginal = readAttr(&target, attrSet, slotStaminaRegen)
    }

    private func ensureEnergyOriginals(_ target: inout pa_target_t, attrSet: UInt64) {
        guard energyOrigAttrSet != attrSet else { return }
        energyOrigAttrSet = attrSet
        energyRechargeOriginals = [:]
        for slot in energyRechargeSlots {
            if let v = readAttr(&target, attrSet, slot), v.isFinite {
                energyRechargeOriginals[slot] = v
            }
        }
    }

    // Combat snapshot: pawn+0x5F8 -> damage parameter, +0x400 -> ArashiCombatAttributeSnapshotWrapper.
    // Factor array lives at wrapper+0x28 + factorIndex*4, copied from attrSet+0x3F0.
    // Damage formula reads this factor array (indices 1..5 attack, 40/41 phys, 42/43 etc), not attrSet Attack[1].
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

    private func readFactorRC(_ target: inout pa_target_t, _ attrSet: UInt64, _ index: UInt64) -> (Float?, Int32) {
        let off = Int(index * 4)
        if factorCacheSet == attrSet, off + 4 <= factorCacheBuf.count {
            let v = readFloatLE(factorCacheBuf, off)
            return (v.isFinite ? v : nil, 0)
        }
        let (buf, rc) = modReadBulk(&target, attrSet + factorArrayOffset + index * 4, 4)
        guard rc == 0, buf.count >= 4 else { return (nil, rc) }
        let v = readFloatLE(buf, 0)
        return (v.isFinite ? v : nil, rc)
    }

    private func readFactor(_ target: inout pa_target_t, _ attrSet: UInt64, _ index: UInt64) -> Float? {
        readFactorRC(&target, attrSet, index).0
    }

    @discardableResult
    private func writeFactorRC(_ target: inout pa_target_t, _ attrSet: UInt64, _ index: UInt64, _ value: Float) -> Int32 {
        var v = value
        let rc = pr_write_buf(&target, attrSet + factorArrayOffset + index * 4, &v, 4)
        if rc == 0, factorCacheSet == attrSet {
            let off = Int(index * 4)
            if off + 4 <= factorCacheBuf.count {
                let bits = value.bitPattern
                factorCacheBuf[off] = UInt8(bits & 0xff)
                factorCacheBuf[off + 1] = UInt8((bits >> 8) & 0xff)
                factorCacheBuf[off + 2] = UInt8((bits >> 16) & 0xff)
                factorCacheBuf[off + 3] = UInt8((bits >> 24) & 0xff)
            }
        }
        return rc
    }

    private func captureAttackFactorBase(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        var values: [Float] = []
        var detail = ""
        gBaseAttackFactorsFallback = false
        for idx in attackFactorIndices {
            let (v, rc) = readFactorRC(&target, attrSet, idx)
            guard rc == 0, let v else {
                gBaseAttackFactors = []
                gBaseAttackFactorsRaw = []
                gBaseAttackPctFactors = []
                gBaseAttackFactorAttrSet = 0
                return (false, detail + "F\(idx)=GAGAL rc=\(rc); ")
            }
            values.append(v)
            detail += "F\(idx)=\(fmt(v)) "
        }
        var pct: [Float] = []
        for idx: UInt64 in [6, 7, 8, 9, 10] {
            let (v, rc) = readFactorRC(&target, attrSet, idx)
            if rc == 0, let v {
                pct.append(v)
            } else {
                pct = []
                break
            }
        }
        gBaseAttackFactorsRaw = values
        // Di hunt baru kadang factor F1..F5 masih 0 saat reacquire, padahal
        // Attack[1] sudah terisi (contoh 786). Kalau dipakai 0, factor yang
        // ditulis juga 0 dan damage jadi tidak keluar. Fallback F1=Attack[1].
        let rawSum = values.reduce(0, +)
        if rawSum <= 0, let atk = readAttr(&target, attrSet, slotAttack), atk.isFinite, atk > 0 {
            values = [atk, 0, 0, 0, 0]
            detail += "FALLBACK F1=Attack[1]=\(fmt(atk)) (raw factor 0) "
            // Jangan simpan raw 0: saat OFF nanti factor malah dipulihkan ke 0.
            gBaseAttackFactorsRaw = values
            gBaseAttackFactorsFallback = true
        }
        gBaseAttackFactors = values
        gBaseAttackPctFactors = pct
        gBaseAttackFactorAttrSet = attrSet
        return (true, detail)
    }

    private func extraFactorBudget(for multiplier: Int) -> Float {
        if freeHuntOnlyMode { return 1 }
        // Extra stat (Damage%/AtkMult/element) selalu discale sesuai multiplier
        // yang dipilih; budget effective attack dibagi ef supaya tetap <= cap.
        return min(Float(max(1, multiplier)), maxExtraDamageFactor)
    }

    // Element Free Hunt: scale langsung (bukan akar 4) tapi dibatasi 100x
    // supaya base/result element tidak overflow. Physical factor tetap pakai
    // budget lama (1x) jadi damage utama tidak berubah dari codever=99.
    private func elementStatScale(for multiplier: Int) -> Float {
        min(Float(max(1, multiplier)), maxExtraDamageFactor)
    }

    private func currentAttackCap(extraFactor: Float? = nil) -> Float {
        if freeHuntOnlyMode {
            // Sisakan budget untuk physical extra factor (maks 10x) supaya
            // effective attack * bonus tetap di bawah batas aman.
            let phys = max(1, min(Float(max(1, gDamageMultiplier)), 10))
            return maxDamageValue / phys
        }
        let ef = max(1, extraFactor ?? gExtraFactorBudget)
        // Primary + semua secondary attrSet dibagi rata supaya total budget <= maxDamageValue.
        let targets = Float(max(1, 1 + gSecondaryAttrBases.count))
        return maxDamageValue / (ef * targets)
    }

    // Skala efektif yang sama dipakai untuk factor F1..F5 dan Attack[1].
    // Hitung effective attack persis seperti formula game (F1..F4 pakai
    // percentage F6..F9, +F5, lalu dikali (1 + F10*0.0001)), lalu turunkan
    // scale supaya effective attack / Attack[1] tetap <= 2.000.000.000.
    // Di mode fallback Challenge, sebagian budget dialokasikan ke extra attr.
    private func effectiveDamageScale(for multiplier: Int) -> Float {
        let requested = Float(max(1, multiplier))
        let ef = extraFactorBudget(for: multiplier)
        gExtraFactorBudget = ef
        let attackCap = currentAttackCap(extraFactor: ef)
        var scale = requested
        if gBaseAttackFactors.count == attackFactorIndices.count {
            let baseSum = gBaseAttackFactors.reduce(0, +)
            if baseSum > 0 {
                scale = min(scale, attackCap / baseSum)
            }
            if gBaseAttackPctFactors.count == 5 {
                let f = gBaseAttackFactors
                let p = gBaseAttackPctFactors
                let weighted = f[0] * (1 + p[0] * 0.0001)
                    + f[1] * (1 + p[1] * 0.0001)
                    + f[2] * (1 + p[2] * 0.0001)
                    + f[3] * (1 + p[3] * 0.0001)
                    + f[4]
                let overall = max(0.0001, 1 + p[4] * 0.0001)
                let baseEffective = weighted * overall
                if baseEffective > 0 {
                    scale = min(scale, attackCap / baseEffective)
                }
            }
        }
        if gBaseAttack > 0 {
            scale = min(scale, attackCap / gBaseAttack)
        }
        return max(0, scale)
    }

    private func writeScaledAttackFactors(_ target: inout pa_target_t, attrSet: UInt64, multiplier: Int) -> (Bool, String) {
        guard gBaseAttackFactors.count == attackFactorIndices.count, gBaseAttackFactorAttrSet == attrSet else {
            return (false, "base factor belum ada / attrSet berubah")
        }
        let scale = effectiveDamageScale(for: multiplier)
        let attackCap = currentAttackCap()
        gAppliedDamageScale = scale
        var ok = true
        var detail = "scale=\(fmt(scale)) (req x\(multiplier), cap \(fmt(attackCap)), extraBudget=\(fmt(gExtraFactorBudget))) "
        for (i, idx) in attackFactorIndices.enumerated() {
            let base = gBaseAttackFactors[i]
            let targetVal = min(base * scale, attackCap)
            let tol = max(0.01, abs(targetVal) * 0.005)
            let (cur, rcCur) = readFactorRC(&target, attrSet, idx)
            if rcCur == 0, let cur, abs(cur - targetVal) <= tol {
                detail += "F\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeFactorRC(&target, attrSet, idx, targetVal)
            let (back, rcBack) = readFactorRC(&target, attrSet, idx)
            let good = rc == 0 && rcBack == 0 && back != nil && abs((back ?? 0) - targetVal) <= tol
            if !good { ok = false }
            detail += "F\(idx) \(fmt(base))x\(fmt(scale))=\(fmt(targetVal)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func restoreSnapshotFactors(_ target: inout pa_target_t, snapshot: UInt64) -> (Bool, String) {
        guard snapshot != 0, gBaseAttackFactors.count == attackFactorIndices.count else {
            return (false, "snapshot/base tidak ada")
        }
        guard snapshotFactorsPlausible(&target, snapshot) else {
            return (false, "snapshot factor tidak valid")
        }
        let restoreValues = gBaseAttackFactorsRaw.count == attackFactorIndices.count ? gBaseAttackFactorsRaw : gBaseAttackFactors
        var ok = true
        var detail = ""
        for (i, idx) in attackFactorIndices.enumerated() {
            let want = restoreValues[i]
            let (cur, rcCur) = readSnapAttrRC(&target, snapshot, idx)
            let tol = max(0.01, abs(want) * 0.01)
            if rcCur == 0, let cur, abs(cur - want) <= tol {
                detail += "SF\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeSnapAttrRC(&target, snapshot, idx, want)
            let (back, rcBack) = readSnapAttrRC(&target, snapshot, idx)
            let good = rc == 0 && rcBack == 0 && back != nil && abs((back ?? 0) - want) <= tol
            if !good { ok = false }
            detail += "SF\(idx)->\(fmt(want)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func restoreAttackFactors(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        guard gBaseAttackFactors.count == attackFactorIndices.count else {
            return (false, "base factor tidak tersimpan")
        }
        let restoreValues = gBaseAttackFactorsRaw.count == attackFactorIndices.count ? gBaseAttackFactorsRaw : gBaseAttackFactors
        var ok = true
        var detail = ""
        for (i, idx) in attackFactorIndices.enumerated() {
            let base = restoreValues[i]
            let rc = writeFactorRC(&target, attrSet, idx, base)
            let (back, rcBack) = readFactorRC(&target, attrSet, idx)
            let tol = max(0.01, abs(base) * 0.005)
            let good = rc == 0 && rcBack == 0 && back != nil && abs((back ?? 0) - base) <= tol
            if !good { ok = false }
            detail += "F\(idx)->\(fmt(base)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func extraAttrScaledValue(slot: UInt64, base: Float, baseAttack: Float, scale: Float, extraFactor: Float, cap: Float) -> Float {
        let ef = max(1, extraFactor)
        let isElementSlot = elementBaseSlots.contains(slot) || elementPctSlots.contains(slot)
            || elementSpecSlots.contains(slot) || elementResultPctSlots.contains(slot)
        let statScale: Float
        if freeHuntOnlyMode {
            statScale = isElementSlot ? max(1, ef) : max(1, min(ef, 10))
        } else {
            statScale = max(1, powf(ef, 0.25))
        }
        if slot == slotPhysDamagePct || slot == slotDamagePct || elementPctSlots.contains(slot) || elementResultPctSlots.contains(slot) {
            // Persentase: naikkan dari (100 + base%) dikali statScale.
            let curMult = max(0, 100 + base)
            let target = curMult * statScale - 100
            if target > base {
                return min(target, 1_000_000)
            }
            return base
        }
        if elementBaseSlots.contains(slot) {
            if base > 0 { return min(base * statScale, 100_000_000) }
            return base
        }
        if elementSpecSlots.contains(slot) {
            if base > 0 { return min(base * statScale, 100_000_000) }
            return base
        }
        switch slot {
        case slotAttackAddition:
            let add = min(max(0, baseAttack * max(0, scale - 1)), max(0, cap * (statScale - 1)))
            return base + add
        case slotAttackMultiplier:
            if base > 0 {
                return min(base * statScale, 1_000_000)
            }
            // AttackMultiplier aslinya 0: coba aktifkan sebagai bonus rasio
            // (statScale - 1), misal x100 -> +2.16x / 216%.
            return max(0, statScale - 1)
        default:
            return base
        }
    }

    private func captureExtraAttrsAt(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String, [UInt64: Float]) {
        var base: [UInt64: Float] = [:]
        var detail = ""
        // Slot physical extra (13/16/442/443) sekarang ikut di-scale di
        // attrSet utama saja (tanpa scan attrSet kedua) supaya bow/weapon
        // yang bergantung ke Damage% / AttackMult ikut kuat.
        for slot in extraDamageAttrSlots {
            let (v, rc) = readAttrRC(&target, attrSet, slot)
            guard rc == 0, let v, v.isFinite, abs(v) <= maxDamageValue else {
                detail += "A\(slot)=invalid skip rc=\(rc) val=\(fmt(v)); "
                continue
            }
            base[slot] = v
            detail += "A\(slot)=\(fmt(v)) "
        }
        for group in elementDamageGroups {
            var vals: [(UInt64, Float)] = []
            var valid = true
            for slot in group.slots {
                let (v, rc) = readAttrRC(&target, attrSet, slot)
                guard rc == 0, let v, v.isFinite, abs(v) <= maxDamageValue else {
                    valid = false
                    detail += "E\(group.name)A\(slot)=invalid skip rc=\(rc); "
                    break
                }
                vals.append((slot, v))
            }
            guard valid else { continue }
            let active = vals.contains { pair in abs(pair.1) > 0.0001 }
            if !active {
                detail += "E\(group.name)=nonaktif(0); "
                continue
            }
            for (slot, v) in vals {
                base[slot] = v
                detail += "E\(group.name)A\(slot)=\(fmt(v)) "
            }
        }
        return (!base.isEmpty || freeHuntOnlyMode, detail, base)
    }

    private func damageAttrLabel(_ slot: UInt64) -> String {
        switch slot {
        case 13: return "PhysDmg%[13]"
        case 16: return "Dmg%[16]"
        case 442: return "AtkAdd[442]"
        case 443: return "AtkMult[443]"
        case 108: return "WaterBase[108]"
        case 421: return "WaterElem%[421]"
        case 111: return "WaterSpec[111]"
        case 112: return "WaterResult%[112]"
        case 124: return "FireBase[124]"
        case 422: return "FireElem%[422]"
        case 127: return "FireSpec[127]"
        case 128: return "FireResult%[128]"
        case 141: return "IceBase[141]"
        case 423: return "IceElem%[423]"
        case 144: return "IceSpec[144]"
        case 145: return "IceResult%[145]"
        case 159: return "ThunderBase[159]"
        case 424: return "ThunderElem%[424]"
        case 162: return "ThunderSpec[162]"
        case 165: return "ThunderResult%[165]"
        case 177: return "DragonBase[177]"
        case 425: return "DragonElem%[425]"
        case 180: return "DragonSpec[180]"
        case 181: return "DragonResult%[181]"
        default: return "A\(slot)"
        }
    }

    private func writeExtraAttrsAt(_ target: inout pa_target_t, attrSet: UInt64, baseExtras: [UInt64: Float], baseAttack: Float, scale: Float, extraFactor: Float) -> (Bool, String) {
        guard !baseExtras.isEmpty else {
            return (false, "base extra attr belum ada")
        }
        let ef = max(1, extraFactor)
        let cap = currentAttackCap(extraFactor: ef)
        var ok = true
        var detail = ""
        for slot in allExtraDamageAttrSlots {
            guard let base = baseExtras[slot] else { continue }
            let targetVal = extraAttrScaledValue(slot: slot, base: base, baseAttack: baseAttack, scale: scale, extraFactor: ef, cap: cap)
            let tol = max(0.01, abs(targetVal) * 0.005)
            if let cur = readAttr(&target, attrSet, slot), cur.isFinite, abs(cur - targetVal) <= tol {
                detail += "\(damageAttrLabel(slot)) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeAttrRC(&target, attrSet, slot, targetVal)
            let back = readAttr(&target, attrSet, slot)
            let good = rc == 0 && back != nil && back!.isFinite && abs((back ?? 0) - targetVal) <= tol
            if !good { ok = false }
            detail += "\(damageAttrLabel(slot)) \(fmt(base))->\(fmt(targetVal)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func restoreExtraAttrsAt(_ target: inout pa_target_t, attrSet: UInt64, baseExtras: [UInt64: Float]) -> (Bool, String) {
        guard !baseExtras.isEmpty else {
            return (false, "base extra attr tidak tersimpan")
        }
        var ok = true
        var detail = ""
        for slot in allExtraDamageAttrSlots {
            guard let base = baseExtras[slot] else { continue }
            let tol = max(0.01, abs(base) * 0.005)
            if let cur = readAttr(&target, attrSet, slot), cur.isFinite, abs(cur - base) <= tol {
                detail += "\(damageAttrLabel(slot)) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeAttrRC(&target, attrSet, slot, base)
            let back = readAttr(&target, attrSet, slot)
            let good = rc == 0 && back != nil && back!.isFinite && abs((back ?? 0) - base) <= tol
            if !good { ok = false }
            detail += "\(damageAttrLabel(slot))->\(fmt(base)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func captureExtraFactorBase(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        var base: [UInt64: Float] = [:]
        var detail = ""
        for idx in physicalExtraFactorIndices {
            if let v = readFactor(&target, attrSet, idx), v.isFinite, abs(v) <= maxDamageValue {
                base[idx] = v
                detail += "F\(idx)=\(fmt(v)) "
            } else {
                detail += "F\(idx)=invalid; "
            }
        }
        for group in elementFactorGroups {
            var vals: [(UInt64, Float)] = []
            var valid = true
            for idx in group.slots {
                guard let v = readFactor(&target, attrSet, idx), v.isFinite, abs(v) <= maxDamageValue else {
                    valid = false
                    break
                }
                vals.append((idx, v))
            }
            guard valid else { continue }
            let active = vals.contains { abs($0.1) > 0.0001 }
            if !active { continue }
            for (idx, v) in vals {
                base[idx] = v
                detail += "E\(group.name)F\(idx)=\(fmt(v)) "
            }
        }
        gBaseExtraFactors = base
        gBaseExtraFactorAttrSet = attrSet
        return (true, detail)
    }

    private func writeScaledExtraFactors(_ target: inout pa_target_t, attrSet: UInt64, extraFactor: Float) -> (Bool, String) {
        guard gBaseExtraFactorAttrSet == attrSet, !gBaseExtraFactors.isEmpty else {
            return (false, "base extra factor tidak ada / attrSet berubah")
        }
        let ef = max(1, extraFactor)
        let physScale = max(1, min(ef, 10))
        let elemScale = max(1, ef)
        var ok = true
        var detail = ""
        for idx in physicalExtraFactorIndices {
            guard let base = gBaseExtraFactors[idx] else { continue }
            let targetVal = min(base * physScale, 1_000_000)
            let tol = max(0.01, abs(targetVal) * 0.005)
            if let cur = readFactor(&target, attrSet, idx), abs(cur - targetVal) <= tol {
                detail += "F\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeFactorRC(&target, attrSet, idx, targetVal)
            let back = readFactor(&target, attrSet, idx)
            if !(rc == 0 && back != nil && abs((back ?? 0) - targetVal) <= tol) { ok = false }
            detail += "F\(idx) \(fmt(base))->\(fmt(targetVal)) rc=\(rc) back=\(fmt(back)); "
        }
        for group in elementFactorGroups {
            for idx in group.slots {
                guard let base = gBaseExtraFactors[idx] else { continue }
                let targetVal = min(base * elemScale, 100_000_000)
                let tol = max(0.01, abs(targetVal) * 0.005)
                if let cur = readFactor(&target, attrSet, idx), abs(cur - targetVal) <= tol { continue }
                let rc = writeFactorRC(&target, attrSet, idx, targetVal)
                let back = readFactor(&target, attrSet, idx)
                if !(rc == 0 && back != nil && abs((back ?? 0) - targetVal) <= tol) { ok = false }
                detail += "E\(group.name)F\(idx) \(fmt(base))->\(fmt(targetVal)); "
            }
        }
        return (ok, detail)
    }

    private func restoreExtraFactors(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        guard gBaseExtraFactorAttrSet == attrSet, !gBaseExtraFactors.isEmpty else {
            return (false, "base extra factor tidak ada / attrSet berubah")
        }
        var ok = true
        var detail = ""
        for idx in physicalExtraFactorIndices + elementFactorGroups.flatMap({ $0.slots }) {
            guard let base = gBaseExtraFactors[idx] else { continue }
            let tol = max(0.01, abs(base) * 0.005)
            if let cur = readFactor(&target, attrSet, idx), abs(cur - base) <= tol {
                detail += "F\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeFactorRC(&target, attrSet, idx, base)
            let back = readFactor(&target, attrSet, idx)
            if !(rc == 0 && back != nil && abs((back ?? 0) - base) <= tol) { ok = false }
            detail += "F\(idx)->\(fmt(base)) rc=\(rc) back=\(fmt(back)); "
        }
        return (ok, detail)
    }

    private func captureDamageExtraAttrs(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        let cap = captureExtraAttrsAt(&target, attrSet: attrSet)
        if cap.0 {
            gBaseDamageExtraAttrs = cap.2
            gBaseDamageExtraAttrSet = attrSet
        }
        return (cap.0, cap.1)
    }

    private func writeScaledExtraDamageAttrs(_ target: inout pa_target_t, attrSet: UInt64, scale: Float, extraFactor: Float) -> (Bool, String) {
        guard gBaseDamageExtraAttrSet == attrSet else {
            return (false, "base extra attr attrSet berubah")
        }
        let res = writeExtraAttrsAt(&target, attrSet: attrSet, baseExtras: gBaseDamageExtraAttrs, baseAttack: gBaseAttack, scale: scale, extraFactor: extraFactor)
        if res.0 { gDamageExtraApplied = true }
        return res
    }

    private func restoreDamageExtraAttrs(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        guard gBaseDamageExtraAttrSet == attrSet, !gBaseDamageExtraAttrs.isEmpty else {
            return (false, "base extra attr tidak ada / attrSet berubah")
        }
        let res = restoreExtraAttrsAt(&target, attrSet: attrSet, baseExtras: gBaseDamageExtraAttrs)
        if res.0 { gDamageExtraApplied = false }
        return res
    }

    private func captureSecondaryAttrState(_ target: inout pa_target_t, _ addr: UInt64, tag: String) -> (SecondaryAttrBase?, String) {
        guard isPtr(addr), !isInGameImage(addr) else { return (nil, "bukan heap ptr") }
        let (vt, rcVt) = modRead64(&target, addr)
        guard rcVt == 0, isInGameImage(vt) else { return (nil, "vtable bukan image rc=\(rcVt) vt=\(hex(vt))") }
        let (atk, rcAtk) = readAttrRC(&target, addr, slotAttack)
        guard rcAtk == 0, let atk, atk.isFinite, atk >= 1, atk <= maxDamageValue * 2 else {
            return (nil, "Attack tidak valid rc=\(rcAtk) val=\(fmt(atk))")
        }
        let maxH = readAttr(&target, addr, slotMaxHealth)
        guard let maxH, maxH.isFinite, maxH >= 1, maxH <= 100_000_000 else {
            return (nil, "MaxHealth tidak valid val=\(fmt(maxH))")
        }
        let sta = readAttr(&target, addr, slotStaminaMax)
        guard let sta, sta.isFinite, sta >= 1, sta <= 10_000_000 else {
            return (nil, "StaminaMax tidak valid val=\(fmt(sta))")
        }
        var raw: [Float] = []
        for idx in attackFactorIndices {
            guard let v = readFactor(&target, addr, idx), v.isFinite, abs(v) <= maxDamageValue * 2 else {
                return (nil, "factor F\(idx) tidak valid val=\(fmt(readFactor(&target, addr, idx)))")
            }
            raw.append(v)
        }
        let rawSum = raw.reduce(0, +)
        guard rawSum > 0.0001 else { return (nil, "factorSum=\(fmt(rawSum)) nol") }
        let extra = captureExtraAttrsAt(&target, attrSet: addr)
        guard extra.0 else { return (nil, "extra attr gagal: \(extra.1)") }
        let state = SecondaryAttrBase(tag: tag, baseAttack: atk, rawFactors: raw, extras: extra.2)
        let info = "atk=\(fmt(atk)) maxH=\(fmt(maxH)) sta=\(fmt(sta)) F=[\(raw.map { fmt($0) }.joined(separator: ","))]"
        return (state, info)
    }

    private func secondaryAttrAlive(_ target: inout pa_target_t, _ addr: UInt64) -> Bool {
        guard isPtr(addr), !isInGameImage(addr) else { return false }
        let (vt, rcVt) = modRead64(&target, addr)
        guard rcVt == 0, isInGameImage(vt) else { return false }
        if gBaseDamageExtraAttrSet != 0, isPtr(gBaseDamageExtraAttrSet), !isInGameImage(gBaseDamageExtraAttrSet) {
            let (pvt, rcPvt) = modRead64(&target, gBaseDamageExtraAttrSet)
            if rcPvt == 0, isInGameImage(pvt), vt != pvt { return false }
        }
        let (atk, rcAtk) = readAttrRC(&target, addr, slotAttack)
        guard rcAtk == 0, let atk, atk.isFinite, atk >= 1, atk <= maxDamageValue * 2 else { return false }
        let maxH = readAttr(&target, addr, slotMaxHealth)
        guard let maxH, maxH.isFinite, maxH >= 1, maxH <= 100_000_000 else { return false }
        let sta = readAttr(&target, addr, slotStaminaMax)
        guard let sta, sta.isFinite, sta >= 1, sta <= 10_000_000 else { return false }
        return true
    }

    private func writeSecondaryAttrState(_ target: inout pa_target_t, attrSet: UInt64, state: SecondaryAttrBase, scale: Float, extraFactor: Float) -> (Bool, String) {
        guard secondaryAttrAlive(&target, attrSet) else {
            return (false, "sec[\(state.tag)] \(hex(attrSet)) sudah mati/invalid, skip write")
        }
        let ef = max(1, extraFactor)
        let cap = currentAttackCap(extraFactor: ef)
        var ok = true
        var detail = "sec[\(state.tag)] "
        for (i, idx) in attackFactorIndices.enumerated() {
            let targetVal = min(state.rawFactors[i] * scale, cap)
            let tol = max(0.01, abs(targetVal) * 0.005)
            if let cur = readFactor(&target, attrSet, idx), cur.isFinite, abs(cur - targetVal) <= tol {
                detail += "F\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeFactorRC(&target, attrSet, idx, targetVal)
            let back = readFactor(&target, attrSet, idx)
            let good = rc == 0 && back != nil && abs((back ?? 0) - targetVal) <= tol
            if !good { ok = false }
            detail += "F\(idx) \(fmt(state.rawFactors[i]))x\(fmt(scale))=\(fmt(targetVal)) rc=\(rc) back=\(fmt(back)); "
        }
        let scaledAtk = min(state.baseAttack * scale, cap)
        if writeAttrIfNeeded(&target, attrSet, slotAttack, scaledAtk) != 0 { ok = false }
        detail += "Atk=\(fmt(scaledAtk)); "
        let ex = writeExtraAttrsAt(&target, attrSet: attrSet, baseExtras: state.extras, baseAttack: state.baseAttack, scale: scale, extraFactor: ef)
        if !ex.0 { ok = false }
        detail += ex.1
        return (ok, detail)
    }

    private func restoreSecondaryAttrState(_ target: inout pa_target_t, attrSet: UInt64, state: SecondaryAttrBase) -> (Bool, String) {
        guard secondaryAttrAlive(&target, attrSet) else {
            return (false, "sec[\(state.tag)] \(hex(attrSet)) sudah mati/invalid, skip restore")
        }
        var ok = true
        var detail = "sec[\(state.tag)] "
        for (i, idx) in attackFactorIndices.enumerated() {
            let want = state.rawFactors[i]
            let tol = max(0.01, abs(want) * 0.005)
            if let cur = readFactor(&target, attrSet, idx), cur.isFinite, abs(cur - want) <= tol {
                detail += "F\(idx) sudah \(fmt(cur)); "
                continue
            }
            let rc = writeFactorRC(&target, attrSet, idx, want)
            let back = readFactor(&target, attrSet, idx)
            let good = rc == 0 && back != nil && abs((back ?? 0) - want) <= tol
            if !good { ok = false }
            detail += "F\(idx)->\(fmt(want)) rc=\(rc) back=\(fmt(back)); "
        }
        if writeAttrIfNeeded(&target, attrSet, slotAttack, state.baseAttack) != 0 { ok = false }
        detail += "Atk->\(fmt(state.baseAttack)); "
        let ex = restoreExtraAttrsAt(&target, attrSet: attrSet, baseExtras: state.extras)
        if !ex.0 { ok = false }
        detail += ex.1
        return (ok, detail)
    }

    private func scanSecondaryAttrSets(_ target: inout pa_target_t, pawn: UInt64, primaryAttrSet: UInt64) -> String {
        let now = DispatchTime.now().uptimeNanoseconds
        let rescanDue = gDamageAttrScanAttrSet != primaryAttrSet || (gSecondaryAttrBases.isEmpty && now &- gDamageAttrScanNs >= 5_000_000_000)
        if !rescanDue {
            return gDamageAttrScanDetail.isEmpty ? "secondary scan cached" : gDamageAttrScanDetail
        }
        gDamageAttrScanAttrSet = primaryAttrSet
        gDamageAttrScanNs = now
        let base = gImageBase
        let (primaryVt, rcPrimaryVt) = modRead64(&target, primaryAttrSet)
        let primaryVtValid = rcPrimaryVt == 0 && isInGameImage(primaryVt)
        var found: [(UInt64, SecondaryAttrBase)] = []
        var seen = Set<UInt64>()
        var ptrCount = 0
        var rejectCount = 0
        var sampleRejects: [String] = []

        func resolveObjRef(_ handleAddr: UInt64) -> UInt64 {
            let (h0, rc0) = modRead32(&target, handleAddr)
            let (serial, rc1) = modRead32(&target, handleAddr + 4)
            guard rc0 == 0, rc1 == 0, serial != 0, (h0 & 0x8000_0000) == 0 else { return 0 }
            let (cnt, rcC) = modRead32(&target, base + 0xCE08000 + 0x5DC)
            guard rcC == 0, h0 < cnt else { return 0 }
            let (arr, rcA) = modRead64(&target, base + 0xCE08000 + 0x5C8)
            guard rcA == 0, isPtr(arr) else { return 0 }
            let (chunk, rcCh) = modRead64(&target, arr + UInt64(h0 >> 16) * 8)
            guard rcCh == 0, isPtr(chunk) else { return 0 }
            let ent = chunk + UInt64(h0 & 0xFFFF) * 0x18
            let (flags, rcF) = modRead32(&target, ent + 8)
            let (ser2, rcS2) = modRead32(&target, ent + 0x10)
            guard rcF == 0, rcS2 == 0, (flags & 0x1020_0000) == 0, ser2 == serial else { return 0 }
            let (obj, rcO) = modRead64(&target, ent)
            return rcO == 0 ? obj : 0
        }
        func consider(_ v: UInt64, _ tag: String) {
            guard found.count < 3, isPtr(v), v != primaryAttrSet, v != pawn, !seen.contains(v), !isInGameImage(v) else { return }
            seen.insert(v)
            if primaryVtValid {
                let (vt, rcVt) = modRead64(&target, v)
                guard rcVt == 0, vt == primaryVt else {
                    rejectCount += 1
                    if sampleRejects.count < 3 {
                        sampleRejects.append("\(tag)=\(hex(v)) vtable beda vt=\(hex(vt))")
                    }
                    return
                }
            }
            let chk = captureSecondaryAttrState(&target, v, tag: tag)
            if let st = chk.0 {
                found.append((v, st))
            } else {
                rejectCount += 1
                if sampleRejects.count < 3, !chk.1.isEmpty {
                    sampleRejects.append("\(tag)=\(hex(v)) \(chk.1)")
                }
            }
        }
        func scanObject(_ obj: UInt64, _ label: String, _ range: Int) {
            guard obj != 0 else { return }
            var off = 0
            var localPtrs = 0
            while off < range, localPtrs < 120, found.count < 3 {
                let sz = min(0x400, range - off)
                let (buf, rc) = modReadBulk(&target, obj + UInt64(off), sz)
                if rc == 0, buf.count == sz {
                    var i = 0
                    while i + 8 <= sz, localPtrs < 120, found.count < 3 {
                        let v = readU64LE(buf, i)
                        if isPtr(v), v != obj, v != pawn {
                            localPtrs += 1
                            ptrCount += 1
                            let tag = "\(label)+\(hex(UInt64(off + i)))"
                            let (vt, rcVt) = modRead64(&target, v)
                            if rcVt == 0, isInGameImage(vt) {
                                consider(v, tag)
                                let (d8, rcD8) = modRead64(&target, v + 0xD8)
                                if rcD8 == 0, isPtr(d8) { consider(d8, tag + "->D8") }
                                let r = resolveObjRef(v + 0x10FC)
                                if r != 0 { consider(r, tag + "->10FC") }
                            }
                        }
                        i += 8
                    }
                }
                off += sz
            }
        }
        scanObject(pawn, "pawn", 0x2000)
        let pRes = resolveObjRef(pawn + 0x10FC)
        if pRes != 0 { consider(pRes, "pawn->10FC") }
        if lastController != 0 {
            scanObject(lastController, "ctrl", 0x2000)
            let cRes = resolveObjRef(lastController + 0x10FC)
            if cRes != 0 { consider(cRes, "ctrl->10FC") }
            let (ps, rcPs) = modRead64(&target, lastController + 0x448)
            if rcPs == 0, isPtr(ps) {
                scanObject(ps, "ps", 0x1000)
                let psRes = resolveObjRef(ps + 0x10FC)
                if psRes != 0 { consider(psRes, "ps->10FC") }
            }
        }
        gSecondaryAttrBases = Dictionary(uniqueKeysWithValues: found.map { ($0.0, $0.1) })
        var msg = "secondary scan ptrs=\(ptrCount) found=\(found.count) reject=\(rejectCount)"
        for (addr, st) in found {
            msg += " | SEC[\(st.tag)] \(hex(addr)) atk=\(fmt(st.baseAttack)) F=[\(st.rawFactors.map { fmt($0) }.joined(separator: ","))] \(extraAttrSummary(st.extras))"
        }
        if found.isEmpty, !sampleRejects.isEmpty {
            msg += " | rejSec: " + sampleRejects.joined(separator: " ; ")
        }
        gDamageAttrScanDetail = msg
        return msg
    }

    private func extraAttrSummary(_ extras: [UInt64: Float]) -> String {
        let slots = allExtraDamageAttrSlots.filter { extras[$0] != nil }
        return slots.map { "\(damageAttrLabel($0))=\(fmt(extras[$0] ?? 0))" }.joined(separator: " ")
    }

    private func ensureDamageExtraCaptured(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        var detail = ""
        if gBaseDamageExtraAttrSet != attrSet {
            gDamageExtraApplied = false
            let cap = captureDamageExtraAttrs(&target, attrSet: attrSet)
            detail = "capture " + cap.1
            if !cap.0 { return (false, detail) }
        }
        if gBaseExtraFactorAttrSet != attrSet {
            let fcap = captureExtraFactorBase(&target, attrSet: attrSet)
            detail += " | factor " + fcap.1
        }
        if detail.isEmpty {
            detail = gBaseDamageExtraAttrs.isEmpty ? "cached element none active" : "cached \(extraAttrSummary(gBaseDamageExtraAttrs))"
        }
        return (true, detail)
    }

    private func prepareDamageLayers(_ target: inout pa_target_t, pawn: UInt64, primaryAttrSet: UInt64) -> String {
        if freeHuntOnlyMode {
            let cap = ensureDamageExtraCaptured(&target, attrSet: primaryAttrSet)
            return "layerElement \(cap.0 ? "OK" : "GAGAL") \(cap.1) (tanpa scan attrSet kedua)"
        }
        var msg = "layerExtra "
        let cap = ensureDamageExtraCaptured(&target, attrSet: primaryAttrSet)
        msg += "\(cap.0 ? "OK" : "GAGAL") \(cap.1)"
        let scan = scanSecondaryAttrSets(&target, pawn: pawn, primaryAttrSet: primaryAttrSet)
        msg += " | " + scan
        return msg
    }

    private func applyDamageLayers(_ target: inout pa_target_t, attrSet: UInt64, scale: Float, extraFactor: Float) -> (Bool, String) {
        var ok = true
        var detail = ""
        if gBaseDamageExtraAttrSet == attrSet, !gBaseDamageExtraAttrs.isEmpty {
            let ex = writeScaledExtraDamageAttrs(&target, attrSet: attrSet, scale: scale, extraFactor: extraFactor)
            if !ex.0 { ok = false }
            detail += "primaryExtra[\(ex.0 ? "OK" : "GAGAL")] \(ex.1)"
        } else if freeHuntOnlyMode, gBaseDamageExtraAttrSet == attrSet {
            detail += "primaryElement none active"
        } else {
            ok = false
            detail += "primaryExtra SKIP base tidak ada"
        }
        if gBaseExtraFactorAttrSet == attrSet, !gBaseExtraFactors.isEmpty {
            let fx = writeScaledExtraFactors(&target, attrSet: attrSet, extraFactor: extraFactor)
            if !fx.0 { ok = false }
            detail += " | extraFactor[\(fx.0 ? "OK" : "GAGAL")] \(fx.1)"
        } else {
            detail += " | extraFactor none"
        }
        var dead: [UInt64] = []
        for (addr, st) in gSecondaryAttrBases {
            if !secondaryAttrAlive(&target, addr) {
                dead.append(addr)
                detail += " | sec[\(st.tag)] \(hex(addr)) mati/invalid -> dibuang dari cache"
                continue
            }
            let wr = writeSecondaryAttrState(&target, attrSet: addr, state: st, scale: scale, extraFactor: extraFactor)
            if !wr.0 {
                detail += " | \(wr.1) [GAGAL]"
            } else {
                detail += " | \(wr.1)"
            }
        }
        for addr in dead {
            gSecondaryAttrBases.removeValue(forKey: addr)
        }
        if !dead.isEmpty, gSecondaryAttrBases.isEmpty {
            gDamageAttrScanAttrSet = 0
            gDamageAttrScanNs = 0
        }
        return (ok, detail)
    }

    private func restoreDamageLayers(_ target: inout pa_target_t, attrSet: UInt64) -> (Bool, String) {
        var ok = true
        var detail = ""
        if gBaseDamageExtraAttrSet == attrSet, !gBaseDamageExtraAttrs.isEmpty {
            let ex = restoreDamageExtraAttrs(&target, attrSet: attrSet)
            if !ex.0 { ok = false }
            detail += "primaryExtra[\(ex.0 ? "OK" : "GAGAL")] \(ex.1)"
        } else if freeHuntOnlyMode, gBaseDamageExtraAttrSet == attrSet {
            detail += "primaryElement none active; "
        } else {
            detail += "primaryExtra skip (base tidak ada / attrSet beda); "
        }
        if gBaseExtraFactorAttrSet == attrSet, !gBaseExtraFactors.isEmpty {
            let fx = restoreExtraFactors(&target, attrSet: attrSet)
            if !fx.0 { ok = false }
            detail += " | extraFactor[\(fx.0 ? "OK" : "GAGAL")] \(fx.1)"
        }
        for (addr, st) in gSecondaryAttrBases {
            if !secondaryAttrAlive(&target, addr) {
                detail += " | sec[\(st.tag)] \(hex(addr)) mati/invalid -> skip restore"
                continue
            }
            let wr = restoreSecondaryAttrState(&target, attrSet: addr, state: st)
            if !wr.0 { ok = false }
            detail += " | \(wr.1)[\(wr.0 ? "OK" : "GAGAL")]"
        }
        return (ok, detail)
    }

    private func clearDamageLayerState() {
        gBaseDamageExtraAttrs = [:]
        gBaseDamageExtraAttrSet = 0
        gBaseExtraFactors = [:]
        gBaseExtraFactorAttrSet = 0
        gDamageExtraApplied = false
        gExtraFactorBudget = 1
        gDamageAttrScanAttrSet = 0
        gDamageAttrScanNs = 0
        gDamageAttrScanDetail = ""
        gSecondaryAttrBases = [:]
    }

    private func isInGameImage(_ addr: UInt64) -> Bool {
        guard gImageBase != 0 else { return false }
        let span: UInt64 = gImageSize != 0 ? gImageSize : 0x20000000
        return addr >= gImageBase && addr < gImageBase + span
    }

    // Snapshot wrapper valid kalau factor array di wrapper+0x28 terbaca,
    // finite, dan tidak berupa sampah raksasa (contoh -7.8e11 / 7.7e23 dari
    // object salah). Cek juga F11..F20 (defense target) dan F40..F43
    // (physical bonus) karena wrapper asli menyalin seluruh factor array.
    // Batas atas dibuat 2x maxDamageValue: cukup longgar untuk hasil scale
    // cheat, tapi tetap menolak garbage.
    private func snapshotWrapperFacts(_ target: inout pa_target_t, _ wrapper: UInt64, label: String)
        -> (Bool, String) {
        guard isPtr(wrapper), !isInGameImage(wrapper) else {
            return (false, "\(label)=\(hex(wrapper)) bukan heap ptr valid")
        }
        let limit = maxDamageValue * 2
        for idx: UInt64 in 1...20 {
            let (v, rc) = readSnapAttrRC(&target, wrapper, idx)
            guard rc == 0, let v, v.isFinite else {
                return (false, "\(label) idx=\(idx) gagal baca rc=\(rc) val=\(fmt(v))")
            }
            if abs(v) > limit {
                return (false, "\(label) idx=\(idx) nilai=\(String(format: "%.2f", v)) di luar batas ±\(fmt(limit))")
            }
        }
        for idx: UInt64 in 40...43 {
            let (v, rc) = readSnapAttrRC(&target, wrapper, idx)
            guard rc == 0, let v, v.isFinite else {
                return (false, "\(label) idx=\(idx) gagal baca rc=\(rc) val=\(fmt(v))")
            }
            if abs(v) > limit {
                return (false, "\(label) idx=\(idx) nilai=\(String(format: "%.2f", v)) di luar batas ±\(fmt(limit))")
            }
        }
        return (true, "")
    }

    private func snapshotFactorsPlausible(_ target: inout pa_target_t, _ wrapper: UInt64) -> Bool {
        snapshotWrapperFacts(&target, wrapper, label: "wrapper").0
    }

    private func sourceAttackAllZero(_ target: inout pa_target_t, _ wrapper: UInt64) -> Bool {
        for idx in attackFactorIndices {
            guard let v = readSnapAttr(&target, wrapper, idx), v.isFinite else { return false }
            if abs(v) > 0.0001 { return false }
        }
        return true
    }

    // Factor source snapshot harus cocok dengan factor attrSet player
    // (base atau scaled) atau masih all-zero sebelum terisi. F6..F10
    // (percentage) tidak ikut discale, jadi harus sama dengan base attrSet.
    private func snapshotMatchesAttackBase(_ target: inout pa_target_t, _ wrapper: UInt64, scale: Float) -> Bool {
        guard gBaseAttackFactors.count == attackFactorIndices.count else { return true }
        var vals: [Float] = []
        for idx in attackFactorIndices {
            guard let v = readSnapAttr(&target, wrapper, idx), v.isFinite else { return false }
            vals.append(v)
        }
        if gBaseAttackPctFactors.count == 5 {
            let pctIdx: [UInt64] = [6, 7, 8, 9, 10]
            for (i, idx) in pctIdx.enumerated() {
                guard let v = readSnapAttr(&target, wrapper, idx), v.isFinite else { return false }
                let base = gBaseAttackPctFactors[i]
                if abs(v - base) > max(0.01, abs(base) * 0.01) { return false }
            }
        }
        if vals.allSatisfy({ abs($0) <= 0.0001 }) { return true }
        let attackCap = currentAttackCap()
        for (i, v) in vals.enumerated() {
            let base = gBaseAttackFactors[i]
            let scaled = min(base * scale, attackCap)
            let okBase = abs(v - base) <= max(0.01, abs(base) * 0.01)
            let okScaled = abs(v - scaled) <= max(0.01, abs(scaled) * 0.005)
            if !okBase && !okScaled { return false }
        }
        return true
    }

    // UArashiDamageComputationParameter: object dengan +0x628 = method
    // (diisi Execute), +0x1f28 = 3/4 (indikator Execute), +0x400 = SOURCE
    // wrapper, +0x408 = TARGET wrapper. Tolak CDO/UClass yang wrapper-nya
    // alamat image dan tolak object yang dua wrapper-nya terlalu dekat,
    // factor sampah, atau source all-zero tanpa indikator Execute kuat.
    private func evaluateDamageParam(_ target: inout pa_target_t, _ p: UInt64, captureReason: Bool) -> (Bool, String) {
        guard isPtr(p) else { return (false, "") }
        if isInGameImage(p) { return (false, "") }
        if gImageBase != 0 {
            let (vt, rcVt) = modRead64(&target, p)
            guard rcVt == 0, isInGameImage(vt) else { return (false, "") }
        }
        let (src, rcSrc) = modRead64(&target, p + 0x400)
        let (tgt, rcTgt) = modRead64(&target, p + 0x408)
        let (method, rcMethod) = modRead32(&target, p + 0x628)
        let methodValid = rcMethod == 0 && method >= 1 && method <= 31
        let (m1f28, rc1f28) = modRead32(&target, p + 0x1F28)
        let m1f28Strong = rc1f28 == 0 && (m1f28 == 3 || m1f28 == 4)
        let m1f28Notable = rc1f28 == 0 && m1f28 >= 1 && m1f28 <= 32
        var wrappersOK = false
        var rejectReason = ""
        var heapWrappers = false
        if rcSrc != 0 || rcTgt != 0 || !isPtr(src) || !isPtr(tgt) || src == tgt {
            rejectReason = "ptr wrapper invalid src=\(hex(src)) rc=\(rcSrc) tgt=\(hex(tgt)) rc=\(rcTgt)"
        } else {
            let dist = src > tgt ? src - tgt : tgt - src
            // Wrapper source butuh field sampai +0xd0 dan target sampai +0x78;
            // dua object valid tidak mungkin hanya 0x20 terpisah.
            if dist < 0x80 {
                rejectReason = "wrapper terlalu dekat dist=\(hex(dist)) src=\(hex(src)) tgt=\(hex(tgt))"
            } else if isInGameImage(src) || isInGameImage(tgt) {
                rejectReason = "wrapper di image src=\(hex(src)) tgt=\(hex(tgt))"
            } else {
                heapWrappers = true
                let srcChk = snapshotWrapperFacts(&target, src, label: "src")
                if !srcChk.0 {
                    rejectReason = "\(srcChk.1) method=\(method) m1f28=\(m1f28)"
                } else {
                    let tgtChk = snapshotWrapperFacts(&target, tgt, label: "tgt")
                    if !tgtChk.0 {
                        rejectReason = "\(tgtChk.1) src=\(hex(src)) method=\(method) m1f28=\(m1f28)"
                    } else if !snapshotMatchesAttackBase(&target, src, scale: gAppliedDamageScale) {
                        var vals: [String] = []
                        for idx: UInt64 in 1...10 { vals.append(fmt(readSnapAttr(&target, src, idx))) }
                        var tvals: [String] = []
                        for idx: UInt64 in 11...16 { tvals.append(fmt(readSnapAttr(&target, tgt, idx))) }
                        rejectReason = "srcMismatch src=\(hex(src)) srcF=[\(vals.joined(separator: ","))] tgt=\(hex(tgt)) tgtF11..16=[\(tvals.joined(separator: ","))]"
                    } else if sourceAttackAllZero(&target, src), !m1f28Strong {
                        rejectReason = "sourceAllZero m1f28=\(m1f28) rcM1=\(rc1f28) method=\(method) butuh m1f28=3/4"
                    } else {
                        wrappersOK = true
                    }
                }
            }
        }
        let notable = methodValid || m1f28Notable || heapWrappers
        if wrappersOK && (methodValid || m1f28Strong) { return (true, "") }
        if captureReason, notable {
            let prefix = "rej method=\(method) m1=\(m1f28) rcM1=\(rc1f28) heapWrappers=\(heapWrappers)"
            if !rejectReason.isEmpty {
                return (false, "\(prefix) \(rejectReason)")
            }
            return (false, "\(prefix) indikator Execute tidak cocok methodValid=\(methodValid) m1Strong=\(m1f28Strong)")
        }
        return (false, "")
    }

    private func looksLikeDamageParam(_ target: inout pa_target_t, _ p: UInt64) -> Bool {
        evaluateDamageParam(&target, p, captureReason: false).0
    }

    private func scoreDamageParam(_ target: inout pa_target_t, _ p: UInt64) -> Int {
        var score = 0
        let (method, rcMethod) = modRead32(&target, p + 0x628)
        if rcMethod == 0, method >= 1, method <= 31 { score += 4 }
        let (m1f28, rc1f28) = modRead32(&target, p + 0x1F28)
        if rc1f28 == 0, m1f28 == 3 || m1f28 == 4 { score += 5 } else if rc1f28 == 0, m1f28 >= 1, m1f28 <= 32 { score += 1 }
        let (src, rcSrc) = modRead64(&target, p + 0x400)
        let (tgt, rcTgt) = modRead64(&target, p + 0x408)
        if rcSrc == 0, rcTgt == 0, isPtr(src), isPtr(tgt),
           !isInGameImage(src), !isInGameImage(tgt) { score += 2 }
        return score
    }

    // Cari object attack component di pointer langsung pawn, lalu ambil
    // damage parameter lewat +0x5F8 (dipakai ExecuteDamage) atau +0x1F18
    // (cache UArashiNativeAdventurerAttackComponent). Kumpulkan kandidat,
    // pilih skor tertinggi, jangan berhenti di false positive CDO.
    private func scanPawnForDamageParam(_ target: inout pa_target_t, pawn: UInt64)
        -> (param: UInt64, attackComp: UInt64, offset: UInt64, field: UInt64, detail: String) {
        // Free Hunt saja: range 0x1400 cukup (field 0x1048/0x10c0/0x11e8/
        // 0x12e0 masuk), lebih ringan dan tidak baca area ekstra tiap tick.
        let total = 0x1400
        var off = 0
        var bestParam: UInt64 = 0
        var bestComp: UInt64 = 0
        var bestScore = 0
        var bestOffset: UInt64 = 0
        var bestField: UInt64 = 0
        var bestLabel = ""
        var candCount = 0
        var heapRejects: [String] = []
        var otherRejects: [String] = []
        while off < total {
            let sz = min(0x400, total - off)
            let (buf, rc) = modReadBulk(&target, pawn + UInt64(off), sz)
            if rc == 0, buf.count == sz {
                var i = 0
                while i + 8 <= sz {
                    let v = readU64LE(buf, i)
                    if isPtr(v), v != pawn {
                        let evDirect = evaluateDamageParam(&target, v, captureReason: true)
                        if evDirect.0 {
                            candCount += 1
                            let sc = scoreDamageParam(&target, v) + 1
                            if sc > bestScore {
                                bestScore = sc
                                bestParam = v
                                bestComp = 0
                                bestOffset = UInt64(off + i)
                                bestField = 0
                                bestLabel = "pawn+\(hex(UInt64(off + i))) direct=\(hex(v)) score=\(sc)"
                            }
                        } else if !evDirect.1.isEmpty {
                            let line = "pawn+\(hex(UInt64(off + i))) direct \(evDirect.1)"
                            if evDirect.1.contains("heapWrappers=true") {
                                if heapRejects.count < 4 { heapRejects.append(line) }
                            } else if otherRejects.count < 2 {
                                otherRejects.append(line)
                            }
                        }
                        for (field, label) in [(UInt64(0x5F8), "5F8"), (UInt64(0x1F18), "1F18")] {
                            let (p, rcP) = modRead64(&target, v + field)
                            if rcP == 0, isPtr(p) {
                                let evField = evaluateDamageParam(&target, p, captureReason: true)
                                if evField.0 {
                                    candCount += 1
                                    let sc = scoreDamageParam(&target, p) + 2
                                    if sc > bestScore {
                                        bestScore = sc
                                        bestParam = p
                                        bestComp = v
                                        bestOffset = UInt64(off + i)
                                        bestField = field
                                        bestLabel = "pawn+\(hex(UInt64(off + i))) -> \(label)=\(hex(p)) score=\(sc)"
                                    }
                                } else if !evField.1.isEmpty {
                                    let line = "pawn+\(hex(UInt64(off + i))) -> \(label)=\(hex(p)) \(evField.1)"
                                    if evField.1.contains("heapWrappers=true") {
                                        if heapRejects.count < 4 { heapRejects.append(line) }
                                    } else if otherRejects.count < 2 {
                                        otherRejects.append(line)
                                    }
                                }
                            }
                        }
                    }
                    i += 8
                }
            }
            off += sz
        }
        let rejects = heapRejects + otherRejects
        let rejectText = rejects.isEmpty ? "" : " | rej: " + rejects.joined(separator: " ; ")
        if bestParam != 0 {
            return (bestParam, bestComp, bestOffset, bestField, "\(bestLabel) cand=\(candCount)\(rejectText)")
        }
        return (0, 0, 0, 0, "scan pawn tidak ketemu damage param cand=0\(rejectText)")
    }

    private func resolveDamageParamInfo(_ target: inout pa_target_t, pawn: UInt64, allowScan: Bool = true)
        -> (param: UInt64, attackComp: UInt64, detail: String) {
        if gDamageParam != 0, looksLikeDamageParam(&target, gDamageParam) {
            return (gDamageParam, gAttackComp, "cache attackComp=\(hex(gAttackComp)) param=\(hex(gDamageParam))")
        }
        let nowNoParam = DispatchTime.now().uptimeNanoseconds
        if damage2xEnabled, gDamageParam == 0, lastNoParamTryNs != 0,
           nowNoParam &- lastNoParamTryNs < 500_000_000 {
            return (0, 0, lastNoParamDetail.isEmpty ? "param=0 (cache)" : lastNoParamDetail)
        }
        gDamageParam = 0
        var detail = ""
        // Fast path: offset pawn yang dulu berhasil nemu param asli. Param
        // damage bisa transient (dibuat saat serangan), jadi baca lokasi ini
        // tiap tick tanpa scan penuh.
        if gDamageParamPawnOffset != 0 {
            let (obj, rcObj) = modRead64(&target, pawn + gDamageParamPawnOffset)
            if rcObj == 0, isPtr(obj) {
                if gDamageParamFieldOffset == 0 {
                    if looksLikeDamageParam(&target, obj) {
                        gDamageParam = obj
                        detail += "known pawn+\(hex(gDamageParamPawnOffset)) direct=\(hex(obj))"
                        return (obj, gAttackComp, detail)
                    }
                } else {
                    let (p, rcP) = modRead64(&target, obj + gDamageParamFieldOffset)
                    detail += "known pawn+\(hex(gDamageParamPawnOffset))->+\(hex(gDamageParamFieldOffset))=\(hex(p)) rc=\(rcP)"
                    if rcP == 0, looksLikeDamageParam(&target, p) {
                        gAttackComp = obj
                        gDamageParam = p
                        detail += " -> PILIH param=\(hex(p))"
                        return (p, obj, detail)
                    }
                }
            }
        }
        let (a, rcA) = modRead64(&target, pawn + 0x5F8)
        detail += "pawn+0x5F8=\(hex(a)) rc=\(rcA)"
        if rcA == 0, isPtr(a) {
            if looksLikeDamageParam(&target, a) {
                gDamageParam = a
                detail += " -> paramLangsung=\(hex(a))"
                return (a, gAttackComp, detail)
            }
            for (off, label) in [(UInt64(0x5F8), "obj+0x5F8"), (UInt64(0x1F18), "obj+0x1F18")] {
                let (p, rcP) = modRead64(&target, a + off)
                detail += " | \(label)=\(hex(p)) rc=\(rcP)"
                if rcP == 0, looksLikeDamageParam(&target, p) {
                    gAttackComp = a
                    gDamageParam = p
                    detail += " -> PILIH param=\(hex(p))"
                    return (p, a, detail)
                }
            }
        }
        // Owner attack component kemungkinan besar = komponen attribute di
        // pawn+0xFA0 (punya attrSet di +0xD8). Cek +0x5F8 / +0x1F18 langsung.
        let (comp, rcComp) = modRead64(&target, pawn + 0xFA0)
        if rcComp == 0, isPtr(comp) {
            for (off, label) in [(UInt64(0x5F8), "comp+0x5F8"), (UInt64(0x1F18), "comp+0x1F18")] {
                let (p, rcP) = modRead64(&target, comp + off)
                detail += " | \(label)=\(hex(p)) rc=\(rcP)"
                if rcP == 0, looksLikeDamageParam(&target, p) {
                    gAttackComp = comp
                    gDamageParam = p
                    gDamageParamPawnOffset = 0xFA0
                    gDamageParamFieldOffset = off
                    detail += " -> PILIH param=\(hex(p))"
                    return (p, comp, detail)
                }
            }
        }
        if allowScan {
            let now = DispatchTime.now().uptimeNanoseconds
            if lastDamageScanNs == 0 || now &- lastDamageScanNs >= 500_000_000 {
                lastDamageScanNs = now
                let scanned = scanPawnForDamageParam(&target, pawn: pawn)
                detail += " | scan: \(scanned.detail)"
                if scanned.param != 0 {
                    gAttackComp = scanned.attackComp
                    gDamageParam = scanned.param
                    gDamageParamPawnOffset = scanned.offset
                    gDamageParamFieldOffset = scanned.field
                    return (scanned.param, scanned.attackComp, detail)
                }
            } else {
                detail += " | scan throttle"
            }
        }
        lastNoParamTryNs = DispatchTime.now().uptimeNanoseconds
        lastNoParamDetail = detail
        return (0, 0, detail)
    }

    // Snapshot wrapper combat: param+0x400 = SOURCE (player), +0x408 = TARGET (enemy).
    // Jangan tulis factor player ke +0x408, karena target dipakai sebagai
    // defense/pengurang di ComputeEffectiveAttack; kalau ditimpa sama dengan
    // player, damage bos jadi nol. Cuma sync wrapper source +0x400.
    private func syncScaledSnapshot(_ target: inout pa_target_t, param: UInt64, scale: Float) -> (Bool, String) {
        guard gBaseAttackFactors.count == attackFactorIndices.count, param != 0 else { return (true, "skip") }
        let (snap, rcSnap) = modRead64(&target, param + 0x400)
        guard rcSnap == 0, isPtr(snap), !isInGameImage(snap) else { return (true, "no snapshot") }
        let (tgt, rcTgt) = modRead64(&target, param + 0x408)
        guard rcTgt == 0, isPtr(tgt) else {
            return (false, "targetInvalid rc=\(rcTgt) tgt=\(hex(tgt))")
        }
        // Validasi dulu SEBELUM nulis. Object param salah (false positive)
        // bisa punya pointer wrapper ke heap random; nulis ke situ bikin crash.
        let srcChk = snapshotWrapperFacts(&target, snap, label: "src")
        guard srcChk.0 else { return (false, "snapshotInvalid \(srcChk.1)") }
        let tgtChk = snapshotWrapperFacts(&target, tgt, label: "tgt")
        guard tgtChk.0 else { return (false, "targetInvalid \(tgtChk.1)") }
        var curValues: [Float] = []
        for idx in attackFactorIndices {
            guard let cur = readSnapAttr(&target, snap, idx),
                  cur.isFinite, abs(cur) <= maxDamageValue * 2 else {
                return (false, "snapshotInvalid idx=\(idx) read=\(fmt(readSnapAttr(&target, snap, idx)))")
            }
            curValues.append(cur)
        }
        for idx: UInt64 in 6...10 {
            guard let v = readSnapAttr(&target, snap, idx),
                  v.isFinite, abs(v) <= maxDamageValue * 2 else {
                return (false, "snapshotInvalid idx=\(idx) read=\(fmt(readSnapAttr(&target, snap, idx)))")
            }
        }
        var ok = true
        var detail = "sync"
        let attackCap = currentAttackCap()
        let allZero = curValues.allSatisfy { abs($0) <= 0.0001 }
        for (i, idx) in attackFactorIndices.enumerated() {
            let base = gBaseAttackFactors[i]
            let targetVal = min(base * scale, attackCap)
            let cur = curValues[i]
            let tol = max(0.01, abs(targetVal) * 0.005)
            let matchesBase = abs(cur - base) <= max(0.01, abs(base) * 0.01)
            let matchesScaled = abs(cur - targetVal) <= tol
            // Kalau isi snapshot bukan base/scaled dan bukan all-zero, JANGAN
            // tulis sama sekali: kemungkinan besar wrapper-nya object lain.
            if !matchesBase && !matchesScaled && !allZero {
                return (false, "snapshotInvalid idx=\(idx) cur=\(fmt(cur)) base=\(fmt(base)) want=\(fmt(targetVal))")
            }
        }
        for (i, idx) in attackFactorIndices.enumerated() {
            let targetVal = min(gBaseAttackFactors[i] * scale, attackCap)
            let cur = curValues[i]
            let tol = max(0.01, abs(targetVal) * 0.005)
            if abs(cur - targetVal) <= tol { continue }
            let rc = writeSnapAttrRC(&target, snap, idx, targetVal)
            let (back, rcBack) = readSnapAttrRC(&target, snap, idx)
            if rc != 0 || rcBack != 0 || back == nil || abs((back ?? 0) - targetVal) > tol {
                ok = false
                detail += " writeFail idx=\(idx) rc=\(rc) back=\(fmt(back));"
            }
        }
        return (ok, detail)
    }

    // Diagnostic combat: selalu log saat damage ON, termasuk kalau param/src
    // masih 0, supaya kelihatan pointer mana yang belum kebentuk. Kalau sudah
    // aktif, log effective attack, final health loss, multiplier, factor source
    // (1..10), defense target (11..20), dan field wrapper yang dipakai formula.
    private func logCombatDiagnostics(_ target: inout pa_target_t, param: UInt64, pawn: UInt64, detail: String) {
        var key = ""
        var text = ""
        // Jangan bawa daftar reject yang berubah-ubah ke key/log: itu bikin
        // log muncul terus tiap tick dan UI berat. Ringkas cukup sampai scan.
        let compactDetail: String = {
            if let r = detail.range(of: " | rej:") { return String(detail[..<r.lowerBound]) }
            return detail
        }()
        if param == 0 {
            key = "noparam|\(hex(pawn))|\(gAppliedDamageScale)|\(gBaseAttack)"
            text = "combat: param=0 pawn=\(hex(pawn)) \(compactDetail)"
        } else {
            let (src, rcSrc) = modRead64(&target, param + 0x400)
            let (tgt, rcTgt) = modRead64(&target, param + 0x408)
            let effAtk = readDouble(&target, param + 0x650)
            let dmg = readDouble(&target, param + 0x40)
            let mult = readDouble(&target, param + 0x668)
            let phys = readDouble(&target, param + 0x658)
            let p150 = readDouble(&target, param + 0x150)
            let p4c8 = readDouble(&target, param + 0x4c8)
            let p5d0 = readDouble(&target, param + 0x5d0)
            let p630 = readDouble(&target, param + 0x630)
            let p670 = readDouble(&target, param + 0x670)
            let pm628 = modRead32(&target, param + 0x628).0
            let pm1f28 = modRead32(&target, param + 0x1F28).0
            let p218 = readDouble(&target, param + 0x218)
            let p220 = readDouble(&target, param + 0x220)
            var srcFactors: [Float] = []
            var srcMeta: [Float?] = []
            if rcSrc == 0, isPtr(src) {
                for idx: UInt64 in 1...10 {
                    srcFactors.append(readSnapAttr(&target, src, idx) ?? 0)
                }
                for off: UInt64 in [0xC8, 0xCC, 0xD0, 0xD4] {
                    srcMeta.append(readFloat(&target, src + off))
                }
            }
            var tgtFactors: [Float] = []
            var tgtMeta: [Float?] = []
            if rcTgt == 0, isPtr(tgt) {
                for idx: UInt64 in 11...20 {
                    tgtFactors.append(readSnapAttr(&target, tgt, idx) ?? 0)
                }
                for off: UInt64 in [0xC8, 0xCC, 0xD0, 0xD4] {
                    tgtMeta.append(readFloat(&target, tgt + off))
                }
            }
            var tgtDef: Double = 0
            if tgtFactors.count == 10 {
                let f = tgtFactors.map { Double($0) }
                tgtDef = (f[0] * (1 + f[5] * 1e-4)
                          + f[1] * (1 + f[6] * 1e-4)
                          + f[2] * (1 + f[7] * 1e-4)
                          + f[3] * (1 + f[8] * 1e-4)
                          + f[4]) * (1 + f[9] * 1e-4)
            }
            let srcStr = srcFactors.map { String(format: "%.2f", $0) }.joined(separator: ",")
            let tgtStr = tgtFactors.map { String(format: "%.2f", $0) }.joined(separator: ",")
            let srcMetaStr = srcMeta.map { fmt($0) }.joined(separator: ",")
            let tgtMetaStr = tgtMeta.map { fmt($0) }.joined(separator: ",")
            key = "\(hex(param))|\(hex(src))|\(hex(tgt))|\(effAtk ?? -1)|\(dmg ?? -1)|\(mult ?? -1)|\(phys ?? -1)|\(tgtDef)|\(gAppliedDamageScale)"
            text = "combat: param=\(hex(param)) src=\(hex(src)) tgt=\(hex(tgt)) effAtk=\(String(format: "%.2f", effAtk ?? 0)) dmg=\(String(format: "%.2f", dmg ?? 0)) mult=\(String(format: "%.4f", mult ?? 0)) phys=\(String(format: "%.2f", phys ?? 0)) tgtDef=\(String(format: "%.2f", tgtDef)) srcF=[\(srcStr)] tgtF=[\(tgtStr)] srcMeta=[\(srcMetaStr)] tgtMeta=[\(tgtMetaStr)] method=\(pm628) m1f28=\(pm1f28) min218=\(String(format: "%.4f", p218 ?? 0)) min220=\(String(format: "%.4f", p220 ?? 0)) p150=\(String(format: "%.4f", p150 ?? 0)) p4c8=\(String(format: "%.4f", p4c8 ?? 0)) p5d0=\(String(format: "%.4f", p5d0 ?? 0)) p630=\(String(format: "%.4f", p630 ?? 0)) p670=\(String(format: "%.4f", p670 ?? 0)) | \(compactDetail)"
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let minInterval: UInt64 = param == 0 ? 0 : 3_000_000_000
        guard key != lastCombatDiagKey, now &- lastCombatDiagNs >= minInterval else { return }
        lastCombatDiagKey = key
        lastCombatDiagNs = now
        setStatus(text)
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
        // Kalau attrSet pointer sama dan base sudah tersimpan, jangan recapture:
        // nilainya mungkin sudah discale cheat dan malah jadi base baru (inflate).
        if gBaseAttackFactorAttrSet == attrSet,
           gBaseAttack > 0,
           gBaseAttackFactors.count == attackFactorIndices.count,
           gBaseAttackFactorsRaw.count == attackFactorIndices.count {
            return
        }
        _ = captureAttackFactorBase(&target, attrSet: attrSet)
        guard let atk = readAttr(&target, attrSet, slotAttack), atk > 0 else {
            gBaseAttack = 0
            gBaseSnapshotAttack = 0
            gSnapshotAttackValid = false
            return
        }
        gBaseAttack = atk
        let tol = max(1.0, atk * 0.05)
        if snapshot != 0, let snapAtk = readSnapAttr(&target, snapshot, 1) {
            let matchesBase = abs(snapAtk - atk) <= tol
            let scaled = atk * Float(gDamageMultiplier)
            let matchesScaled = abs(snapAtk - scaled) <= max(1.0, atk * 0.10)
            gBaseSnapshotAttack = matchesBase ? snapAtk : atk
            gSnapshotAttackValid = matchesBase || matchesScaled
        } else {
            gBaseSnapshotAttack = atk
            gSnapshotAttackValid = false
        }
    }

    private func applyActiveCheats() {
        guard hasActiveCheat else { return }
        // Selalu park carrier di akhir tick: fake mbuf dilepas dari socket queue
        // sehingga SIGKILL/force-quit saat idle tidak memicu panic sbflush.
        // kread64/kwrite64 akan unpark otomatis saat tick berikutnya.
        defer {
            ds_park_carrier()
            attrCacheSet = 0
            factorCacheSet = 0
        }
        pauseLock.lock()
        let paused = pausedForBackground
        let resetting = targetResetInProgress
        pauseLock.unlock()
        if paused || resetting { return }
        guard let attached = attachGameCached() else { return }
        var target = attached.0
        let base = attached.1
        var pawn: UInt64 = 0
        var attrSet: UInt64 = 0
        var attrDetail = ""
        let now = DispatchTime.now().uptimeNanoseconds
        // Resolve pawn/attrSet tiap 150ms, bukan tiap tick 16ms. Pointer
        // tetap sama selama gameplay; transisi map tetap terdeteksi cepat.
        if cachedResolveValid, now &- cachedResolveAtNs < 150_000_000 {
            pawn = cachedPawn
            attrSet = cachedAttrSet
        } else {
            var resolveErr = "unknown"
            // UGameInstance persisten lintas loading map. Pakai cache GI dulu supaya
            // tidak tergantung GWorld yang bisa invalid saat transisi map.
            if lastGameInstance != 0 {
                let viaGI = modResolvePawnFromGI(&target, base: base, gi: lastGameInstance)
                if let p = viaGI.pawn {
                    pawn = p
                    lastController = viaGI.controller
                } else {
                    resolveErr = "viaGI: \(viaGI.error ?? "unknown")"
                }
            }
            if pawn == 0 {
                let resolved = modResolvePawn(&target, base: base)
                if let p = resolved.pawn {
                    pawn = p
                    lastController = resolved.controller
                    if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
                } else {
                    resolveErr += " | GWorld: \(resolved.error ?? "unknown")"
                    if lastController != 0 {
                        // Fallback kalau GWorld + GI lagi transisi: coba controller terakhir.
                        for off: UInt64 in [0x3E8, 0x3F0] {
                            let (cand, rc) = modRead64(&target, lastController + off)
                            if rc == 0, isPtr(cand) {
                                let (back, rcBack) = modRead64(&target, cand + 0x3D8)
                                let (vt, rcVt) = modRead64(&target, cand)
                                if (rcBack == 0 && back == lastController) || (rcVt == 0 && vt == base + 0xC596130) {
                                    pawn = cand
                                    break
                                }
                            }
                        }
                    }
                    guard pawn != 0 else {
                        cachedResolveValid = false
                        logApplyErrorOnce("pawn belum ketemu saat reapply: \(resolveErr)")
                        return
                    }
                }
            }
            // Timer hanya boleh lewat chain resmi pawn+0xFA0 -> comp+0xD8.
            let attr = resolveAttrSetInfo(&target, pawn: pawn, allowScan: false)
            attrSet = attr.0
            attrDetail = attr.1
            guard attrSet != 0 else {
                cachedResolveValid = false
                pendingPawn = 0
                pendingAttrSet = 0
                pendingSinceNs = 0
                logApplyErrorOnce("attrSet belum ketemu saat reapply pawn=\(hex(pawn)): \(attrDetail)")
                return
            }
            cachedPawn = pawn
            cachedAttrSet = attrSet
            cachedResolveAtNs = now
            cachedResolveValid = true
        }
        loadAttrCaches(&target, attrSet: attrSet)
        if attrCacheSet != attrSet || factorCacheSet != attrSet {
            cachedResolveValid = false
            logApplyErrorOnce("cache attrSet gagal dibaca; re-resolve")
            return
        }
        lastApplyError = ""

        // Transisi loading/endhunt/Adventure bisa bikin pointer pawn/attrSet
        // baru masih setengah jadi. Wajib pointer yang sama stabil 400ms
        // sebelum capture base & menulis cheat.
        if lastPawn != 0, (pawn != lastPawn || attrSet != lastAttrSet) {
            if pendingPawn != pawn || pendingAttrSet != attrSet {
                pendingPawn = pawn
                pendingAttrSet = attrSet
                pendingSinceNs = now
                logApplyErrorOnce("target berubah, tunggu stabil 400ms: pawn=\(hex(pawn)) attrSet=\(hex(attrSet))")
                return
            }
            if now &- pendingSinceNs < 400_000_000 { return }
        }
        pendingPawn = 0
        pendingAttrSet = 0
        pendingSinceNs = 0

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
            var snapForLog: UInt64 = 0
            var paramForLog: UInt64 = 0
            var attackForLog: UInt64 = 0
            if damage2xEnabled {
                gDamageParam = 0
                gAttackComp = 0
                gDamageExtraApplied = false
                clearDamageLayerState()
                let dp = resolveDamageParamInfo(&target, pawn: pawn)
                paramForLog = dp.param
                attackForLog = dp.attackComp
                let snapshot = resolveSnapshot(&target, pawn: pawn)
                snapForLog = snapshot
                captureDamageBase(&target, attrSet: attrSet, snapshot: snapshot)
            }
            let layerPrep = damage2xEnabled ? prepareDamageLayers(&target, pawn: pawn, primaryAttrSet: attrSet) : ""
            let reScale = effectiveDamageScale(for: gDamageMultiplier)
            let reAtk = min(gBaseAttack * reScale, maxDamageValue)
            let baseFactorSum = gBaseAttackFactors.reduce(0, +)
            let rawFactorSum = gBaseAttackFactorsRaw.reduce(0, +)
            let usedFStr = gBaseAttackFactors.map { fmt($0) }.joined(separator: ",")
            let rawFStr = gBaseAttackFactorsRaw.map { fmt($0) }.joined(separator: ",")
            setStatus("[Cheat] reacquire setelah loading: pawn \(hex(oldPawn)) -> \(hex(pawn)), attrSet \(hex(oldAttrSet)) -> \(hex(attrSet)); baseAttack=\(fmt(gBaseAttack)) baseF=[\(usedFStr)] rawF=[\(rawFStr)] fallback=\(gBaseAttackFactorsFallback) rawFactorSum=\(fmt(rawFactorSum)) usedFactorSum=\(fmt(baseFactorSum)) scale=\(fmt(reScale)) scaledAttack=\(fmt(reAtk)) attackComp=\(hex(attackForLog)) param=\(hex(paramForLog)) snapshot=\(hex(snapForLog)) | \(layerPrep); cheat diaktifkan ulang")
        } else if lastPawn == 0 {
            lastPawn = pawn
            lastAttrSet = attrSet
        }

        var writeFailed = false
        if invincibleFlagOn {
            // Perilaku health dari commit ab4b9fe: Health[241] selalu diisi
            // MaxHealth[3] (tetap 100), tidak diubah jadi 9999999. Flags
            // Invincible bikin player tidak mati walau kena hit raksasa.
            ensureHealthOriginals(&target, attrSet: attrSet)
            var flagNow: UInt8 = 0
            let rcReadFlag = pr_read_buf(&target, pawn + 0x260, &flagNow, 1)
            if rcReadFlag != 0 || flagNow != 1 {
                var one: UInt8 = 1
                if pr_write_buf(&target, pawn + 0x260, &one, 1) != 0 { writeFailed = true }
            }
            if writeAttrIfNeeded(&target, attrSet, slotInvincible, 1) != 0 { writeFailed = true }
            if writeAttrIfNeeded(&target, attrSet, slotIsInvincible, 1) != 0 { writeFailed = true }
            if let maxH = readAttr(&target, attrSet, slotMaxHealth), maxH.isFinite, maxH > 0 {
                if writePinnedAttr(&target, attrSet, slotHealth, maxH) != 0 { writeFailed = true }
                if writePinnedAttr(&target, attrSet, slotRedHealth, maxH) != 0 { writeFailed = true }
                // CurHealth[472] adalah current health runtime yang dipakai UI/death.
                // Ikut di-pin supaya bar tidak sempat kosong walau Health[241] sudah 100.
                if writePinnedAttr(&target, attrSet, slotCurHealth, maxH) != 0 { writeFailed = true }
                // Regen tinggi bikin HP yang sempat dikurangi game langsung
                // balik penuh dalam frame yang sama (bar tidak sempat turun).
                if writePinnedAttr(&target, attrSet, slotHealthRegen, 100_000) != 0 { writeFailed = true }
                if writePinnedAttr(&target, attrSet, slotRedHealthRestore, 100_000) != 0 { writeFailed = true }
            } else {
                writeFailed = true
            }
        }

        if unlimitedStaminaEnabled {
            // Tampilan stamina tetap normal (100/100): current selalu
            // disamakan ke max, max-nya tidak diubah jadi 9999.
            ensureStaminaOriginals(&target, attrSet: attrSet)
            let maxSta: Float
            if let v = readAttr(&target, attrSet, slotStaminaMax), v.isFinite, v > 0 {
                maxSta = v
            } else {
                maxSta = 100
            }
            if writePinnedAttr(&target, attrSet, slotStamina, maxSta) != 0 { writeFailed = true }
            if writePinnedAttr(&target, attrSet, slotStaminaForReplication, maxSta) != 0 { writeFailed = true }
            // CurStamina[477]/MaxStamina[541] adalah pasangan runtime UI.
            // Kalau MaxStamina belum terisi, pakai StaminaMax[240].
            let curMax: Float
            if let v = readAttr(&target, attrSet, slotMaxStamina), v.isFinite, v > 0 {
                curMax = v
            } else {
                curMax = maxSta
            }
            if writePinnedAttr(&target, attrSet, slotCurStamina, curMax) != 0 { writeFailed = true }
            if let flyMax = readAttr(&target, attrSet, slotMaxFlyStamina), flyMax.isFinite, flyMax > 0 {
                if writePinnedAttr(&target, attrSet, slotCurFlyStamina, flyMax) != 0 { writeFailed = true }
            }
            // Nolkan konsumsi stamina + regen tinggi supaya game sendiri
            // tidak sempat mengurangi stamina walau di antara tick.
            if writePinnedAttr(&target, attrSet, slotStaminaConsumption, 0) != 0 { writeFailed = true }
            if writePinnedAttr(&target, attrSet, slotStaminaRegen, 100_000) != 0 { writeFailed = true }
        }

        if unlimitedEnergyEnabled {
            ensureEnergyOriginals(&target, attrSet: attrSet)
            for pair in energyPairs {
                guard let maxV = readAttr(&target, attrSet, pair.max), maxV.isFinite, maxV > 0 else { continue }
                if writePinnedAttr(&target, attrSet, pair.cur, maxV) != 0 { writeFailed = true }
            }
            // Recharge tinggi supaya energy yang kepakai action langsung
            // kembali penuh dalam frame yang sama.
            for slot in energyRechargeSlots {
                if writePinnedAttr(&target, attrSet, slot, 100_000) != 0 { writeFailed = true }
            }
        }

        if damage2xEnabled, gBaseAttack > 0 {
            // Combat damage baca factor array snapshot (disalin dari attrSet+0x3F0),
            // jadi scale factor basis/bonus 1..5 plus Attack[1] buat tampilan profil.
            if gBaseAttackFactors.count != attackFactorIndices.count || gBaseAttackFactorAttrSet != attrSet {
                let cap = captureAttackFactorBase(&target, attrSet: attrSet)
                if !cap.0 { writeFailed = true }
            }
            // Capture element di attrSet utama (tanpa scan attrSet kedua di Free Hunt).
            let layerPrep = prepareDamageLayers(&target, pawn: pawn, primaryAttrSet: attrSet)
            if gBaseAttackFactors.count == attackFactorIndices.count {
                let scaledFactors = writeScaledAttackFactors(&target, attrSet: attrSet, multiplier: gDamageMultiplier)
                if !scaledFactors.0 { writeFailed = true }
            }
            let scale = effectiveDamageScale(for: gDamageMultiplier)
            gAppliedDamageScale = scale
            let attackCapNow = currentAttackCap()
            let scaledAttack = min(gBaseAttack * scale, attackCapNow)
            if writeAttrIfNeeded(&target, attrSet, slotAttack, scaledAttack) != 0 { writeFailed = true }
            let elementFactor = elementStatScale(for: gDamageMultiplier)
            let layerWrite = applyDamageLayers(&target, attrSet: attrSet, scale: scale, extraFactor: elementFactor)
            if !layerWrite.0 { writeFailed = true }
            var attrNow = "attrAtkNow=\(fmt(readAttr(&target, attrSet, slotAttack))) attrFNow=["
            for idx: UInt64 in 1...10 {
                attrNow += fmt(readFactor(&target, attrSet, idx))
                if idx < 10 { attrNow += "," }
            }
            attrNow += "] baseFallback=\(gBaseAttackFactorsFallback)"
            let dp = resolveDamageParamInfo(&target, pawn: pawn)
            let sync = syncScaledSnapshot(&target, param: dp.param, scale: scale)
            var combatDetail = attrNow + " | layerPrep=\(layerPrep) | layerWrite=\(layerWrite.1) | " + dp.detail
            if dp.param != 0 {
                combatDetail += " | snapshotSync=\(sync.0 ? "OK" : "FAIL(non-fatal)") \(sync.1)"
                if !sync.0 {
                    // Snapshot tidak valid: buang cache param supaya tick
                    // berikutnya scan ulang cari param yang benar.
                    gDamageParam = 0
                    gAttackComp = 0
                }
            }
            // Sync snapshot gagal TIDAK boleh reset lastAttrSet,
            // supaya baseAttack tidak inflate berulang saat wrapper masih transisi.
            logCombatDiagnostics(&target, param: dp.param, pawn: pawn, detail: combatDetail)
        }

        if writeFailed {
            // Jangan reset lastAttrSet/pending di sini: write gagal sesaat
            // bukan berarti pointer berubah. Reset bikin capture base ulang
            // dan nilai yang sudah discale terbaca sebagai base (inflate).
            // Tick berikutnya tetap resolve fresh; kalau pointer benar-benar
            // pindah, jalur pawnChanged yang akan reacquire base.
            gDamageParam = 0
            gAttackComp = 0
            logApplyErrorOnce("write cheat gagal sesaat; retry tick berikutnya tanpa reset base")
        }
    }

    private func setStatus(_ text: String) {
        // ModMenuView & laramgr sudah menambahkan prefix "[Cheat] "; buang
        // prefix ganda dari caller supaya log tidak jadi "[Cheat] [Cheat]".
        let clean = text.hasPrefix("[Cheat] ") ? String(text.dropFirst(8)) : text
        // Log diringkas: header + baris RESULT saja (atau 1 baris terakhir
        // kalau bukan log step-by-step), supaya tulisan tidak menumpuk.
        let lines = clean.split(separator: "\n").map { String($0) }.filter { !$0.isEmpty }
        var picked: [String] = []
        if let first = lines.first, first.hasPrefix("[") { picked.append(first) }
        for line in lines where line.hasPrefix("RESULT:") {
            if !picked.contains(line) { picked.append(line) }
        }
        if picked.isEmpty { picked = [lines.last ?? clean] }
        let compact = picked.joined(separator: " | ")
        DispatchQueue.main.async { [weak self] in
            self?.status = clean
            self?.logTick += 1
            NotificationCenter.default.post(name: .cheatLog, object: compact)
        }
        laramgr.shared.logmsg("[Cheat] \(compact)")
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
    // Validasi ketat: pointer attrSet yang setengah jadi setelah loading bisa
    // menunjuk objek lain yang kebetulan punya 1 float kecil > 0. Wajib punya
    // MaxHealth, Attack, dan StaminaMax yang masuk akal sekaligus.
    private func attrSetUsability(_ target: inout pa_target_t, _ attrSet: UInt64) -> (Bool, String) {
        guard isPtr(attrSet), !isInGameImage(attrSet) else {
            return (false, "bukan heap ptr valid")
        }
        // attrSet kadang ketemu sama persis dengan alamat pawn saat scan;
        // itu false positive dari loading, jangan dipakai.
        let maxH = readAttr(&target, attrSet, slotMaxHealth)
        guard let maxH, maxH.isFinite, maxH >= 1, maxH <= 100_000_000 else {
            return (false, "MaxHealth=\(fmt(maxH))")
        }
        // Attack[1] bisa sudah discale cheat sampai cap 2.000.000.000;
        // jangan tolak attrSet yang valid cuma karena nilainya sudah besar.
        let atk = readAttr(&target, attrSet, slotAttack)
        guard let atk, atk.isFinite, atk >= 1, atk <= maxDamageValue * 1.01 else {
            return (false, "Attack=\(fmt(atk))")
        }
        let sta = readAttr(&target, attrSet, slotStaminaMax)
        guard let sta, sta.isFinite, sta >= 1, sta <= 10_000_000 else {
            return (false, "StaminaMax=\(fmt(sta))")
        }
        // Factor array sengaja TIDAK diwajibkan di sini: di mode Challenge
        // factor array bisa masih 0 / belum terisi sampai mode siap.
        return (true, "ok maxH=\(fmt(maxH)) atk=\(fmt(atk)) sta=\(fmt(sta))")
    }

    private func attrSetUsable(_ target: inout pa_target_t, _ attrSet: UInt64) -> Bool {
        attrSetUsability(&target, attrSet).0
    }

    private func resolveAttrSetInfo(_ target: inout pa_target_t, pawn: UInt64, allowScan: Bool = true) -> (UInt64, String) {
        var candidates: [(UInt64, String)] = []
        let (comp, rc1) = modRead64(&target, pawn + 0xFA0)
        var detail = "pawn+0xFA0=\(hex(comp)) rc=\(rc1)"
        var compReady = false
        if rc1 == 0, isPtr(comp) {
            compReady = true
            let (a, rc2) = modRead64(&target, comp + 0xD8)
            detail += " -> comp+0xD8=\(hex(a)) rc=\(rc2)"
            if rc2 == 0, isPtr(a), a != pawn { candidates.append((a, "comp+0xD8")) }
        }
        let (a2, rc3) = modRead64(&target, pawn + 0xD8)
        detail += " | pawn+0xD8=\(hex(a2)) rc=\(rc3)"
        if rc3 == 0, isPtr(a2), a2 != pawn, !candidates.contains(where: { $0.0 == a2 }) {
            candidates.append((a2, "pawn+0xD8"))
        }
        var rejectDetail = ""
        for (addr, label) in candidates {
            let chk = attrSetUsability(&target, addr)
            if chk.0 {
                detail += " | PILIH \(label)=\(hex(addr))"
                return (addr, detail)
            }
            if rejectDetail.isEmpty {
                rejectDetail = " ; tolak \(label)=\(hex(addr)) \(chk.1)"
            }
        }
        // Kalau komponen attribute sudah ada tapi attrSet-nya belum siap,
        // JANGAN scan pawn: scan bisa menemukan attrSet lama yang sudah
        // di-replace game saat masuk mode baru. Tunggu retry tick berikutnya.
        if compReady {
            if let first = candidates.first {
                detail += " | kandidat \(first.1)=\(hex(first.0)) belum lolos validasi (tunggu retry)\(rejectDetail)"
            } else {
                detail += " | comp ada tapi comp+0xD8 belum siap (tunggu retry)"
            }
            return (0, detail)
        }
        // Fallback setelah loading: scan pointer fields di pawn buat cari
        // attrSet baru (langsung atau lewat komponen +0xD8). Throttle 100ms
        // supaya timer 16ms tidak scan terus saat game transisi.
        if allowScan {
            lastAttrScanNs = DispatchTime.now().uptimeNanoseconds
            let scanned = scanPawnForAttrSet(&target, pawn: pawn)
            if scanned.0 != 0 {
                detail += " | PILIH \(scanned.1)"
                return (scanned.0, detail)
            }
            detail += " | \(scanned.1)"
        } else {
            detail += " | scan throttle"
        }
        if let first = candidates.first {
            detail += " | kandidat \(first.1)=\(hex(first.0)) belum lolos validasi (tunggu retry)\(rejectDetail)"
        } else {
            detail += " | tidak ada kandidat attrSet"
        }
        return (0, detail)
    }

    private func attrSetLooksReal(_ target: inout pa_target_t, _ attrSet: UInt64) -> Bool {
        attrSetUsable(&target, attrSet)
    }

    private func scanPawnForAttrSet(_ target: inout pa_target_t, pawn: UInt64) -> (UInt64, String) {
        guard pawn != 0 else { return (0, "scan pawn=0") }
        let total = 0x1400
        var off = 0
        while off < total {
            let sz = min(0x400, total - off)
            let (buf, rc) = modReadBulk(&target, pawn + UInt64(off), sz)
            if rc == 0, buf.count == sz {
                var i = 0
                while i + 8 <= sz {
                    let v = readU64LE(buf, i)
                    if isPtr(v) {
                        if v != pawn, attrSetLooksReal(&target, v) {
                            return (v, "scan pawn+\(hex(UInt64(off + i))) direct=\(hex(v))")
                        }
                        let (a, rcA) = modRead64(&target, v + 0xD8)
                        if rcA == 0, isPtr(a), a != pawn, attrSetLooksReal(&target, a) {
                            return (a, "scan pawn+\(hex(UInt64(off + i))) -> +D8=\(hex(a))")
                        }
                    }
                    i += 8
                }
            }
            off += sz
        }
        return (0, "scan pawn tidak ketemu attrSet")
    }

    private func resolveSnapshot(_ target: inout pa_target_t, pawn: UInt64) -> UInt64 {
        resolveSnapshotInfo(&target, pawn: pawn).0
    }

    private func resolveSnapshotInfo(_ target: inout pa_target_t, pawn: UInt64) -> (UInt64, String) {
        let dp = resolveDamageParamInfo(&target, pawn: pawn)
        var detail = "attackComp=\(hex(dp.attackComp)) param=\(hex(dp.param)) [\(dp.detail)]"
        if dp.param != 0 {
            let (snap, rc2) = modRead64(&target, dp.param + 0x400)
            detail += " -> param+0x400=\(hex(snap)) rc=\(rc2)"
            if rc2 == 0, isPtr(snap) { return (snap, detail) }
        }
        return (0, detail)
    }

    // MARK: - Attach

    // Tick 16ms tidak perlu pa_attach_by_pid + find_image_base tiap tick.
    // Cache target 1 detik; kalau proses berubah/reset, cache dibuang.
    private func attachGameCached() -> (pa_target_t, UInt64)? {
        let now = DispatchTime.now().uptimeNanoseconds
        if cachedTargetValid, now &- cachedTargetAtNs < 1_000_000_000 {
            return (cachedTarget, cachedBase)
        }
        guard let (t, b) = attachGame() else {
            cachedTargetValid = false
            return nil
        }
        cachedTarget = t
        cachedBase = b
        cachedTargetAtNs = now
        cachedTargetValid = true
        return (t, b)
    }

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
        gImageBase = base
        gImageSize = size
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
        gImageBase = base
        gImageSize = size
        return (target, base, size, step, nil)
    }

    // Resolve pawn buat toggle manual: utamakan cached GameInstance (tahan
    // loading map), lalu GWorld, lalu controller terakhir kalau transisi.
    private func resolvePawnForToggle(_ target: inout pa_target_t, base: UInt64)
        -> (controller: UInt64, gameInstance: UInt64, pawn: UInt64?, error: String?) {
        var err = ""
        if lastGameInstance != 0 {
            let viaGI = modResolvePawnFromGI(&target, base: base, gi: lastGameInstance)
            if let p = viaGI.pawn {
                return (viaGI.controller, lastGameInstance, p, nil)
            }
            err = "viaGI: \(viaGI.error ?? "unknown")"
        }
        let resolved = modResolvePawn(&target, base: base)
        if let p = resolved.pawn {
            return (resolved.controller, resolved.gameInstance, p, nil)
        }
        let gErr = resolved.error ?? "unknown"
        err = err.isEmpty ? "GWorld: \(gErr)" : "\(err) | GWorld: \(gErr)"
        if lastController != 0 {
            for off: UInt64 in [0x3E8, 0x3F0] {
                let (cand, rc) = modRead64(&target, lastController + off)
                if rc == 0, isPtr(cand) {
                    let (back, rcBack) = modRead64(&target, cand + 0x3D8)
                    let (vt, rcVt) = modRead64(&target, cand)
                    if (rcBack == 0 && back == lastController) || (rcVt == 0 && vt == base + 0xC596130) {
                        return (lastController, lastGameInstance, cand, nil)
                    }
                }
            }
        }
        return (0, lastGameInstance, nil, err)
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

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")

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
            ensureHealthOriginals(&target, attrSet: attrSet)
            let invOld = readAttr(&target, attrSet, slotInvincible)
            let isInvOld = readAttr(&target, attrSet, slotIsInvincible)
            let maxH = readAttr(&target, attrSet, slotMaxHealth)
            let curH = readAttr(&target, attrSet, slotHealth)
            let curRed = readAttr(&target, attrSet, slotRedHealth)
            let curRuntimeH = readAttr(&target, attrSet, slotCurHealth)
            lines.append("step5 nilai awal Invincible[215]=\(fmt(invOld)) IsInvincible[533]=\(fmt(isInvOld)) MaxHealth[3]=\(fmt(maxH)) Health[241]=\(fmt(curH)) RedHealth[242]=\(fmt(curRed)) CurHealth[472]=\(fmt(curRuntimeH))")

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
            let targetHealth = maxH ?? 0
            let rcHealth = targetHealth > 0 ? writeAttrRC(&target, attrSet, slotHealth, targetHealth) : -1
            let backHealth = readAttr(&target, attrSet, slotHealth)
            let rcRed = targetHealth > 0 ? writeAttrRC(&target, attrSet, slotRedHealth, targetHealth) : -1
            let backRed = readAttr(&target, attrSet, slotRedHealth)
            let rcCurH = targetHealth > 0 ? writeAttrRC(&target, attrSet, slotCurHealth, targetHealth) : -1
            let backCurH = readAttr(&target, attrSet, slotCurHealth)
            lines.append("step6 tulis Pawn+0x260=1 rc=\(rcFlag) readback=\(flagBack)")
            lines.append("step7 tulis Invincible[215]=1 rc=\(rcInv) readback=\(fmt(backInv)); IsInvincible[533]=1 rc=\(rcIs) readback=\(fmt(backIs))")
            lines.append("step8 tulis Health[241]=MaxHealth[3]=\(fmt(targetHealth)) rc=\(rcHealth) readback=\(fmt(backHealth)); RedHealth[242]=\(fmt(targetHealth)) rc=\(rcRed) readback=\(fmt(backRed)); CurHealth[472]=\(fmt(targetHealth)) rc=\(rcCurH) readback=\(fmt(backCurH)) (MaxHealth tidak diubah, tampilan tetap 100)")

            invincibleOriginal = current
            invincibleAttrOriginal = invOld
            isInvincibleAttrOriginal = isInvOld
            maxHealthOriginal = maxH
            healthOriginal = curH
            invincibleFlagOn = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let healthTol = max(0.01, abs(targetHealth) * 0.005)
            let ok = rcFlag == 0 && flagBack == 1 && rcInv == 0 && rcIs == 0 && (backInv ?? 0) > 0 && (backIs ?? 0) > 0 && targetHealth > 0 && rcHealth == 0 && backHealth != nil && abs((backHealth ?? 0) - targetHealth) <= healthTol && rcRed == 0 && backRed != nil && abs((backRed ?? 0) - targetHealth) <= healthTol && rcCurH == 0 && backCurH != nil && abs((backCurH ?? 0) - targetHealth) <= healthTol
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Invincible ON (Pawn+0x260=1, Invincible[215]/IsInvincible[533]=1, Health[241]/RedHealth[242]/CurHealth[472]=MaxHealth[3]=\(fmt(targetHealth)) tiap 16ms, tampilan tetap 100, tidak mati)")
        } else {
            if healthOrigAttrSet == attrSet {
                if let o = healthRegenOriginal { writeAttr(&target, attrSet, slotHealthRegen, o) }
                if let o = redHealthRestoreOriginal { writeAttr(&target, attrSet, slotRedHealthRestore, o) }
            }
            healthOrigAttrSet = 0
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
            let curMax = readAttr(&target, attrSet, slotMaxHealth)
            let curHealth = readAttr(&target, attrSet, slotHealth)
            let curRed = readAttr(&target, attrSet, slotRedHealth)
            let curRuntimeH = readAttr(&target, attrSet, slotCurHealth)
            lines.append("step5 restore Pawn+0x260=\(restore) rc=\(rcFlag) readback=\(flagBack)")
            lines.append("step6 restore Invincible[215]=\(fmt(backInv)) IsInvincible[533]=\(fmt(backIs))")
            lines.append("step7 MaxHealth[3]=\(fmt(curMax)) Health[241]=\(fmt(curHealth)) RedHealth[242]=\(fmt(curRed)) CurHealth[472]=\(fmt(curRuntimeH)) dibiarkan (HP tetap, tidak di-reset saat OFF)")
            invincibleFlagOn = false
            let ok = rcFlag == 0 && flagBack == restore
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Invincible OFF (HP tidak di-reset)")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleUnlimitedStamina() {
        var lines: [String] = []
        let turningOn = !unlimitedStaminaEnabled
        lines.append("[Stamina Tak Habis \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")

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
        let curRuntime = readAttr(&target, attrSet, slotCurStamina)
        let maxRuntime = readAttr(&target, attrSet, slotMaxStamina)
        let targetSta: Float = (maxV?.isFinite == true && (maxV ?? 0) > 0) ? (maxV ?? 100) : 100
        let targetCurSta: Float = (maxRuntime?.isFinite == true && (maxRuntime ?? 0) > 0) ? (maxRuntime ?? targetSta) : targetSta
        lines.append("step4 baca awal Stamina[322]=\(fmt(cur)) StaminaMax[240]=\(fmt(maxV)) CurStamina[477]=\(fmt(curRuntime)) MaxStamina[541]=\(fmt(maxRuntime)) target tampilan=\(fmt(targetSta))/\(fmt(targetCurSta))")

        if turningOn {
            ensureStaminaOriginals(&target, attrSet: attrSet)
            let rcSta = writeAttrRC(&target, attrSet, slotStamina, targetSta)
            let backSta = readAttr(&target, attrSet, slotStamina)
            let rcCur = writeAttrRC(&target, attrSet, slotCurStamina, targetCurSta)
            let backCur = readAttr(&target, attrSet, slotCurStamina)
            _ = writeAttrRC(&target, attrSet, slotStaminaForReplication, targetSta)
            _ = writeAttrRC(&target, attrSet, slotStaminaConsumption, 0)
            _ = writeAttrRC(&target, attrSet, slotStaminaRegen, 100_000)
            if let flyMax = readAttr(&target, attrSet, slotMaxFlyStamina), flyMax.isFinite, flyMax > 0 {
                _ = writeAttrRC(&target, attrSet, slotCurFlyStamina, flyMax)
            }
            lines.append("step5 tulis Stamina[322]=\(fmt(targetSta)) rc=\(rcSta) readback=\(fmt(backSta)); CurStamina[477]=\(fmt(targetCurSta)) rc=\(rcCur) readback=\(fmt(backCur)) (max tidak diubah)")
            unlimitedStaminaEnabled = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let tolSta = max(0.01, abs(targetSta) * 0.005)
            let tolCur = max(0.01, abs(targetCurSta) * 0.005)
            let ok = rcSta == 0 && backSta != nil && abs((backSta ?? 0) - targetSta) <= tolSta && rcCur == 0 && backCur != nil && abs((backCur ?? 0) - targetCurSta) <= tolCur
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Stamina Tak Habis ON (Stamina[322]/CurStamina[477]=\(fmt(targetSta))/\(fmt(targetCurSta)) tiap 16ms, tampilan tetap normal)")
        } else {
            if staminaOrigAttrSet == attrSet {
                if let o = staminaConsumptionOriginal { writeAttr(&target, attrSet, slotStaminaConsumption, o) }
                if let o = staminaRegenOriginal { writeAttr(&target, attrSet, slotStaminaRegen, o) }
            }
            staminaOrigAttrSet = 0
            unlimitedStaminaEnabled = false
            lines.append("step5 timer 16ms dihentikan; Stamina kembali dikelola game")
            lines.append("RESULT: BERHASIL - Stamina Tak Habis OFF")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleUnlimitedEnergy() {
        var lines: [String] = []
        let turningOn = !unlimitedEnergyEnabled
        lines.append("[Energy Tak Terbatas \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")

        let attr = resolveAttrSetInfo(&target, pawn: pawn)
        let attrSet = attr.0
        lines.append("step3 attrSet \(attr.1)")
        guard attrSet != 0 else {
            lines.append("RESULT: GAGAL - attrSet tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }

        lines.append("step4 scan energy current/max di attrSet utama")
        if turningOn {
            ensureEnergyOriginals(&target, attrSet: attrSet)
            for slot in energyRechargeSlots {
                _ = writeAttrRC(&target, attrSet, slot, 100_000)
            }
            var wrote = 0
            var skipped = 0
            var failed = 0
            for pair in energyPairs {
                let cur = readAttr(&target, attrSet, pair.cur)
                let maxV = readAttr(&target, attrSet, pair.max)
                guard let maxV, maxV.isFinite, maxV > 0 else {
                    skipped += 1
                    lines.append("skip \(pair.name): cur[\(pair.cur)]=\(fmt(cur)) max[\(pair.max)]=\(fmt(maxV))")
                    continue
                }
                let rc = writeAttrRC(&target, attrSet, pair.cur, maxV)
                let back = readAttr(&target, attrSet, pair.cur)
                let tol = max(0.01, abs(maxV) * 0.005)
                let good = rc == 0 && back != nil && abs((back ?? 0) - maxV) <= tol
                if good { wrote += 1 } else { failed += 1 }
                lines.append("\(pair.name): cur[\(pair.cur)] \(fmt(cur)) -> max[\(pair.max)] \(fmt(maxV)) rc=\(rc) readback=\(fmt(back)) \(good ? "OK" : "GAGAL")")
            }
            unlimitedEnergyEnabled = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let ok = failed == 0 && wrote > 0
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Energy ON (wrote=\(wrote) skip=\(skipped) gagal=\(failed); current=max tiap 16ms)")
        } else {
            if energyOrigAttrSet == attrSet {
                for slot in energyRechargeSlots {
                    if let o = energyRechargeOriginals[slot] { writeAttr(&target, attrSet, slot, o) }
                }
            }
            energyOrigAttrSet = 0
            unlimitedEnergyEnabled = false
            lines.append("step5 timer 16ms dihentikan; Energy kembali dikelola game")
            lines.append("RESULT: BERHASIL - Energy OFF")
        }
        setStatus(lines.joined(separator: "\n"))
    }

    private func applyDamageMultiplierChange(from oldMultiplier: Int, to newMultiplier: Int) {
        var lines: [String] = []
        lines.append("[Damage x\(newMultiplier) ganti saat ON (sebelumnya x\(oldMultiplier))]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")

        let attr = resolveAttrSetInfo(&target, pawn: pawn)
        let attrSet = attr.0
        lines.append("step3 attrSet \(attr.1)")
        guard attrSet != 0 else {
            lines.append("RESULT: GAGAL - attrSet tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }

        let currentAtk = readAttr(&target, attrSet, slotAttack)
        lines.append("step4 baca Attack[1] sekarang=\(fmt(currentAtk)) base tersimpan=\(fmt(gBaseAttack))")
        if gBaseAttack <= 0 {
            if let currentAtk, currentAtk > 0 {
                let oldScale = gAppliedDamageScale > 0 ? gAppliedDamageScale : Float(max(1, oldMultiplier))
                gBaseAttack = currentAtk / oldScale
                lines.append("step4b base Attack dipulihkan dari Attack sekarang / scale \(fmt(oldScale))=\(fmt(gBaseAttack))")
            } else {
                lines.append("RESULT: GAGAL - base Attack tidak tersedia")
                setStatus(lines.joined(separator: "\n"))
                return
            }
        }
        if gBaseAttackFactors.count != attackFactorIndices.count || gBaseAttackFactorAttrSet != attrSet {
            let cap = captureAttackFactorBase(&target, attrSet: attrSet)
            lines.append("step4c capture factor array baru: \(cap.0 ? "OK" : "GAGAL") \(cap.1)")
            if !cap.0 {
                lines.append("RESULT: GAGAL - factor array Attack[1..5] tidak terbaca")
                setStatus(lines.joined(separator: "\n"))
                return
            }
        }
        lastCombatDiagKey = ""
        let layerPrep = prepareDamageLayers(&target, pawn: pawn, primaryAttrSet: attrSet)
        lines.append("step4d layer element: \(layerPrep)")

        let factorWrite = writeScaledAttackFactors(&target, attrSet: attrSet, multiplier: newMultiplier)
        lines.append("step5 tulis factor array \(factorWrite.1)")

        let scale = effectiveDamageScale(for: newMultiplier)
        gAppliedDamageScale = scale
        let attackCapNow = currentAttackCap()
        let targetAttack = min(gBaseAttack * scale, attackCapNow)
        let rcAttr = writeAttrRC(&target, attrSet, slotAttack, targetAttack)
        let backAttr = readAttr(&target, attrSet, slotAttack)
        lines.append("step6 tulis attrSet Attack[1]=\(fmt(gBaseAttack)) x scale \(fmt(scale)) = \(fmt(targetAttack)) (cap \(fmt(attackCapNow)), extraBudget=\(fmt(gExtraFactorBudget))) rc=\(rcAttr) readback=\(fmt(backAttr))")

        let elementFactor = elementStatScale(for: newMultiplier)
        let layerWrite = applyDamageLayers(&target, attrSet: attrSet, scale: scale, extraFactor: elementFactor)
        lines.append("step6c tulis layer element x\(fmt(elementFactor)): \(layerWrite.0 ? "OK" : "GAGAL") \(layerWrite.1)")

        lastPawn = pawn
        lastAttrSet = attrSet
        if !(rcAttr == 0 && factorWrite.0 && layerWrite.0) {
            lines.append("step6b write gagal sesaat; timer akan reassert tanpa reset base")
        }
        let tol = max(1.0, targetAttack * 0.05)
        let attrOk = rcAttr == 0 && backAttr != nil && abs((backAttr ?? 0) - targetAttack) <= tol
        let ok = attrOk && factorWrite.0 && layerWrite.0
        lines.append("step7 timer 16ms reassert factor array + attrSet Attack[1]=base x scale \(fmt(scale)) (cap \(fmt(attackCapNow))) + element x\(fmt(elementFactor))")
        lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Damage x\(newMultiplier) ON (Attack[1] \(fmt(gBaseAttack)) -> \(fmt(targetAttack)), factor + element attr utama ikut discale, cap <= \(fmt(maxDamageValue)))")
        setStatus(lines.joined(separator: "\n"))
    }

    private func toggleDamage2x() {
        var lines: [String] = []
        let turningOn = !damage2xEnabled
        let multiplier = gDamageMultiplier
        lastCombatDiagKey = ""
        lines.append("[Damage x\(multiplier) \(turningOn ? "ON" : "OFF")]")

        let attached = attachGameDetailed()
        lines.append("step1 \(attached.step)")
        if let err = attached.error {
            lines.append("RESULT: GAGAL - \(err)")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        var target = attached.target
        let base = attached.base

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")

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
        let snapAtk = snapshot != 0 ? readSnapAttr(&target, snapshot, 1) : nil
        var factorDetail = ""
        for idx in attackFactorIndices {
            factorDetail += "F\(idx)=\(fmt(readFactor(&target, attrSet, idx))) "
        }
        var snapFactorDetail = ""
        if snapshot != 0 {
            for idx in attackFactorIndices {
                snapFactorDetail += "SF\(idx)=\(fmt(readSnapAttr(&target, snapshot, idx))) "
            }
            snapFactorDetail += "SF40=\(fmt(readSnapAttr(&target, snapshot, 40))) SF41=\(fmt(readSnapAttr(&target, snapshot, 41))) SF42=\(fmt(readSnapAttr(&target, snapshot, 42))) SF43=\(fmt(readSnapAttr(&target, snapshot, 43)))"
        } else {
            snapFactorDetail = "snapshot belum ada"
        }
        lines.append("step5 baca Attack[1] attrSet=\(fmt(atk)) snapshotF1=\(fmt(snapAtk)); factorAttrSet: \(factorDetail); factorSnapshot: \(snapFactorDetail)")

        if turningOn {
            guard let atk, atk > 0 else {
                lines.append("RESULT: GAGAL - Attack[1] tidak terbaca / <= 0")
                setStatus(lines.joined(separator: "\n"))
                return
            }
            let cap = captureAttackFactorBase(&target, attrSet: attrSet)
            lines.append("step6 capture factor array basis/bonus: \(cap.0 ? "OK" : "GAGAL") \(cap.1)")
            guard cap.0 else {
                lines.append("RESULT: GAGAL - factor array attrSet+0x3F0 tidak terbaca")
                setStatus(lines.joined(separator: "\n"))
                return
            }
            gBaseAttack = atk
            gBaseSnapshotAttack = (snapAtk ?? 0) > 0 ? (snapAtk ?? atk) : atk
            clearDamageLayerState()
            let layerPrep = prepareDamageLayers(&target, pawn: pawn, primaryAttrSet: attrSet)
            lines.append("step6b layer element: \(layerPrep)")
            let scale = effectiveDamageScale(for: multiplier)
            gAppliedDamageScale = scale
            let attackCapNow = currentAttackCap()
            let scaledAtk = min(atk * scale, attackCapNow)
            let snapMatchesBase = snapAtk != nil && abs((snapAtk ?? 0) - atk) <= max(1.0, atk * 0.05)
            let snapMatchesScaled = snapAtk != nil && abs((snapAtk ?? 0) - scaledAtk) <= max(1.0, scaledAtk * 0.10)
            gSnapshotAttackValid = snapshot != 0 && (snapMatchesBase || snapMatchesScaled)

            let factorWrite = writeScaledAttackFactors(&target, attrSet: attrSet, multiplier: multiplier)
            lines.append("step7 tulis factor array basis/bonus x\(multiplier): \(factorWrite.0 ? "OK" : "GAGAL") \(factorWrite.1)")

            let rcAttr = writeAttrRC(&target, attrSet, slotAttack, scaledAtk)
            let backAttr = readAttr(&target, attrSet, slotAttack)
            lines.append("step8 tulis attrSet Attack[1]=\(fmt(atk)) x scale \(fmt(scale)) = \(fmt(scaledAtk)) (cap \(fmt(attackCapNow)), extraBudget=\(fmt(gExtraFactorBudget))) rc=\(rcAttr) readback=\(fmt(backAttr))")

            let elementFactor = elementStatScale(for: multiplier)
            let layerWrite = applyDamageLayers(&target, attrSet: attrSet, scale: scale, extraFactor: elementFactor)
            lines.append("step8b tulis layer element x\(fmt(elementFactor)): \(layerWrite.0 ? "OK" : "GAGAL") \(layerWrite.1)")

            damage2xEnabled = true
            lastPawn = pawn
            lastAttrSet = attrSet
            let tol = max(1.0, scaledAtk * 0.05)
            let attrOk = rcAttr == 0 && backAttr != nil && abs((backAttr ?? 0) - scaledAtk) <= tol
            let ok = attrOk && factorWrite.0 && layerWrite.0
            lines.append("step9 timer 16ms akan reassert factor array basis/bonus + attrSet Attack[1]=base x scale \(fmt(scale)) (cap \(fmt(attackCapNow))) + element x\(fmt(elementFactor)) (tanpa scan attrSet kedua)")
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Damage x\(multiplier) ON (factor combat + Attack[1] \(fmt(atk)) -> \(fmt(scaledAtk)) + element attr utama, cap <= \(fmt(maxDamageValue)))")
        } else {
            let baseAtk = gBaseAttack > 0 ? gBaseAttack : (atk ?? 0)
            let factorRestore = restoreAttackFactors(&target, attrSet: attrSet)
            lines.append("step6 restore factor array basis/bonus: \(factorRestore.0 ? "OK" : "GAGAL") \(factorRestore.1)")
            let rcAttr = writeAttrRC(&target, attrSet, slotAttack, baseAtk)
            let backAttr = readAttr(&target, attrSet, slotAttack)
            lines.append("step7 restore attrSet Attack[1]=\(fmt(baseAtk)) rc=\(rcAttr) readback=\(fmt(backAttr))")
            let snapRestore = restoreSnapshotFactors(&target, snapshot: snapshot)
            lines.append("step8 restore factor snapshot source: \(snapRestore.0 ? "OK" : "GAGAL/skip") \(snapRestore.1)")
            let layerRestore = restoreDamageLayers(&target, attrSet: attrSet)
            lines.append("step8b restore layer element: \(layerRestore.0 ? "OK" : "GAGAL") \(layerRestore.1)")

            damage2xEnabled = false
            gSnapshotAttackValid = false
            gBaseAttackFactors = []
            gBaseAttackFactorsRaw = []
            gBaseAttackPctFactors = []
            gBaseAttackFactorAttrSet = 0
            gBaseAttackFactorsFallback = false
            gAppliedDamageScale = 1
            gDamageParam = 0
            gAttackComp = 0
            lastDamageScanNs = 0
            clearDamageLayerState()
            let ok = rcAttr == 0 && factorRestore.0 && layerRestore.0
            lines.append("RESULT: \(ok ? "BERHASIL" : "GAGAL") - Damage x\(multiplier) OFF (factor array + Attack[1] + snapshot + element attr dipulihkan)")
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

        let resolved = resolvePawnForToggle(&target, base: base)
        guard let pawn = resolved.pawn else {
            lines.append("step2 resolve pawn GAGAL: \(resolved.error ?? "unknown")")
            lines.append("RESULT: GAGAL - pawn tidak ketemu")
            setStatus(lines.joined(separator: "\n"))
            return
        }
        lastController = resolved.controller
        if resolved.gameInstance != 0 { lastGameInstance = resolved.gameInstance }
        lines.append("step2 pawn controller=\(hex(resolved.controller)) gameInstance=\(hex(resolved.gameInstance)) pawn=\(hex(pawn))")
        lines.append("step3 offset posisi player & marker masih pending (belum ditulis)")
        teleportEnabled = turningOn
        lines.append("RESULT: PENDING - Teleport \(turningOn ? "ON" : "OFF") (offset marker belum resolve)")
        setStatus(lines.joined(separator: "\n"))
    }
}

extension Notification.Name {
    static let cheatLog = Notification.Name("lara.cheat.log")
}
