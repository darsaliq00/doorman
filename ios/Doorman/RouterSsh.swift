import Foundation
import Tsbridge

/// SSH to a router with its admin password (setting up Doorman, mesh WiFi).
/// The password is only kept for the connection; it is never saved.
///
/// The router's SSH key is remembered after the first connection: if another
/// machine answers at that address later, it isn't sent the password.
enum RouterSsh {
    /// `keyName`: what the key is remembered under, when the router's address changes.
    /// `only`: the only keys to accept, when they are already known from elsewhere.
    static func connect(_ host: String, port: Int = 22, user: String, password: String, keyName: String? = nil, only: [String] = []) async throws -> String {
        let name = "ssh_key_" + (keyName ?? host)
        let known = only.isEmpty ? UserDefaults.standard.string(forKey: name) ?? "" : only.joined(separator: " ")
        let key: String = try await Tailnet.run {
            var e: NSError?
            let k = TsbridgeSSHConnectKeys(host, port, user, password, known, &e)
            if let e { throw AppError(e.localizedDescription) }
            return k
        }
        UserDefaults.standard.set(key, forKey: name)
        return key
    }

    /// The command's output and exit code.
    static func run(_ cmd: String, _ input: Data? = nil) async throws -> (text: String, code: Int) {
        let out: String = try await Tailnet.run {
            var e: NSError?
            let s = TsbridgeSSHRun(cmd, input, &e)
            if let e { throw AppError(e.localizedDescription) }
            return s
        }
        guard let r = out.range(of: "\n@@exit ", options: .backwards) else { return (out, 0) }
        return (String(out[..<r.lowerBound]), Int(out[r.upperBound...].trimmed) ?? 0)
    }

    /// Copy one of the app's scripts to the router.
    static func upload(_ resource: String, to path: String) async throws {
        guard let u = Bundle.main.url(forResource: resource, withExtension: "sh"), let s = try? String(contentsOf: u) else {
            throw AppError("The setup script is missing from the app")
        }
        _ = try await run("cat > \(path)", Data(s.replacingOccurrences(of: "\r", with: "").utf8))
    }

    static func close() { TsbridgeSSHClose() }
    static func forget(_ keyName: String) { UserDefaults.standard.removeObject(forKey: "ssh_key_" + keyName) }
    static func remember(_ key: String, as keyName: String) { UserDefaults.standard.set(key, forKey: "ssh_key_" + keyName) }
}

extension Substring {
    var trimmed: String { String(self).trimmed }
}
