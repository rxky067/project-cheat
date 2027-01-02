import SwiftUI
import Foundation
import Combine

struct ModPatch: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var module: String = "main"
    var offset: String
    var type: String = "u32"
    var onValue: String
    var offValue: String = ""
}

final class ModMenuStore: ObservableObject {
    static let shared = ModMenuStore()

    private let defaultsKey = "projectCheat.modMenu.v1"

    @Published var mods: [ModPatch] = [] {
        didSet { save() }
    }
    @Published var enabled: Set<UUID> = []
    var originals: [String: [UInt8]] = [:]
    private var lastProc: UInt64 = 0

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([ModPatch].self, from: data) {
            mods = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(mods) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    // Original bytes belong to one process image. A respawned game invalidates
    // both captured originals and toggle state.
    func syncRuntime(proc: UInt64) {
        guard lastProc != proc else { return }
        lastProc = proc
        originals.removeAll()
        if !enabled.isEmpty { enabled = [] }
    }
}

struct ModMenuView: View {
    let pid: Int32
    let expectedProc: UInt64
    @Binding var log: String
    let onTargetLost: () -> Void

    @ObservedObject private var store = ModMenuStore.shared
    @ObservedObject private var cheat = CheatController.shared
    @State private var isBusy = false
    @AppStorage("autoClearLog") private var autoClearLog = true
    @State private var showAdd = false
    @State private var name = ""
    @State private var module = "main"
    @State private var offset = "0x0"
    @State private var type = "u32"
    @State private var onValue = "0x1"
    @State private var offValue = ""

