import AppKit
import AVFoundation

struct BundleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct BundleSources {
    let cameras: [AVCaptureDevice]
    let microphones: [AVCaptureDevice]
    let systemAudio: Bool

    var quality = Settings.shared.recordQuality
    var fps = Settings.shared.recordFPS
    var countdown = Settings.shared.recordCountdown
    var display: CGDirectDisplayID?
    var folder = Settings.shared.saveFolderURL
    var title = ""

    static func discover() -> BundleSources {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .externalUnknown]
        if #available(macOS 14, *) { types = [.builtInWideAngleCamera, .external, .continuityCamera] }
        if #available(macOS 13, *) { types.append(.deskViewCamera) }
        let cameras = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                       position: .unspecified).devices
        var audioTypes: [AVCaptureDevice.DeviceType] = [.builtInMicrophone, .externalUnknown]
        if #available(macOS 14, *) { audioTypes = [.microphone, .external] }
        let mics = AVCaptureDevice.DiscoverySession(deviceTypes: audioTypes, mediaType: .audio,
                                                    position: .unspecified).devices
        return BundleSources(cameras: cameras, microphones: mics, systemAudio: true)
    }

    func authorize() async throws {
        if !cameras.isEmpty, !(await AVCaptureDevice.requestAccess(for: .video)) {
            throw BundleError("Enable ScreenMaster in System Settings → Privacy & Security → Camera.")
        }
        if !microphones.isEmpty, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            throw BundleError("Enable ScreenMaster in System Settings → Privacy & Security → Microphone.")
        }
    }
}
