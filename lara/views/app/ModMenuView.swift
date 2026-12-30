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

struct ModPreset: Identifiable {
    let id: String
    let title: String
    let detail: String
    let name: String
    let module: String
    let offset: String
    let type: String
    let onValue: String
    let offValue: String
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
    @ObservedObject private var panel = CheatPanelController.shared
    @ObservedObject private var appMgr = laramgr.shared
    @State private var isBusy = false
    @State private var showAdd = false
    @State private var name = ""
    @State private var module = "main"
    @State private var offset = "0x0"
    @State private var type = "u32"
    @State private var onValue = "0x1"
    @State private var offValue = ""

    private let types = ["u8", "u16", "u32", "u64", "f32", "f64"]
    private let presets: [ModPreset] = [
        ModPreset(
            id: "no-hp-loss",
            title: "No HP Loss (damage jadi 0)",
            detail: "0x48F7BF0: fcvt s12,d0 -> fmov s12,wzr. Damage 0, jalur kode normal, tidak crash.",
            name: "No HP Loss",
            module: "main",
            offset: "0x48F7BF0",
            type: "u32",
            onValue: "0x1E2703EC",
            offValue: ""
        ),
        ModPreset(
            id: "no-damage-stamina",
            title: "No Damage Stamina",
            detail: "0x880DFC8: ret di pengurang CurStamina saat menerima damage.",
            name: "No Damage Stamina",
            module: "main",
            offset: "0x880DFC8",
            type: "u32",
            onValue: "0xD65F03C0",
            offValue: ""
        )
    ]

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
                    get: { store.enabled.contains(Self.invincibleId) },
                    set: { setInvincible($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invincible (Pawn+0x260 = 1)")
                        Text("Data write via pointer chain GWorld → Pawn. Bukan patch kode.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(isBusy)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button {
                            if panel.panelActive {
                                panel.stop()
                            } else {
                                panel.start(pid: pid, expectedProc: expectedProc)
                            }
                        } label: {
                            Label(panel.panelActive ? "Tutup Panel In-Game" : "Tampilkan Panel In-Game",
                                  systemImage: panel.panelActive ? "xmark.rectangle" : "rectangle.on.rectangle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy || panel.busy || !appMgr.rcready || pid <= 0 || expectedProc == 0)
                        if panel.busy { ProgressView() }
                    }
                    Text(panel.status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if !appMgr.rcready {
                        Text("Butuh RemoteCall SpringBoard. Inisialisasi RemoteCall di menu utama dulu.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    } else {
                        Text("Panel melayang di atas game. Keepalive audio otomatis aktif selama panel dipakai.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Divider()

                Button {
                    debugPlayerChain()
                } label: {
                    Label("Debug Pointer Player", systemImage: "scope")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Preset 1.1.6")
                        .font(.caption).bold()
                    ForEach(presets) { preset in
                        Button {
                            addPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.title)
                                    .font(.caption)
                                Text(preset.detail)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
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
        .onAppear { store.syncRuntime(proc: expectedProc) }
        .onChange(of: expectedProc) { newProc in
            store.syncRuntime(proc: newProc)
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

    private func addPreset(_ preset: ModPreset) {
        let exists = store.mods.contains {
            $0.module == preset.module && $0.offset.lowercased() == preset.offset.lowercased() &&
            $0.type == preset.type && $0.onValue.lowercased() == preset.onValue.lowercased()
        }
        if exists {
            appendLog("preset '\(preset.title)' sudah ada di daftar mod")
            return
        }
        store.mods.append(ModPatch(
            name: preset.name,
            module: preset.module,
            offset: preset.offset,
            type: preset.type,
            onValue: preset.onValue,
            offValue: preset.offValue
        ))
        appendLog("preset '\(preset.title)' ditambahkan; aktifkan toggle setelah attach")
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
            lines.append("dbg base=\(hx(base)) size=\(hx(size))")

            let gworldAddr = base + 0xCE4F450
            let (gworld, rcGW) = modRead64(&target, gworldAddr)
            lines.append("GWorld @+CE4F450 (\(hx(gworldAddr))) = \(hx(gworld)) rc=\(rcGW)")
            guard rcGW == 0, gworld != 0 else {
                self.finish(lines.joined(separator: "\n"))
                return
            }

            let (gi, rcGI) = modRead64(&target, gworld + 0x1F8)
            lines.append("GameInstance @GWorld+1F8 = \(hx(gi)) rc=\(rcGI)")
            guard rcGI == 0, gi != 0 else {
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
            let expectVT = base + 0xC3181A0
            lines.append("Pawn+0 vtable = \(hx(vtable)) rc=\(rcVT) expect=\(hx(expectVT)) \(vtable == expectVT ? "MATCH" : "MISMATCH")")

            let (attr, rcAttr) = modRead64(&target, pawn == 0 ? 0 : pawn + 0xA0)
            let (inv, rcInv) = modRead32(&target, pawn == 0 ? 0 : pawn + 0x260)
            lines.append("Pawn+A0 = \(hx(attr)) rc=\(rcAttr) | Pawn+260 = \(hx(UInt64(inv))) rc=\(rcInv)")

            let (pstate, rcPS) = modRead64(&target, controller + 0x448)
            let (cam, rcCam) = modRead64(&target, controller + 0x460)
            lines.append("Controller+448 (PlayerState?) = \(hx(pstate)) rc=\(rcPS) | +460 (Camera?) = \(hx(cam)) rc=\(rcCam)")

            // ---- vtable-guided entity scan for the TakeHealthDamage target ----
            // TakeHealthDamage expects [entity+0xa0] component and [entity+0x260] invincible flag.
            // The Pawn vtable does NOT match base+0xC3181A0 at runtime, so scan both Pawn
            // and Controller neighborhoods for objects whose vtable matches that class.
            var foundEntities: [String] = []
            func scanObject(_ label: String, _ obj: UInt64) {
                guard obj != 0 else { return }
                var (vt, rcV) = modRead64(&target, obj + 0x0)
                if rcV == 0, vt == expectVT {
                    var (attr, rcA) = modRead64(&target, obj + 0xA0)
                    var (inv, rcI) = modRead32(&target, obj + 0x260)
                    foundEntities.append("\(label) obj=\(hx(obj)) A0=\(hx(attr)) rc=\(rcA) 260=\(hx(UInt64(inv))) rc=\(rcI)")
                } else if rcV == 0 {
                    foundEntities.append("\(label) obj=\(hx(obj)) vtable=\(hx(vt)) (want \(hx(expectVT)))")
                }
            }
            if pawn != 0 {
                // scan Pawn first 0x1000 bytes for vtable hits
                var scanAddr: UInt64 = pawn
                while scanAddr < pawn + 0x1000 {
                    var (vt, rcV) = modRead64(&target, scanAddr)
                    if rcV == 0, vt == expectVT {
                        // treat scanAddr as an object base
                        scanObject("pawn-mem@", scanAddr)
                        break
                    }
                    scanAddr += 8
                }
                scanObject("pawn", pawn)
            }
            scanObject("controller", controller)
            // PlayerState candidate
            if pstate != 0 {
                scanObject("playerstate", pstate)
            }

            // ---- pointer chase: scan memory of pawn/controller/playerstate for any
            // object whose vtable matches expectVT (the TakeHealthDamage target class) ----
            func scanPointerChase(_ startObj: UInt64, _ label: String) {
                guard startObj != 0 else { return }
                var scanAddr: UInt64 = startObj
                while scanAddr < startObj + 0x3000 {
                    var (ptrtarget, rcP) = modRead64(&target, scanAddr)
                    if rcP == 0, ptrtarget != 0 {
                        var (vt, rcV) = modRead64(&target, ptrtarget + 0x0)
                        if rcV == 0, vt == expectVT {
                            var (attr, rcA) = modRead64(&target, ptrtarget + 0xA0)
                            var (inv, rcI) = modRead32(&target, ptrtarget + 0x260)
                            foundEntities.append("\(label)@\(hx(scanAddr)) -> obj=\(hx(ptrtarget)) A0=\(hx(attr)) 260=\(hx(UInt64(inv))) rc=\(rcI)")
                            break
                        }
                    }
                    scanAddr += 8
                }
            }

            if pawn != 0 {
                scanPointerChase(pawn, "pawn-ptr")
            }
            scanPointerChase(controller, "ctrl-ptr")
            if pstate != 0 {
                scanPointerChase(pstate, "ps-ptr")
            }

            if !foundEntities.isEmpty {
                lines.append("entity-scan: \(foundEntities.joined(separator: " | "))")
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

    private func appendLog(_ s: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let ts = formatter.string(from: Date())
        log += "[\(ts)] \(s)\n"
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

func modResolvePawn(_ target: inout pa_target_t, base: UInt64)
    -> (controller: UInt64, pawn: UInt64?, error: String?) {
    let (gworld, rcGW) = modRead64(&target, base + 0xCE4F450)
    guard rcGW == 0, gworld != 0 else { return (0, nil, "GWorld rc=\(rcGW)") }
    let (gi, rcGI) = modRead64(&target, gworld + 0x1F8)
    guard rcGI == 0, gi != 0 else { return (0, nil, "GameInstance rc=\(rcGI)") }
    let (lpData, rcLPData) = modRead64(&target, gi + 0x38)
    let (lpCount, rcLPCount) = modRead32(&target, gi + 0x40)
    guard rcLPData == 0, rcLPCount == 0, lpData != 0, lpCount > 0 else {
        return (0, nil, "LocalPlayers rc=\(rcLPData)/\(rcLPCount) count=\(lpCount)")
    }
    let (lp0, rcLP0) = modRead64(&target, lpData)
    guard rcLP0 == 0, lp0 != 0 else { return (0, nil, "LocalPlayer rc=\(rcLP0)") }
    let (controller, rcCtrl) = modRead64(&target, lp0 + 0x30)
    guard rcCtrl == 0, controller != 0 else { return (0, nil, "Controller rc=\(rcCtrl)") }
    let (pawn, rcPawn) = modRead64(&target, controller + 0x3E8)
    guard rcPawn == 0, pawn != 0 else { return (controller, nil, "Pawn rc=\(rcPawn)") }
    let (back, rcBack) = modRead64(&target, pawn + 0x3D8)
    guard rcBack == 0, back == controller else {
        return (controller, nil, "back-pointer mismatch rc=\(rcBack)")
    }
    return (controller, pawn, nil)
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