    private let types = ["u8", "u16", "u32", "u64", "f32", "f64"]
    var body: some View {
        GroupBox(label: Label("Mod Menu", systemImage: "slider.horizontal.3")) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Aktif setelah anogs bypass. Offset relatif ke base module; toggle ON menulis value, toggle OFF mengembalikan byte asli.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if store.mods.isEmpty {
                    Text("Belum ada mod. Tambah patch dari offset binary game.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(store.mods) { mod in
                        HStack(alignment: .top, spacing: 8) {
                            Toggle(isOn: toggleBinding(for: mod)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mod.name)
                                    Text("\(mod.module) @ \(mod.offset) • \(mod.type) = \(mod.onValue)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .disabled(isBusy)

                            if !store.enabled.contains(mod.id) {
                                Button(role: .destructive) {
                                    store.mods.removeAll { $0.id == mod.id }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(isBusy)
                            }
                        }
                    }
                }

                Toggle(isOn: Binding(
                    get: { cheat.invincibleOn },
                    set: { newValue in
                        if newValue != cheat.invincibleOn {
                            cheat.directToggle(1, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invincible (Pawn+0x260 = 1)")
                        Text("Pawn+260=1, Invincible[215]/IsInvincible[533]=1, Health[241]/RedHealth[242]/CurHealth[472]=MaxHealth[3] (tampilan tetap 100) tiap 16ms, tidak mati.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Toggle(isOn: Binding(
                    get: { cheat.unlimitedStaminaOn },
                    set: { newValue in
                        if newValue != cheat.unlimitedStaminaOn {
                            cheat.directToggle(4, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stamina Tak Habis")
                        Text("Stamina[322] dan CurStamina[477] selalu diisi max-nya (StaminaMax[240]/MaxStamina[541]) tiap 16ms; tampilan tetap normal (100/100), max tidak diubah.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Toggle(isOn: Binding(
                    get: { cheat.unlimitedEnergyOn },
                    set: { newValue in
                        if newValue != cheat.unlimitedEnergyOn {
                            cheat.directToggle(7, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Energy Tak Terbatas")
                        Text("Current energy (CommonCombat/Ultimate/weapon/CombineSkill/BowExtraEnergy) disamakan ke max-nya tiap 16ms, bukan stamina.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Toggle(isOn: Binding(
                    get: { cheat.damage2xOn },
                    set: { newValue in
                        if newValue != cheat.damage2xOn {
                            cheat.directToggle(5, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Damage x\(cheat.damageMultiplier)")
                        Text("Factor combat F1–F5 + Attack[1] dikali \(cheat.damageMultiplier) tiap 16ms, effective attack cap ≤ 1.000.000.000 biar final damage ≤ 2.000.000.000; element damage (5 elemen) ikut naik maks 100x di attrSet utama (tanpa scan attrSet kedua).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Picker("Multiplier damage", selection: Binding(
                    get: { cheat.damageMultiplier },
                    set: { newValue in
                        if newValue != cheat.damageMultiplier {
                            cheat.setDamageMultiplier(newValue, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    ForEach(CheatController.damageMultiplierOptions, id: \.self) { value in
                        Text("x\(value)").tag(value)
                    }
                }
                .pickerStyle(.menu)
                .disabled(isBusy)

                Toggle(isOn: Binding(
                    get: { cheat.teleportOn },
                    set: { newValue in
                        if newValue != cheat.teleportOn {
                            cheat.directToggle(6, pid: pid, expectedProc: expectedProc)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Teleport ke Marker")
                        Text("Offset marker masih pending.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Divider()

                Button {
                    debugPlayerChain()
                } label: {
                    Label("Debug Pointer Player", systemImage: "scope")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button {
                    #if targetEnvironment(macCatalyst)
                    NSPasteboard.general.setString(log, forType: .string)
                    #else
                    UIPasteboard.general.string = log
                    #endif
                    appendLog("log: di-copy ke clipboard")
                } label: {
                    Label("Copy Log", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Toggle(isOn: $autoClearLog) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto Clear Log")
                        Text("Log dibersihkan otomatis kalau sudah terlalu panjang (hemat memori/CPU).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Button {
                    showAdd.toggle()
                } label: {
                    Label(showAdd ? "Tutup Form" : "Tambah Mod", systemImage: showAdd ? "xmark" : "plus")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                if showAdd {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Nama mod (contoh: Infinite HP)", text: $name)
                            .textFieldStyle(.roundedBorder)
                        Picker("Module", selection: $module) {
                            Text("Main (MHMobile-IOS-Shipping)").tag("main")
                            Text("Anogs").tag("anogs")
                        }
                        .pickerStyle(.menu)
                        TextField("Offset hex (contoh: 0x1A2B3C)", text: $offset)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Picker("Type", selection: $type) {
                            ForEach(types, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        TextField(type == "f32" || type == "f64" ? "Nilai ON (contoh: 9999.0)" : "Nilai ON (contoh: 0x3F800000 atau 100)",
                                  text: $onValue)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Nilai OFF opsional (kosong = restore byte asli)", text: $offValue)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("Simpan Mod", action: addMod)
                            .buttonStyle(.borderedProminent)
                            .disabled(isBusy)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 4)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cheatLog)) { note in
            if let text = note.object as? String {
                for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                    appendLog("[Cheat] \(line)")
                }
            }
        }
        .onAppear {
            store.syncRuntime(proc: expectedProc)
            cheat.syncTarget(pid: pid, expectedProc: expectedProc)
        }
        .onChange(of: expectedProc) { newProc in
            store.syncRuntime(proc: newProc)
            cheat.syncTarget(pid: pid, expectedProc: newProc)
        }

    }

    private static let invincibleId = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func setInvincible(_ on: Bool) {
        guard !isBusy else { return }
        let targetPid = pid
        let expected = expectedProc
        let key = "\(pid)-\(expectedProc)-invincible260"
        let storedOriginal = store.originals[key]
        if !on && storedOriginal == nil {
            appendLog("invincible: original byte tidak tersedia; toggle ON lagi")
            return
        }
        let moduleName = "MHMobile-IOS-Shipping"
        isBusy = true
        appendLog("invincible: attach pid=\(targetPid) …")
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ds_park_carrier() }
            var target = pa_target_t()
            let rcAttach = pa_attach_by_pid(targetPid, &target)
            guard rcAttach == 0 else {
                if rcAttach == -3 {
                    self.targetLost("invincible: PID \(targetPid) sudah tidak ada (game restart/tertutup). Tekan Attach lalu Patch Anogs lagi.")
                } else {
                    self.finish("invincible: attach failed rc=\(rcAttach)")
                }
                return
            }
            guard target.proc == expected else {
                self.targetLost("invincible: target pid/proc berubah (game restart); tekan Attach lalu Patch Anogs lagi")
                return
            }

            var base: UInt64 = 0
            var size: UInt64 = 0
            let rcFind = moduleName.withCString { cname in
                pr_find_image_base(&target, cname, &base, &size)
            }
            guard rcFind == 0, base != 0 else {
                self.finish("invincible: module \(moduleName) tidak ditemukan rc=\(rcFind)")
                return
            }

            let resolved = modResolvePawn(&target, base: base)
            guard let pawn = resolved.pawn else {
                self.finish("invincible: gagal resolve Pawn: \(resolved.error ?? "unknown")")
                return
            }
            func hx(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
            let flagAddr = pawn + 0x260

            if on {
                var original: UInt8 = 0
                let rcRead = pr_read_buf(&target, flagAddr, &original, 1)
                guard rcRead == 0 else {
                    self.finish("invincible: gagal baca original @\(hx(flagAddr)) rc=\(rcRead)")
                    return
                }
                var one: UInt8 = 1
                let rcWrite = pr_write_buf(&target, flagAddr, &one, 1)
                var readback: UInt8 = 0
                let rcCheck = pr_read_buf(&target, flagAddr, &readback, 1)
                guard rcWrite == 0 else {
                    self.finish("invincible: gagal write @\(hx(flagAddr)) rc=\(rcWrite)")
                    return
                }
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.store.originals[key] = [original]
                    var next = self.store.enabled
                    next.insert(Self.invincibleId)
                    self.store.enabled = next
                    self.appendLog("invincible ON pawn=\(hx(pawn)) @\(hx(flagAddr)) orig=\(original) verify=\(readback) rc=\(rcCheck) \(rcCheck == 0 && readback == 1 ? "MATCH" : "MISMATCH")")
                }
            } else {
                let original = storedOriginal!
                let rcWrite = original.withUnsafeBytes { raw in
                    pr_write_buf(&target, flagAddr, raw.baseAddress!, 1)
                }
                var readback: UInt8 = 0
                let rcCheck = pr_read_buf(&target, flagAddr, &readback, 1)
                guard rcWrite == 0 else {
                    self.finish("invincible: gagal restore @\(hx(flagAddr)) rc=\(rcWrite)")
                    return
                }
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.store.originals.removeValue(forKey: key)
                    var next = self.store.enabled
                    next.remove(Self.invincibleId)
                    self.store.enabled = next
                    self.appendLog("invincible OFF pawn=\(hx(pawn)) @\(hx(flagAddr)) restore=\(original[0]) verify=\(readback) rc=\(rcCheck) \(rcCheck == 0 && readback == original[0] ? "MATCH" : "MISMATCH")")
                }
            }
        }
    }

    private func toggleBinding(for mod: ModPatch) -> Binding<Bool> {
        Binding(
            get: { store.enabled.contains(mod.id) },
            set: { newValue in setEnabled(mod, newValue) }
        )
    }

    private func addMod() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            appendLog("mod: nama mod wajib diisi")
            return
        }
        guard let off = Self.parseOffset(offset), Self.typeWidth(type) != nil else {
            appendLog("mod: offset tidak valid (pakai hex, contoh 0x1234)")
            return
        }
        guard Self.encodeValue(onValue, type: type) != nil else {
            appendLog("mod: nilai ON tidak valid untuk tipe \(type)")
            return
        }
        let trimmedOff = offValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOff.isEmpty && Self.encodeValue(trimmedOff, type: type) == nil {
            appendLog("mod: nilai OFF tidak valid untuk tipe \(type)")
            return
        }

        store.mods.append(ModPatch(
            name: trimmedName,
            module: module,
            offset: "0x" + String(off, radix: 16),
            type: type,
            onValue: onValue.trimmingCharacters(in: .whitespacesAndNewlines),
            offValue: trimmedOff
        ))
        name = ""
        offset = "0x0"
        onValue = "0x1"
        offValue = ""
        showAdd = false
        appendLog("mod: '\(trimmedName)' ditambahkan")
    }

    private func setEnabled(_ patch: ModPatch, _ on: Bool) {
        guard !isBusy else { return }
        guard let off = Self.parseOffset(patch.offset),
              let width = Self.typeWidth(patch.type) else {
            appendLog("mod: definisi '\(patch.name)' tidak valid")
            return
        }
        guard let onBytes = Self.encodeValue(patch.onValue, type: patch.type),
              onBytes.count == width else {
            appendLog("mod: nilai ON '\(patch.name)' tidak valid")
            return
        }

        let trimmedOff = patch.offValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var offBytes: [UInt8]?
        if !on {
            if !trimmedOff.isEmpty {
                guard let parsed = Self.encodeValue(trimmedOff, type: patch.type),
                      parsed.count == width else {
                    appendLog("mod: nilai OFF '\(patch.name)' tidak valid")
                    return
                }
                offBytes = parsed
            }
        }

        let key = originalKey(pid: pid, patch: patch)
        let storedOriginal = store.originals[key]
        if !on && offBytes == nil && storedOriginal == nil {
            appendLog("mod: original bytes '\(patch.name)' tidak tersedia; re-attach lalu toggle ON lagi")
            return
        }

        let targetPid = pid
        let expected = expectedProc
        let moduleName = patch.module == "anogs" ? "anogs" : "MHMobile-IOS-Shipping"
        let bytesToWrite = on ? onBytes : (offBytes ?? storedOriginal!)
        let patchName = patch.name
        let patchId = patch.id

        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ds_park_carrier() }
            var target = pa_target_t()
            let rcAttach = pa_attach_by_pid(targetPid, &target)
            guard rcAttach == 0 else {
                if rcAttach == -3 {
                    self.targetLost("mod '\(patchName)': PID \(targetPid) sudah tidak ada (game restart/tertutup). Tekan Attach lalu Patch Anogs lagi.")
                } else {
                    self.finish("mod '\(patchName)': attach failed rc=\(rcAttach)")
                }
                return
            }
            guard target.proc == expected else {
                self.targetLost("mod '\(patchName)': target pid/proc berubah (game restart); tekan Attach lalu Patch Anogs lagi")
                return
            }

            var base: UInt64 = 0
            var size: UInt64 = 0
            let rcFind = moduleName.withCString { cname in
                pr_find_image_base(&target, cname, &base, &size)
            }
            guard rcFind == 0, base != 0 else {
                self.finish("mod '\(patchName)': module \(moduleName) tidak ditemukan rc=\(rcFind)")
                return
            }
            guard off <= UInt64.max - UInt64(width),
                  off + UInt64(width) <= size,
                  base <= UInt64.max - off else {
                self.finish("mod '\(patchName)': offset 0x\(String(off, radix: 16)) di luar image (size=0x\(String(size, radix: 16)))")
                return
            }
            let addr = base + off

            var original = [UInt8]()
            if on {
                original = [UInt8](repeating: 0, count: width)
                let rcRead = original.withUnsafeMutableBytes { raw in
                    pr_read_buf(&target, addr, raw.baseAddress!, raw.count)
                }
                guard rcRead == 0 else {
                    self.finish("mod '\(patchName)': gagal baca original @0x\(String(addr, radix: 16)) rc=\(rcRead)")
                    return
                }
                if let expectedBytes = Self.expectedOriginal(module: patch.module, offset: off,
                                                                type: patch.type, onValue: patch.onValue),
                   original != expectedBytes {
                    let got = original.map { String(format: "%02X", $0) }.joined()
                    let want = expectedBytes.map { String(format: "%02X", $0) }.joined()
                    self.finish("mod '\(patchName)': original mismatch @0x\(String(off, radix: 16)) got=[\(got)] want=[\(want)]; dibatalkan")
                    return
                }
            }

            let rcWrite = bytesToWrite.withUnsafeBytes { raw in
                pr_write_buf(&target, addr, raw.baseAddress!, raw.count)
            }
            var readback = [UInt8]()
            if rcWrite == 0 {
                var check = [UInt8](repeating: 0, count: width)
                let rcCheck = check.withUnsafeMutableBytes { raw in
                    pr_read_buf(&target, addr, raw.baseAddress!, raw.count)
                }
                if rcCheck == 0 { readback = check }
            }
            self.finishWrite(
                patchId: patchId,
                key: key,
                name: patchName,
                on: on,
                addr: addr,
                bytes: bytesToWrite,
                original: original,
                readback: readback,
                rc: rcWrite
            )
        }
    }

    private func debugPlayerChain() {
        guard !isBusy else { return }
        let targetPid = pid
        let expected = expectedProc
        let moduleName = "MHMobile-IOS-Shipping"
        isBusy = true
        appendLog("debug player: attach pid=\(targetPid) …")
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ds_park_carrier() }
            var target = pa_target_t()
            let rcAttach = pa_attach_by_pid(targetPid, &target)
            guard rcAttach == 0 else {
                if rcAttach == -3 {
                    self.targetLost("debug: PID \(targetPid) sudah tidak ada (game restart/tertutup). Tekan Attach lalu Patch Anogs lagi.")
                } else {
                    self.finish("debug: attach failed rc=\(rcAttach)")
                }
                return
            }
            guard target.proc == expected else {
                self.targetLost("debug: target pid/proc berubah (game restart); tekan Attach lalu Patch Anogs lagi")
                return
            }

            var base: UInt64 = 0
            var size: UInt64 = 0
            let rcFind = moduleName.withCString { cname in
                pr_find_image_base(&target, cname, &base, &size)
            }
            guard rcFind == 0, base != 0 else {
                self.finish("debug: module \(moduleName) tidak ditemukan rc=\(rcFind)")
                return
            }

            func hx(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
            var lines: [String] = []
            lines.append("dbg base=\(hx(base)) size=\(hx(size)) codever=104")

            let gworldAddr = base + 0xCE4F450
            let (gworldRaw, rcGW) = modRead64(&target, gworldAddr)
            lines.append("GWorld @+CE4F450 (\(hx(gworldAddr))) raw=\(hx(gworldRaw)) rc=\(rcGW)")
            guard rcGW == 0, gworldRaw != 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }
            var gworld: UInt64 = 0
            var gi: UInt64 = 0
            var rcGI: Int32 = -1
            for gw in modGWorldCandidates(gworldRaw) {
                let (candGi, candRc) = modRead64(&target, gw + 0x1F8)
                if candRc == 0, candGi != 0 {
                    gworld = gw
                    gi = candGi
                    rcGI = candRc
                    break
                }
            }
            if gworld != 0 {
                modRememberGWorld(gworldRaw, gworld)
                lines.append("GWorld resolved=\(hx(gworld)) GameInstance @+1F8=\(hx(gi)) rc=\(rcGI)")
            } else {
                lines.append("GWorld resolved=0 (semua kandidat high-bit gagal)")
                let cachedGI = CheatController.shared.cachedGameInstance
                if cachedGI != 0 {
                    let (candLp, rcLp) = modRead64(&target, cachedGI + 0x38)
                    lines.append("pakai cached GameInstance=\(hx(cachedGI)) LocalPlayers=\(hx(candLp)) rc=\(rcLp)")
                    if rcLp == 0 {
                        gi = cachedGI
                        rcGI = 0
                        gworld = cachedGI
                    }
                }
            }
            guard gworld != 0, rcGI == 0, gi != 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }

            let (lpData, rcLPData) = modRead64(&target, gi + 0x38)
            let (lpCount, rcLPCount) = modRead32(&target, gi + 0x40)
            lines.append("LocalPlayers data(+38)=\(hx(lpData)) rc=\(rcLPData) count(+40)=\(lpCount) rc=\(rcLPCount)")
            guard rcLPData == 0, rcLPCount == 0, lpData != 0, lpCount > 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }

            let (lp0, rcLP0) = modRead64(&target, lpData)
            lines.append("LocalPlayer[0]=\(hx(lp0)) rc=\(rcLP0)")
            guard rcLP0 == 0, lp0 != 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }

            let (controller, rcCtrl) = modRead64(&target, lp0 + 0x30)
            lines.append("PlayerController @LocalPlayer+30 = \(hx(controller)) rc=\(rcCtrl)")
            guard rcCtrl == 0, controller != 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }

            let (pawn, rcPawn) = modRead64(&target, controller + 0x3E8)
            let (weakPawn, rcWeakPawn) = modRead64(&target, controller + 0x3F0)
            lines.append("Controller+3E8 (Pawn?) = \(hx(pawn)) rc=\(rcPawn) | +3F0 (weak?) = \(hx(weakPawn)) rc=\(rcWeakPawn)")

            let (pawnBack, rcBack) = modRead64(&target, pawn == 0 ? 0 : pawn + 0x3D8)
            let backMatch = (pawn != 0 && rcBack == 0 && pawnBack == controller)
            lines.append("Pawn+3D8 (Controller back) = \(hx(pawnBack)) rc=\(rcBack) \(backMatch ? "MATCH" : "MISMATCH")")

            let (vtable, rcVT) = modRead64(&target, pawn == 0 ? 0 : pawn + 0x0)
            let expectVT = base + 0xC596130 // AMHCharacterBase
            lines.append("Pawn+0 vtable = \(hx(vtable)) rc=\(rcVT) expect=\(hx(expectVT)) \(vtable == expectVT ? "MATCH" : "MISMATCH")")

            let (attr, rcAttr) = modRead64(&target, pawn == 0 ? 0 : pawn + 0xA0)
            let (inv, rcInv) = modRead32(&target, pawn == 0 ? 0 : pawn + 0x260)
            lines.append("Pawn+A0 = \(hx(attr)) rc=\(rcAttr) | Pawn+260 = \(hx(UInt64(inv))) rc=\(rcInv)")

            let (pstate, rcPS) = modRead64(&target, controller + 0x448)
            let (cam, rcCam) = modRead64(&target, controller + 0x460)
            lines.append("Controller+448 (PlayerState?) = \(hx(pstate)) rc=\(rcPS) | +460 (Camera?) = \(hx(cam)) rc=\(rcCam)")

            // ---- helpers (all bulk reads; avoids per-word vmmapfindentry cost) ----
            func rd64(_ buf: [UInt8], _ off: Int) -> UInt64 {
                var v: UInt64 = 0
                for j in 0..<8 { v |= UInt64(buf[off + j]) << UInt64(8 * j) }
                return v
            }
            func rd32(_ buf: [UInt8], _ off: Int) -> UInt32 {
                var v: UInt32 = 0
                for j in 0..<4 { v |= UInt32(buf[off + j]) << UInt32(8 * j) }
                return v
            }
            func isPtr(_ v: UInt64) -> Bool {
                return v >= 0x100000000 && v < 0x0000800000000000 && (v & 7) == 0
            }
            func readChunks(_ startObj: UInt64, _ total: Int, _ chunk: Int = 0x800) -> [(UInt64, [UInt8])] {
                guard startObj != 0 else { return [] }
                var out: [(UInt64, [UInt8])] = []
                var off = 0
                while off < total {
                    let sz = min(chunk, total - off)
                    let (buf, rc) = modReadBulk(&target, startObj + UInt64(off), sz)
                    if rc == 0, buf.count == sz { out.append((startObj + UInt64(off), buf)) }
                    off += sz
                }
                return out
            }

            // ---- resolve gameplay attribute indices from runtime FName table ----
            // Global at base+0xD14B000+0xAA8 -> entries[stride 0x20]:
            //   +0 name TCHAR*, +8 len, +0x10 attribute slot index (<0x2c8).
            var attrIndices: [String: UInt32] = [:]
            let attrTableGlobal = base + 0xD14B000
            let (entriesPtr, rcEntries) = modRead64(&target, attrTableGlobal + 0xAA8)
            let (entryCount32, rcCount) = modRead32(&target, attrTableGlobal + 0xAB0)
            let entryCount = (rcCount == 0 && entryCount32 > 0 && entryCount32 < 0x4000) ? Int(entryCount32) : 0x300
            lines.append("attrNameTable ptr=\(hx(entriesPtr)) rc=\(rcEntries) count=\(entryCount) rcCount=\(rcCount)")
            if rcEntries == 0 && isPtr(entriesPtr) {
                let wanted: Set<String> = [
                    "Character", "Health", "Stamina", "MaxHealth", "StaminaMax",
                    "RedHealth", "HealthRegeneration", "Invincible", "IsInvincible"
                ]
                let attrKeywords = [
                    "damage", "attack", "crit", "weapon", "skill", "element", "power",
                    "multiplier", "speed", "move", "penetrat", "break", "stun", "defense",
                    "defence", "reduc", "bonus", "add", "rate", "cost", "energy", "renki",
                    "hp", "health", "stamina"
                ]
                func isInterestingAttr(_ s: String) -> Bool {
                    if wanted.contains(s) { return true }
                    let low = s.lowercased()
                    return attrKeywords.contains { low.contains($0) }
                }
                func decodeWide(_ buf: [UInt8], _ off: Int, _ len: Int) -> String? {
                    guard len > 0, buf.count >= off + len * 2 else { return nil }
                    var bytes: [UInt8] = []
                    bytes.reserveCapacity(len)
                    for j in 0..<len {
                        let u = UInt16(buf[off + j * 2]) | (UInt16(buf[off + j * 2 + 1]) << 8)
                        if u == 0 {
                            if j == len - 1 { break }
                            return nil
                        }
                        if u < 32 || u > 126 { return nil }
                        bytes.append(UInt8(u))
                    }
                    return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .utf8)
                }
                func decodeAnsi(_ buf: [UInt8], _ off: Int, _ len: Int) -> String? {
                    guard len > 0, buf.count >= off + len else { return nil }
                    var bytes: [UInt8] = []
                    bytes.reserveCapacity(len)
                    for j in 0..<len {
                        let u = buf[off + j]
                        if u == 0 {
                            if j == len - 1 { break }
                            return nil
                        }
                        if u < 32 || u > 126 { return nil }
                        bytes.append(u)
                    }
                    return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .utf8)
                }
                func decodeName(_ buf: [UInt8], _ len: Int) -> String? {
                    for off in [0, 2, 4, 6, 8] {
                        if let s = decodeWide(buf, off, len) { return s }
                    }
                    for off in [0, 2, 4, 6, 8] {
                        if let s = decodeAnsi(buf, off, len) { return s }
                    }
                    return nil
                }
                var foundNames: [String] = []
                var seenNames = Set<String>()
                var scannedEntries = 0
                var rawDumped = 0
                let entryChunks = readChunks(entriesPtr, entryCount * 0x20, 0x800)
                lines.append("attrChunks=\(entryChunks.count) bytes=\(entryChunks.reduce(0) { $0 + $1.1.count })")
                if let (_, b0) = entryChunks.first, b0.count >= 0x80 {
                    let w0 = (0..<4).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                    let w1 = (4..<8).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                    let w2 = (8..<12).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                    lines.append("attrEntry0: \(w0) | \(w1) | \(w2)")
                    if b0.count >= 0x60 {
                        let w3 = (12..<16).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                        let w4 = (16..<20).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                        let w5 = (20..<24).map { hx(rd64(b0, $0 * 8)) }.joined(separator: " ")
                        lines.append("attrEntry1: \(w3) | \(w4) | \(w5)")
                    }
                }
                for (_, buf) in entryChunks {
                    let words = buf.count / 0x20
                    for i in 0..<words {
                        let eoff = i * 0x20
                        let namePtr = rd64(buf, eoff)
                        let nameLen = Int(rd32(buf, eoff + 8))
                        let idx = rd32(buf, eoff + 0x10)
                        let namePtrOk = namePtr >= 0x100000000 && namePtr < 0x0000800000000000 && (namePtr & 1) == 0
                        if i < 3 {
                            lines.append("attrE[\(i)] namePtr=\(hx(namePtr)) len=\(nameLen) idx=\(idx) ok=\(namePtrOk ? 1 : 0)")
                        }
                        if !namePtrOk || nameLen < 2 || nameLen > 64 || idx >= 0x2C8 { continue }
                        let readLen = min(192, max(48, nameLen * 2 + 16))
                        let (nbuf, nr) = modReadBulk(&target, namePtr, readLen)
                        if nr != 0 || nbuf.count < readLen { continue }
                        if rawDumped < 3 {
                            rawDumped += 1
                            let hxBytes = nbuf.prefix(24).map { String(format: "%02x", $0) }.joined()
                            lines.append("attrRaw[\(rawDumped - 1)] len=\(nameLen) bytes=\(hxBytes)")
                        }
                        guard let s = decodeName(nbuf, nameLen) else { continue }
                        scannedEntries += 1
                        if isInterestingAttr(s) && !seenNames.contains(s) {
                            seenNames.insert(s)
                            attrIndices[s] = idx
                            foundNames.append("\(s)=idx\(idx)")
                        }
                        if scannedEntries <= 6 {
                            lines.append("attrNameSample[\(scannedEntries - 1)] idx=\(idx) name=\(s)")
                        }
                    }
                }
                lines.append("attrNames(\(scannedEntries)): " + (foundNames.isEmpty ? "(none)" : foundNames.joined(separator: " | ")))
            }

            if pawn != 0 {
                let (ctorBuf, rcCtor) = modReadBulk(&target, pawn + 0xC80, 0x80)
                if rcCtor == 0, ctorBuf.count >= 0x80 {
                    let ca8 = rd32(ctorBuf, 0xCA8 - 0xC80)
                    let cb0 = Float(bitPattern: rd32(ctorBuf, 0xCB0 - 0xC80))
                    let cb4 = rd32(ctorBuf, 0xCB4 - 0xC80)
                    let cb8 = Float(bitPattern: rd32(ctorBuf, 0xCB8 - 0xC80))
                    let cbc = rd32(ctorBuf, 0xCBC - 0xC80)
                    lines.append(String(format: "Pawn ctor: CA8=%u CB0=%.2f CB4=%u CB8=%.2f CBC=%u",
                                        ca8, cb0, cb4, cb8, cbc))
                }
            }

            // ---- scan Pawn/Controller/PlayerState pointers for UObjects with a
            // main-image vtable, and collect attribute-component candidates ----
            var ptrLines: [String] = []
            var attrCandidates: [UInt64] = []
            var attrSeen = Set<UInt64>()
            var objCandidates: [(UInt64, String)] = []
            // Resolve UE FObjectPtr handle (24-byte entries in object array) to raw object.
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
            func addAttrCand(_ obj: UInt64, _ tag: String) {
                guard obj != 0, !attrSeen.contains(obj), attrCandidates.count < 12 else { return }
                let (vt, rc) = modRead64(&target, obj)
                guard rc == 0, vt >= base, vt < base + size else { return }
                let (sample, rcS) = modReadBulk(&target, obj + 0x1ED8, 0x40)
                guard rcS == 0, sample.count == 0x40 else { return }
                attrSeen.insert(obj)
                attrCandidates.append(obj)
                lines.append("attrCand[\(tag)] \(hx(obj)) vt=+\(hx(vt - base)) s0=\(hx(rd64(sample, 0))) s8=\(hx(rd64(sample, 8)))")
            }
            func scanPointers(_ obj: UInt64, _ label: String, _ range: Int, _ limit: Int) {
                guard obj != 0, ptrLines.count < 70 else { return }
                var count = 0
                for (addr, buf) in readChunks(obj, range) {
                    let words = buf.count / 8
                    for i in 0..<words {
                        if count >= limit || ptrLines.count >= 70 { return }
                        let v = rd64(buf, i * 8)
                        guard isPtr(v) else { continue }
                        let elemOff = addr + UInt64(i * 8) - obj
                        let (vt, rcV) = modRead64(&target, v)
                        guard rcV == 0, vt >= base, vt < base + size else { continue }
                        let (raw10fc, rcA) = modRead64(&target, v + 0x10FC)
                        let (d8, rcD8) = modRead64(&target, v + 0xD8)
                        var extra = "vt=+\(hx(vt - base))"
                        if rcA == 0 && raw10fc != 0 {
                            let resolved = resolveObjRef(v + 0x10FC)
                            extra += " c10fc=\(hx(raw10fc))"
                            if resolved != 0 {
                                extra += " ->\(hx(resolved))"
                                addAttrCand(resolved, "\(label)+\(hx(elemOff))->10fc")
                            }
                        }
                        if rcD8 == 0 && isPtr(d8) {
                            extra += " d8=\(hx(d8))"
                            addAttrCand(d8, "\(label)+\(hx(elemOff))->d8")
                        }
                        if objCandidates.count < 80 {
                            objCandidates.append((v, "\(label)+\(hx(elemOff))"))
                        }
                        ptrLines.append("  \(label)+\(hx(elemOff)) -> \(hx(v)) \(extra)")
                        count += 1
                    }
                }
            }
            if pawn != 0 {
                let pRes = resolveObjRef(pawn + 0x10FC)
                let (pRaw, _) = modRead64(&target, pawn + 0x10FC)
                lines.append("pawn.10fc raw=\(hx(pRaw)) resolved=\(hx(pRes))")
                if pRes != 0 { addAttrCand(pRes, "pawn->10fc") }
                let (d8, rcD8) = modRead64(&target, pawn + 0xD8)
                if rcD8 == 0 && isPtr(d8) { addAttrCand(d8, "pawn+d8") }
                scanPointers(pawn, "pawn", 0x2000, 35)
            }
            for (obj, label) in [(controller, "ctrl"), (pstate, "ps")] where obj != 0 {
                let r = resolveObjRef(obj + 0x10FC)
                let (raw, _) = modRead64(&target, obj + 0x10FC)
                lines.append("\(label).10fc raw=\(hx(raw)) resolved=\(hx(r))")
                if r != 0 { addAttrCand(r, "\(label)->10fc") }
            }
            scanPointers(controller, "ctrl", 0x2000, 25)
            if pstate != 0 { scanPointers(pstate, "ps", 0x1000, 15) }
            if !ptrLines.isEmpty {
                lines.append("ptr-scan:")
                lines.append(contentsOf: ptrLines)
            }
            // Chase pointers (e.g. OwnedComponents arrays) to find component UObjects.
            var chased = 0
            func chaseArrays(_ obj: UInt64, _ label: String, _ range: Int) {
                guard obj != 0 else { return }
                for (addr, buf) in readChunks(obj, range) {
                    let words = buf.count / 8
                    for i in 0..<words {
                        if chased >= 80 { return }
                        let v = rd64(buf, i * 8)
                        guard isPtr(v) else { continue }
                        let (vt, rcV) = modRead64(&target, v)
                        if rcV == 0, vt >= base, vt < base + size { continue }
                        chased += 1
                        let (cbuf, rcC) = modReadBulk(&target, v, 0x60)
                        guard rcC == 0, cbuf.count >= 0x60 else { continue }
                        for j in 0..<12 {
                            let w = rd64(cbuf, j * 8)
                            guard isPtr(w) else { continue }
                            let (wvt, rcW) = modRead64(&target, w)
                            guard rcW == 0, wvt >= base, wvt < base + size else { continue }
                            let tag = "\(label)+\(hx(addr + UInt64(i * 8) - obj))->[\(j)]"
                            let (wd8, rcWD8) = modRead64(&target, w + 0xD8)
                            if rcWD8 == 0 && isPtr(wd8) { addAttrCand(wd8, tag + "->d8") }
                            if objCandidates.count < 120 { objCandidates.append((w, tag)) }
                        }
                    }
                }
            }
            if pawn != 0 { chaseArrays(pawn, "pawn", 0x2000) }
            chaseArrays(controller, "ctrl", 0x2000)
            if pstate != 0 { chaseArrays(pstate, "ps", 0x1000) }
            // UObject candidates themselves may be the attribute component.
            for (v, tag) in objCandidates where attrCandidates.count < 12 {
                addAttrCand(v, tag)
            }

            // ---- float scans: 100.0f / 1000.0f / 2000.0f ----
            let floatPatterns: [(UInt32, String)] = [
                (0x42C80000, "100"), (0x447A0000, "1000"), (0x44FA0000, "2000")
            ]
            func scanFloats(_ obj: UInt64, _ label: String, _ range: Int, _ maxHits: Int = 24) -> [String] {
                guard obj != 0 else { return [] }
                var hits: [String] = []
                for (addr, buf) in readChunks(obj, range) {
                    let words = buf.count / 4
                    for i in 0..<words {
                        let v = rd32(buf, i * 4)
                        for (pat, name) in floatPatterns where v == pat {
                            let off = (addr - obj) + UInt64(i * 4)
                            hits.append("\(label)+\(hx(off))=\(name)f")
                            if hits.count >= maxHits { return hits }
                        }
                    }
                }
                return hits
            }
            if pawn != 0 {
                let h = scanFloats(pawn, "pawn", 0x2000)
                if !h.isEmpty { lines.append("floats: " + h.joined(separator: " | ")) }
            }
            let hCtrl = scanFloats(controller, "ctrl", 0x1000)
            if !hCtrl.isEmpty { lines.append("floats: " + hCtrl.joined(separator: " | ")) }
            if pstate != 0 {
                let h = scanFloats(pstate, "ps", 0x1000)
                if !h.isEmpty { lines.append("floats: " + h.joined(separator: " | ")) }
            }
            // Deeper float scan around the Pawn ctor field block (+0xCA0..+0xF40).
            if pawn != 0 {
                let h = scanFloats(pawn + 0xC80, "pawn@C80", 0x2C0, 40)
                if !h.isEmpty {
                    let adjusted = h.map { $0.replacingOccurrences(of: "pawn@C80+", with: "pawn+") }
                    lines.append("ctor-floats: " + adjusted.joined(separator: " | "))
                }
            }
            // Read attribute slots at [attrComp+0x1ed8 + slot*4] for each candidate.
            let attrNames = attrIndices.keys.sorted()
            for (idx, cand) in attrCandidates.prefix(12).enumerated() {
                let (abuf, arc) = modReadBulk(&target, cand + 0x1ED8, 0x2C8 * 4)
                if arc == 0 && abuf.count >= 0x2C8 * 4 {
                    var parts: [String] = []
                    for name in attrNames {
                        if let slot = attrIndices[name] {
                            let f = Float(bitPattern: rd32(abuf, Int(slot) * 4))
                            parts.append("\(name)[\(slot)]=\(String(format: "%.3f", f))")
                        }
                    }
                    lines.append("attrComp[\(idx)]=\(hx(cand)) named: " + (parts.isEmpty ? "(no idx map)" : parts.joined(separator: " ")))
                    var nz: [String] = []
                    for s in 0..<0x2C8 {
                        let bits = rd32(abuf, s * 4)
                        let f = Float(bitPattern: bits)
                        if bits != 0 && f.isFinite && abs(f) < 1.0e9 {
                            nz.append("\(s)=\(String(format: "%.2f", f))")
                            if nz.count >= 90 { break }
                        }
                    }
                    lines.append("attrComp[\(idx)] nonzero(\(nz.count)): " + nz.joined(separator: " "))
                } else {
                    lines.append("attrComp[\(idx)]=\(hx(cand)) slot-read rc=\(arc)")
                }
                let h = scanFloats(cand, "attr\(idx)", 0x3000, 40)
                if !h.isEmpty { lines.append("attrComp[\(idx)] floats: " + h.joined(separator: " | ")) }
            }

            self.finish(lines.joined(separator: "\n"))
        }
    }

    private func finishWrite(patchId: UUID, key: String, name: String, on: Bool,
                             addr: UInt64, bytes: [UInt8], original: [UInt8],
                             readback: [UInt8], rc: Int32) {
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let originalHex = original.map { String(format: "%02X", $0) }.joined()
        let readbackHex = readback.map { String(format: "%02X", $0) }.joined()
        let verified = !readback.isEmpty && readback == bytes
        DispatchQueue.main.async {
            self.isBusy = false
            if rc == 0 {
                if on {
                    self.store.originals[key] = original
                    var next = self.store.enabled
                    next.insert(patchId)
                    self.store.enabled = next
                } else {
                    self.store.originals.removeValue(forKey: key)
                    var next = self.store.enabled
                    next.remove(patchId)
                    self.store.enabled = next
                }
                var msg = "mod '\(name)' \(on ? "ON" : "OFF") @0x\(String(addr, radix: 16)) [\(hex)] OK"
                if on { msg += " orig=[\(originalHex)]" }
                if !readbackHex.isEmpty {
                    msg += " verify=[\(readbackHex)] \(verified ? "MATCH" : "MISMATCH")"
                }
                self.appendLog(msg)
            } else {
                self.appendLog("mod '\(name)' gagal write @0x\(String(addr, radix: 16)) rc=\(rc)")
            }
        }
    }

    private func finish(_ message: String) {
        DispatchQueue.main.async {
            self.isBusy = false
            self.appendLog(message)
        }
    }

    private func targetLost(_ message: String) {
        DispatchQueue.main.async {
            self.isBusy = false
            self.onTargetLost()
            self.appendLog(message)
        }
    }

    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func appendLog(_ s: String) {
        let ts = Self.logTimeFormatter.string(from: Date())
        log += "[\(ts)] \(s)\n"
        if log.count > 12000 {
            log = String(log.suffix(6000))
        }
    }

    private func originalKey(pid: Int32, patch: ModPatch) -> String {
        "\(pid)-\(expectedProc)-\(patch.id.uuidString)"
    }

    private static func expectedOriginal(module: String, offset: UInt64,
                                         type: String, onValue: String) -> [UInt8]? {
        let value = onValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if module == "main" && type == "u32" && offset == 0x48F7BF0 && value == "0x1e2703ec" {
            return [0x0C, 0x40, 0x62, 0x1E]
        }
        if module == "main" && type == "u32" && offset == 0x880DFC8 && value == "0xd65f03c0" {
            return [0xFF, 0x03, 0x01, 0xD1]
        }
        return nil
    }

    private static func parseOffset(_ text: String) -> UInt64? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("0x") || s.hasPrefix("0X") { s.removeFirst(2) }
        guard !s.isEmpty else { return nil }
        return UInt64(s, radix: 16)
    }

    private static func typeWidth(_ type: String) -> Int? {
        switch type {
        case "u8": return 1
        case "u16": return 2
        case "u32", "f32": return 4
        case "u64", "f64": return 8
        default: return nil
        }
    }

    private static func parseInteger(_ text: String) -> UInt64? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("-") {
            guard let value = Int64(s) else { return nil }
            return UInt64(bitPattern: value)
        }
        if s.hasPrefix("0x") || s.hasPrefix("0X") {
            return UInt64(s.dropFirst(2), radix: 16)
        }
        return UInt64(s, radix: 10)
    }

    private static func encodeValue(_ text: String, type: String) -> [UInt8]? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let width = typeWidth(type), !s.isEmpty else { return nil }
        switch type {
        case "f32":
            guard let value = Float(s) else { return nil }
            var bits = value.bitPattern.littleEndian
            return withUnsafeBytes(of: &bits) { Array($0) }
        case "f64":
            guard let value = Double(s) else { return nil }
            var bits = value.bitPattern.littleEndian
            return withUnsafeBytes(of: &bits) { Array($0) }
        default:
            guard let value = parseInteger(s) else { return nil }
            var le = value.littleEndian
            return withUnsafeBytes(of: &le) { Array($0.prefix(width)) }
        }
    }
}

private let gWorldResolveLock = NSLock()
private var gWorldCacheRaw: UInt64 = 0
private var gWorldCachePtr: UInt64 = 0

// GWorld kadang balik tanpa bit tinggi heap (mis. 0x17b9b8020 -> 0x717b9b8020)
// setelah loading/match. Coba kandidat raw dulu, lalu brute-force bit 36..39.
func modGWorldCandidates(_ raw: UInt64) -> [UInt64] {
    guard raw != 0 else { return [] }
    var worlds: [UInt64] = []
    gWorldResolveLock.lock()
    if gWorldCacheRaw == raw, gWorldCachePtr != 0 { worlds.append(gWorldCachePtr) }
    gWorldResolveLock.unlock()
    if !worlds.contains(raw) { worlds.append(raw) }
    // Kalau raw cuma 36-bit, high bits di atas bit 35 hilang. Coba 16 nilai
    // nibble bit 36..39 (0x0..0xF) sambil mempertahankan low 36-bit.
    if raw < (UInt64(1) << 36) {
        let low = raw & 0xFFFFFFFFF
        for hi in 0..<16 {
            let cand = low | (UInt64(hi) << 36)
            if !worlds.contains(cand) { worlds.append(cand) }
        }
    }
    return worlds
}

func modRememberGWorld(_ raw: UInt64, _ resolved: UInt64) {
    guard raw != 0, resolved != 0 else { return }
    gWorldResolveLock.lock()
    gWorldCacheRaw = raw
    gWorldCachePtr = resolved
    gWorldResolveLock.unlock()
}

func modResolvePawnFromGI(_ target: inout pa_target_t, base: UInt64, gi: UInt64)
    -> (controller: UInt64, pawn: UInt64?, error: String?) {
    guard gi != 0 else { return (0, nil, "GameInstance 0") }
    let (lpData, rcLPData) = modRead64(&target, gi + 0x38)
    let (lpCount, rcLPCount) = modRead32(&target, gi + 0x40)
    if rcLPData != 0 || rcLPCount != 0 || lpData == 0 || lpCount == 0 {
        return (0, nil, "LocalPlayers rc=\(rcLPData)/\(rcLPCount) count=\(lpCount)")
    }
    let (lp0, rcLP0) = modRead64(&target, lpData)
    if rcLP0 != 0 || lp0 == 0 {
        return (0, nil, "LocalPlayer rc=\(rcLP0)")
    }
    let (controller, rcCtrl) = modRead64(&target, lp0 + 0x30)
    if rcCtrl != 0 || controller == 0 {
        return (0, nil, "Controller rc=\(rcCtrl)")
    }
    let (pawn, rcPawn) = modRead64(&target, controller + 0x3E8)
    if rcPawn == 0, pawn != 0 {
        let (back, rcBack) = modRead64(&target, pawn + 0x3D8)
        if rcBack == 0, back == controller { return (controller, pawn, nil) }
        let (vt, rcVt) = modRead64(&target, pawn)
        if rcVt == 0, vt == base + 0xC596130 { return (controller, pawn, nil) }
    }
    let (weak, rcWeak) = modRead64(&target, controller + 0x3F0)
    if rcWeak == 0, weak != 0 {
        let (back2, rcBack2) = modRead64(&target, weak + 0x3D8)
        if rcBack2 == 0, back2 == controller { return (controller, weak, nil) }
        let (vt2, rcVt2) = modRead64(&target, weak)
        if rcVt2 == 0, vt2 == base + 0xC596130 { return (controller, weak, nil) }
    }
    return (0, nil, "Pawn rc=\(rcPawn) back mismatch")
}

func modResolvePawn(_ target: inout pa_target_t, base: UInt64)
    -> (controller: UInt64, gameInstance: UInt64, pawn: UInt64?, error: String?) {
    let (gworldRaw, rcGW) = modRead64(&target, base + 0xCE4F450)
    guard rcGW == 0, gworldRaw != 0 else { return (0, 0, nil, "GWorld rc=\(rcGW)") }

    var lastError = "GWorld invalid"
    for gw in modGWorldCandidates(gworldRaw) {
        let (gi, rcGI) = modRead64(&target, gw + 0x1F8)
        if rcGI != 0 || gi == 0 {
            lastError = "GameInstance rc=\(rcGI) gw=\(String(gw, radix: 16))"
            continue
        }
        let r = modResolvePawnFromGI(&target, base: base, gi: gi)
        if let pawn = r.pawn {
            modRememberGWorld(gworldRaw, gw)
            return (r.controller, gi, pawn, nil)
        }
        lastError = "\(r.error ?? "pawn fail") gw=\(String(gw, radix: 16))"
    }
    return (0, 0, nil, lastError)
}

func modRead64(_ target: inout pa_target_t, _ addr: UInt64) -> (UInt64, Int32) {
    guard addr != 0 else { return (0, -99) }
    var value: UInt64 = 0
    let rc = pr_read_buf(&target, addr, &value, 8)
    return (value, rc)
}

func modRead32(_ target: inout pa_target_t, _ addr: UInt64) -> (UInt32, Int32) {
    guard addr != 0 else { return (0, -99) }
    var value: UInt32 = 0
    let rc = pr_read_buf(&target, addr, &value, 4)
    return (value, rc)
}

func modReadBulk(_ target: inout pa_target_t, _ addr: UInt64, _ len: Int) -> ([UInt8], Int32) {
    guard addr != 0, len > 0 else { return ([], -99) }
    var buf = [UInt8](repeating: 0, count: len)
    let rc = buf.withUnsafeMutableBytes { raw -> Int32 in
        guard let p = raw.baseAddress else { return -98 }
        return pr_read_buf(&target, addr, p, len)
    }
    return (buf, rc)
}
