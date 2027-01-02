//
//  ContentView.swift
//  lara
//
//  Minimal UI: hanya Kernel Read/Write (Start Exploit) dan Runtime Patcher.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var mgr: laramgr
    @State private var dlingkcache: Bool = false
    @State private var fetchingProfile: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section(header: HeaderLabel(text: "Kernel Read Write", icon: "externaldrive")) {
                    if mgr.dsready {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("Kernel R/W ready")
                        }
                    } else {
                        Button((mgr.dsattempted && mgr.dsfailed) ? "Retry Exploit" : "Start Exploit") {
                            offsets_init()
                            mgr.profileReady = lara_profile_ready()
                            mgr.run()
                        }
                        .disabled(mgr.dsrunning || isdebugged() || !mgr.profileReady)
                    }

                    if mgr.dsrunning {
                        HStack {
                            Text("\(Int(mgr.dsprogress * 100))%")
                            ProgressView()
                        }
                        if !mgr.dsstatus.isEmpty {
                            Text(mgr.dsstatus)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Button("Cancel Exploit", role: .destructive) {
                            mgr.cancelRun()
                        }
                    } else if mgr.dsattempted && mgr.dsfailed {
                        if !mgr.dsstatus.isEmpty {
                            Text(mgr.dsstatus)
                                .font(.footnote)
                                .foregroundColor(.red)
                        }
                    }

                    if !mgr.profileReady && !mgr.dsrunning && !mgr.dsready {
                        Text(L("Unsupported device or iOS build: no signed profile available"))
                            .font(.footnote)
                            .foregroundColor(.red)
                        Text(String(format: "%@ / %@", String(cString: lara_profile_current_machine()), String(cString: lara_profile_current_build())))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .monospaced()
                        Button(action: { fetchSignedProfile() }) {
                            if fetchingProfile {
                                HStack { Text(L("Fetching Signed Profile...")); ProgressView() }
                            } else {
                                Text(L("Fetch Signed Profile"))
                            }
                        }
                        .disabled(fetchingProfile)
                    }

                    if !mgr.hasOffsets {
                        Button {
                            guard !dlingkcache else { return }
                            dlingkcache = true
                            DispatchQueue.global(qos: .userInitiated).async {
                                let fetched = fetchkcache()
                                if fetched {
                                    let dlkc = dlkcache()
                                    DispatchQueue.main.async {
                                        mgr.hasOffsets = dlkc
                                        dlingkcache = false
                                    }
                                    return
                                }
                                DispatchQueue.main.async {
                                    mgr.hasOffsets = false
                                    dlingkcache = false
                                }
                            }
                        } label: {
                            if dlingkcache {
                                HStack { Text("Fetching Kernelcache..."); ProgressView() }
                            } else {
                                Text("Fetch Kernelcache")
                            }
                        }
                        .disabled(dlingkcache || !mgr.dsready)
                    }
                }

                Section(header: HeaderLabel(text: "Runtime Patcher", icon: "wrench.and.screwdriver")) {
                    NavigationLink(destination: RuntimePatcherView()) {
                        Label("Open Runtime Patcher", systemImage: "link")
                    }
                    .disabled(!mgr.dsready)
                }
            }
            .navigationTitle("lara")
        }
        .onAppear {
            if !mgr.profileReady && !fetchingProfile {
                fetchSignedProfile()
            }
        }
    }

    private func fetchSignedProfile() {
        guard !fetchingProfile else { return }
        fetchingProfile = true
        RemoteProfileUpdater.shared.refreshProfile { ok, status in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
                print("[profileui] fetch result=\(ok ? 1 : 0) status=\(status) ready=\(mgr.profileReady ? 1 : 0)")
                fflush(stdout)
            }
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(laramgr())
}
