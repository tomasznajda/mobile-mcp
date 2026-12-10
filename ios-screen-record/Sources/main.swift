import AVFoundation
import CoreMediaIO
import Foundation

struct Options {
    var udid: String?
    var output: String?
    var duration: Double?
    var list = false
}

let usage = """
    Records the screen of a USB-connected iPhone from the Mac side, like QuickTime.
    The iPhone screen must be awake: a sleeping iPhone sends no video.

    Usage:
      ios-screen-record --list
      ios-screen-record [--udid <udid or device name>] [--duration <seconds>] -o <file.mp4|file.mov>

    Without --duration it records until it gets SIGINT or SIGTERM.
    Prints "recording started" on stderr once the first frame arrives,
    and the saved file path on stdout when done.

    Starting the capture and exiting briefly reconnect the iPhone's USB link,
    so tools that keep a connection to it (like the mobilecli daemon) need a restart.
    """

let firstFrameTimeout: TimeInterval = 15

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(code)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

func parseOptions() -> Options {
    var options = Options()
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        switch arg {
        case "--list": options.list = true
        case "--udid":
            guard let value = args.next() else { fail("--udid needs a value") }
            options.udid = value
        case "-o", "--output":
            guard let value = args.next() else { fail("\(arg) needs a value") }
            options.output = value
        case "--duration":
            guard let value = args.next().flatMap(Double.init), value > 0 else { fail("--duration needs a positive number") }
            options.duration = value
        case "-h", "--help":
            print(usage)
            exit(0)
        default: fail("unknown argument \(arg)\n\n\(usage)")
        }
    }
    return options
}

/// Makes macOS publish USB-connected iOS screens as capture devices, which it hides by default.
func allowScreenCaptureDevices() {
    var address = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    var allow: UInt32 = 1
    let status = CMIOObjectSetPropertyData(
        CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow
    )
    if status != 0 { fail("could not enable iOS screen capture devices (CoreMediaIO status \(status))") }
}

func normalized(_ id: String) -> String {
    id.lowercased().replacingOccurrences(of: "-", with: "")
}

func iosScreenDevices() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
}

/// The capture device ID is not the UDID, so a UDID is resolved to the device name Xcode knows.
func deviceName(forUDID udid: String) -> String? {
    let jsonURL = FileManager.default.temporaryDirectory.appendingPathComponent("ios-screen-record-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: jsonURL) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["devicectl", "list", "devices", "--json-output", jsonURL.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    process.waitUntilExit()
    guard
        let data = try? Data(contentsOf: jsonURL),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let devices = (root["result"] as? [String: Any])?["devices"] as? [[String: Any]]
    else { return nil }
    let device = devices.first {
        (($0["hardwareProperties"] as? [String: Any])?["udid"] as? String).map(normalized) == normalized(udid)
    }
    return (device?["deviceProperties"] as? [String: Any])?["name"] as? String
}

/// iOS screens appear a moment after they are allowed, so this waits for them on the run loop.
func waitForDevices(matching udid: String?, timeout: TimeInterval) -> [AVCaptureDevice] {
    let name = udid.flatMap(deviceName(forUDID:))
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        let devices = iosScreenDevices()
        let matches = udid.map { id in
            devices.filter { normalized($0.uniqueID) == normalized(id) || $0.localizedName == id || $0.localizedName == name }
        } ?? devices
        if !matches.isEmpty { return matches }
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    } while Date() < deadline
    return []
}

func ensureCameraAccess() {
    let denied = "camera access denied; allow it for your terminal app in System Settings › Privacy & Security › Camera"
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: return
    case .notDetermined:
        log("waiting for camera permission: allow it in the macOS prompt for your terminal app")
        var answer: Bool?
        AVCaptureDevice.requestAccess(for: .video) { granted in DispatchQueue.main.async { answer = granted } }
        while answer == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        if answer != true { fail(denied) }
    default:
        fail(denied)
    }
}

