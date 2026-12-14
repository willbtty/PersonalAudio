import Foundation
import UIKit

/// Identifies this phone to Audiobookshelf so its sessions page shows a sensible device.
enum DeviceIdentity {
    static var deviceId: String {
        let key = "deviceIdentity.id"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    static func payload() -> DeviceInfoPayload {
        DeviceInfoPayload(
            deviceId: deviceId,
            clientName: "PersonalAudio",
            clientVersion: appVersion,
            manufacturer: "Apple",
            model: UIDevice.current.model,
            osName: UIDevice.current.systemName,
            osVersion: UIDevice.current.systemVersion
        )
    }
}
