import SwiftUI
import CoreImage.CIFilterBuiltins

struct WifiView: View {
    @EnvironmentObject var app: AppState
    @State private var editing: (id: String, what: String)?
    @State private var text = ""
    @State private var qr: (ssid: String, payload: String, key: String)?

    var body: some View {
        Loader(load: { api in try await api.get("wifi") }) { d in
            let bands = Dictionary(uniqueKeysWithValues: d["radios"].array.map { ($0["id"].string, band($0["band"].string)) })
            List {
                ForEach(d["networks"].array.filter { !$0["guest"].bool }, id: \.["id"].string) { n in
                    let id = n["id"].string
                    Section("\(n["ssid"].string) · \(bands[n["radio"].string] ?? "") · \(n["clients"].array.count) connected") {
                        Toggle("On", isOn: Binding(get: { n["enabled"].bool }, set: { on in
                            app.act(on ? "WiFi on" : "WiFi off") { try await app.api.change("wifi_set", ["id": id, "enabled": on]) }
                        })).disabled(app.role == "viewer")
                        if app.role != "viewer" {
                            Button("Change name") { text = n["ssid"].string; editing = (id, "ssid") }
                            Button("Change password") { text = ""; editing = (id, "key") }
                        }
                        Button("Share with QR") { share(id) }
                    }
                }
                let g = d["guest"]
                Section("Guest WiFi") {
                    if g["exists"].bool {
                        let gn = g["networks"].array
                        Toggle(isOn: Binding(get: { g["enabled"].bool }, set: { on in
                            app.act(on ? "Guest WiFi on" : "Guest WiFi off") { try await app.api.change("guest_enable", ["on": on]) }
                        })) {
                            Text(gn.first?["ssid"].string ?? "Guest WiFi")
                                .subtitle(g["enabled"].bool ? "On · \(gn.reduce(0) { $0 + $1["clients"].array.count }) connected" : "Off")
                        }.disabled(app.role == "viewer")
                        if let gid = gn.first?["id"].string { Button("Share with QR") { share(gid) } }
                    } else if app.role != "viewer" {
                        Text("A separate network for visitors: internet only, no access to your devices.").font(.footnote).foregroundStyle(.secondary)
                        Button("Set up guest WiFi") {
                            app.act("Guest WiFi on") { try await app.api.change("guest_setup", ["ssid": "Guest", "enabled": true]) }
                        }
                    }
                }
                Section("Radios") {
                    ForEach(d["radios"].array, id: \.["id"].string) { r in
                        LabeledContent(band(r["band"].string), value: "Channel \(r["channel"].string) · \(r["htmode"].string)")
                    }
                    if app.role != "viewer" {
                        Button("Restart WiFi") { app.act("WiFi restarting") { try await app.api.post("wifi_restart") } }
                    }
                }
            }
        }
        .navigationTitle("WiFi")
        .alert(editing?.what == "key" ? "New WiFi password" : "WiFi name", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if editing?.what == "key" { SecureField("8–63 characters", text: $text) } else { TextField("Name", text: $text) }
            Button("Save") {
                guard let e = editing else { return }
                let v = text
                app.act("Saved") { try await app.api.change("wifi_set", ["id": e.id, e.what: v]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(editing?.what == "key" ? "Devices must reconnect with the new password." : "Devices must join the new name.") }
        .sheet(isPresented: Binding(get: { qr != nil }, set: { if !$0 { qr = nil } })) {
            if let qr {
                VStack(spacing: 16) {
                    Text(qr.ssid).font(.title2.bold())
                    if let img = qrImage(qr.payload) { Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 260, height: 260) }
                    Text("Scan with a phone camera to join.").foregroundStyle(.secondary)
                    Text("Password: \(qr.key)").font(.callout.monospaced()).textSelection(.enabled)
                }.padding().presentationDetents([.medium, .large])
            }
        }
    }

    private func share(_ id: String) {
        Task {
            do {
                let full = try await app.api.get("wifi", "reveal=1")
                let all = full["networks"].array + full["guest"]["networks"].array
                guard let n = all.first(where: { $0["id"].string == id }) else { return }
                func esc(_ s: String) -> String { s.replacingOccurrences(of: #"([\\;,:"])"#, with: #"\\$1"#, options: .regularExpression) }
                let enc = n["encryption"].string
                let t = enc == "none" ? "nopass" : (enc.hasPrefix("sae") && !enc.contains("mixed") ? "SAE" : "WPA")
                qr = (n["ssid"].string, "WIFI:T:\(t);S:\(esc(n["ssid"].string));P:\(esc(n["key"].string));H:\(n["hidden"].bool);;", n["key"].string)
            } catch { app.show("Failed: " + error.localizedDescription) }
        }
    }

    private func qrImage(_ s: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func band(_ b: String) -> String { ["2g": "2.4 GHz", "5g": "5 GHz", "6g": "6 GHz"][b] ?? b }
}