/// Writes frames as they arrive. iPhones only send a frame when the screen changes, so on stop the
/// last frame is repeated at the stop time to give the video its real length.
final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "ios-screen-record.frames")
    private let url: URL
    private let fileType: AVFileType
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var lastFrame: CMSampleBuffer?
    private var stopping = false
    private let started: () -> Void
    private let finished: (Error?) -> Void
    private(set) var hasStarted = false

    init(url: URL, started: @escaping () -> Void, finished: @escaping (Error?) -> Void) {
        self.url = url
        self.fileType = url.pathExtension.lowercased() == "mov" ? .mov : .mp4
        self.started = started
        self.finished = finished
    }

    func start(device: AVCaptureDevice) throws {
        let deviceInput = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(deviceInput) else { fail("cannot use \(device.localizedName) as an input") }
        session.addInput(deviceInput)
        videoOutput.alwaysDiscardsLateVideoFrames = false
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(videoOutput) else { fail("cannot add a video output") }
        session.addOutput(videoOutput)
        session.commitConfiguration()
        session.startRunning()
    }

    func stop() {
        queue.async { [self] in
            guard let writer, let input, let lastFrame, !stopping else {
                if !hasStarted { fail("stopped before the first frame arrived", code: 130) }
                return
            }
            stopping = true
            let end = CMClockGetTime(session.synchronizationClock ?? CMClockGetHostTimeClock())
            if end > CMSampleBufferGetPresentationTimeStamp(lastFrame), input.isReadyForMoreMediaData,
                let closing = retimed(lastFrame, to: end)
            {
                input.append(closing)
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: end)
            writer.finishWriting { [self] in
                session.stopRunning()
                finished(writer.status == .completed ? nil : writer.error)
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopping else { return }
        if writer == nil, !startWriting(with: sampleBuffer) { return }
        guard let input, input.isReadyForMoreMediaData else { return }
        input.append(sampleBuffer)
        lastFrame = sampleBuffer
    }

    private func startWriting(with firstFrame: CMSampleBuffer) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(firstFrame) else { return false }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 12_000_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: 60,
                ],
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { fail("cannot write video to \(url.path)") }
            writer.add(input)
            guard writer.startWriting() else { fail("cannot write \(url.path): \(writer.error?.localizedDescription ?? "unknown error")") }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(firstFrame))
            self.writer = writer
            self.input = input
        } catch {
            fail("cannot write \(url.path): \(error.localizedDescription)")
        }
        DispatchQueue.main.async { [self] in
            hasStarted = true
            log("recording started (\(size.width)x\(size.height))")
            started()
        }
        return true
    }

    private func retimed(_ buffer: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: buffer, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        return copy
    }
}

let options = parseOptions()
allowScreenCaptureDevices()

if options.list {
    for device in waitForDevices(matching: nil, timeout: 3) {
        print("\(device.uniqueID)\t\(device.localizedName)")
    }
    exit(0)
}

guard let outputPath = options.output else { fail("missing -o <file>\n\n\(usage)") }
let target = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath).standardizedFileURL
try? FileManager.default.removeItem(at: target)

ensureCameraAccess()

let devices = waitForDevices(matching: options.udid, timeout: 10)
guard !devices.isEmpty else {
    fail(options.udid.map { "no iOS screen found for \($0); is it connected by USB?" }
        ?? "no iOS screen found; is an iPhone connected by USB?")
}
guard devices.count == 1 else {
    fail("more than one iOS screen found, pass --udid:\n" + devices.map { "  \($0.uniqueID)\t\($0.localizedName)" }.joined(separator: "\n"))
}

var recorder: Recorder!
recorder = Recorder(url: target, started: {
    if let duration = options.duration {
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { recorder.stop() }
    }
}, finished: { error in
    if let error { fail("recording failed: \(error.localizedDescription)") }
    print(target.path)
    exit(0)
})

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { recorder.stop() }
    source.resume()
    signalSources.append(source)
}

do {
    try recorder.start(device: devices[0])
} catch {
    fail("could not start recording: \(error.localizedDescription)")
}

DispatchQueue.main.asyncAfter(deadline: .now() + firstFrameTimeout) {
    if !recorder.hasStarted {
        fail("no video from the iPhone within \(Int(firstFrameTimeout)) s, its screen is probably asleep; wake it with the HOME button, then swipe up from the bottom edge")
    }
}

dispatchMain()
