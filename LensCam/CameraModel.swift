import AVFoundation
import Combine
import Photos
import UIKit

enum FlashSetting: Int {
    case off = 0, auto = 1, on = 2

    var next: FlashSetting {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }

    var symbol: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.a"
        case .on: return "bolt.fill"
        }
    }

    var captureMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
}

struct Lens: Identifiable {
    let id: Int
    let label: String
    let device: AVCaptureDevice
}

final class CameraModel: NSObject, ObservableObject {

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "lenscam.session")

    private var currentInput: AVCaptureDeviceInput?
    private var processors: [PhotoProcessor] = []

    @Published var isAuthorized = false
    @Published var isConfigured = false
    @Published var errorText: String?

    @Published var lenses: [Lens] = []
    @Published var selectedLens = 0
    @Published var position: AVCaptureDevice.Position = .back

    @Published var zoomFactor: CGFloat = 1
    @Published var maxZoom: CGFloat = 8

    @Published var flash: FlashSetting = .off
    @Published var timerSeconds = 0
    @Published var showGrid = true
    @Published var countdown: Int?

    @Published var exposureBias: Float = 0
    @Published var isManualExposure = false
    @Published var isoValue: Float = 100
    @Published var shutterSeconds: Double = 1.0 / 120.0
    @Published var isoRange: ClosedRange<Float> = 20...1600
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000.0)...0.5

    @Published var lastPhoto: UIImage?
    @Published var isCapturing = false

    // MARK: - 权限与启动

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            isAuthorized = true
            bootstrap()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    self.isAuthorized = granted
                    if granted { self.bootstrap() }
                }
            }
        default:
            isAuthorized = false
        }
    }

    private func bootstrap() {
        sessionQueue.async {
            self.configureSession()
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.isConfigured = true
            }
        }
    }

    // MARK: - 会话配置

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        if session.outputs.isEmpty, session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }

        let backLenses = buildLenses(for: .back)

        if let first = backLenses.first {
            attach(device: first.device)
        }

        session.commitConfiguration()

        DispatchQueue.main.async {
            self.lenses = backLenses
            self.selectedLens = 0
            self.position = .back
            if let device = backLenses.first?.device {
                self.refreshRanges(for: device)
            }
        }
    }

    private func attach(device: AVCaptureDevice) {
        if let input = currentInput {
            session.removeInput(input)
            currentInput = nil
        }
        if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
            session.addInput(input)
            currentInput = input
        } else {
            DispatchQueue.main.async { self.errorText = "无法打开这枚镜头" }
        }
    }

    private func buildLenses(for position: AVCaptureDevice.Position) -> [Lens] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if position == .back {
            types.append(.builtInUltraWideCamera)
            types.append(.builtInTelephotoCamera)
        }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types,
                                                         mediaType: .video,
                                                         position: position)
        let devices = discovery.devices
        guard let wide = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) else {
            return []
        }
        let wideFOV = Double(max(wide.activeFormat.videoFieldOfView, 1))

        var items: [Lens] = devices.map { device in
            let fov = Double(max(device.activeFormat.videoFieldOfView, 1))
            let ratio = tan(wideFOV * .pi / 360) / tan(fov * .pi / 360)
            var label: String
            if device.deviceType == .builtInWideAngleCamera {
                label = "1x"
            } else if ratio > 0.2 && ratio < 12 {
                let rounded = (ratio * 2).rounded() / 2
                label = rounded == floor(rounded) ? "\(Int(rounded))x" : String(format: "%.1fx", rounded)
            } else {
                label = device.deviceType == .builtInUltraWideCamera ? "0.5x" : "2x"
            }
            return Lens(id: 0, label: label, device: device)
        }

        items.sort { lhs, rhs in
            let l = Double(lhs.label.dropLast()) ?? 1
            let r = Double(rhs.label.dropLast()) ?? 1
            return l < r
        }
        return items.enumerated().map { index, item in
            Lens(id: index, label: item.label, device: item.device)
        }
    }

    // MARK: - 镜头切换

    func selectLens(index: Int) {
        guard index != selectedLens, index >= 0, index < lenses.count else { return }
        let device = lenses[index].device
        sessionQueue.async {
            self.session.beginConfiguration()
            self.attach(device: device)
            self.session.commitConfiguration()
            DispatchQueue.main.async {
                self.selectedLens = index
                self.zoomFactor = 1
                self.refreshRanges(for: device)
            }
        }
    }

    func flip() {
        let target: AVCaptureDevice.Position = position == .back ? .front : .back
        sessionQueue.async {
            let list = self.buildLenses(for: target)
            guard let chosen = list.first(where: { $0.device.deviceType == .builtInWideAngleCamera }) ?? list.first else {
                DispatchQueue.main.async { self.errorText = "找不到这枚镜头" }
                return
            }
            self.session.beginConfiguration()
            self.attach(device: chosen.device)
            self.session.commitConfiguration()
            DispatchQueue.main.async {
                self.lenses = list
                self.selectedLens = 0
                self.position = target
                self.zoomFactor = 1
                self.refreshRanges(for: chosen.device)
            }
        }
    }

    private func refreshRanges(for device: AVCaptureDevice) {
        maxZoom = min(device.maxAvailableVideoZoomFactor, 8)
        let format = device.activeFormat
        isoRange = format.minISO...format.maxISO
        let minSeconds = CMTimeGetSeconds(format.minExposureDuration)
        let maxSeconds = CMTimeGetSeconds(format.maxExposureDuration)
        shutterRange = minSeconds...maxSeconds
        isoValue = min(max(isoValue, isoRange.lowerBound), isoRange.upperBound)
        shutterSeconds = min(max(shutterSeconds, shutterRange.lowerBound), shutterRange.upperBound)
        if isManualExposure, let device = currentInput?.device {
            applyManualExposure(device: device)
        }
    }

    // MARK: - 变焦

    func setZoom(_ factor: CGFloat) {
        guard let device = currentInput?.device else { return }
        let clamped = max(1, min(factor, maxZoom))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        } catch {
            return
        }
        zoomFactor = clamped
    }

    func zoom(by scale: CGFloat) {
        setZoom(zoomFactor * scale)
    }

    // MARK: - 对焦与测光

    func focus(devicePoint: CGPoint) {
        guard let device = currentInput?.device else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExposure) {
                device.exposurePointOfInterest = devicePoint
                if !isManualExposure {
                    device.exposureMode = .autoExpose
                }
            }
            device.unlockForConfiguration()
        } catch {
            return
        }
    }

    func setExposureBias(_ bias: Float) {
        guard let device = currentInput?.device else { return }
        let clamped = max(device.minExposureTargetBias, min(bias, device.maxExposureTargetBias))
        do {
            try device.lockForConfiguration()
            if !isManualExposure {
                device.setExposureTargetBias(clamped, completionHandler: nil)
            }
            device.unlockForConfiguration()
        } catch {
            return
        }
        exposureBias = clamped
    }

    // MARK: - 手动曝光

    func toggleManualExposure() {
        guard let device = currentInput?.device else { return }
        isManualExposure.toggle()
        do {
            try device.lockForConfiguration()
            if isManualExposure {
                let format = device.activeFormat
                isoValue = min(max(isoValue, format.minISO), format.maxISO)
                let seconds = min(max(shutterSeconds, CMTimeGetSeconds(format.minExposureDuration)),
                                  CMTimeGetSeconds(format.maxExposureDuration))
                shutterSeconds = seconds
                device.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                                             iso: isoValue,
                                             completionHandler: nil)
            } else {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch {
            isManualExposure.toggle()
        }
    }

    func setISO(_ iso: Float) {
        isoValue = iso
        guard isManualExposure, let device = currentInput?.device else { return }
        applyManualExposure(device: device)
    }

    func setShutter(_ seconds: Double) {
        shutterSeconds = seconds
        guard isManualExposure, let device = currentInput?.device else { return }
        applyManualExposure(device: device)
    }

    private func applyManualExposure(device: AVCaptureDevice) {
        let format = device.activeFormat
        let minSeconds = CMTimeGetSeconds(format.minExposureDuration)
        let maxSeconds = CMTimeGetSeconds(format.maxExposureDuration)
        let seconds = min(max(shutterSeconds, minSeconds), maxSeconds)
        let iso = min(max(isoValue, format.minISO), format.maxISO)
        do {
            try device.lockForConfiguration()
            device.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                                         iso: iso,
                                         completionHandler: nil)
            device.unlockForConfiguration()
        } catch {
            return
        }
    }

    // MARK: - 拍摄

    func capture() {
        guard currentInput != nil else { return }
        if timerSeconds > 0 {
            countdown = timerSeconds
            tick()
        } else {
            performCapture()
        }
    }

    private func tick() {
        guard let value = countdown, value > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let current = self.countdown else { return }
            if current > 1 {
                self.countdown = current - 1
                self.tick()
            } else {
                self.countdown = nil
                self.performCapture()
            }
        }
    }

    private func performCapture() {
        guard let device = currentInput?.device, !isCapturing else { return }
        isCapturing = true

        let settings = AVCapturePhotoSettings()
        settings.flashMode = device.hasFlash ? flash.captureMode : .off
        if let connection = photoOutput.connection(with: .video) {
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
            if position == .front, connection.isVideoMirroringSupported {
                connection.isVideoMirrored = true
            }
        }

        let processor = PhotoProcessor { [weak self] image, data, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isCapturing = false
                if let error = error {
                    self.errorText = "拍摄失败：\(error.localizedDescription)"
                    return
                }
                if let image = image { self.lastPhoto = image }
                if let data = data { self.saveToLibrary(data: data) }
            }
        }

        processors.append(processor)
        if processors.count > 24 {
            processors.removeFirst(processors.count - 24)
        }
        photoOutput.capturePhoto(with: settings, delegate: processor)
    }

    // MARK: - 存相册

    private func saveToLibrary(data: Data) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.errorText = "没有相册写入权限，去设置里打开" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }, completionHandler: { success, error in
                if !success {
                    DispatchQueue.main.async {
                        self.errorText = "保存到相册失败：\(error?.localizedDescription ?? "未知原因")"
                    }
                }
            })
        }
    }
}

final class PhotoProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (UIImage?, Data?, Error?) -> Void
    private var finished = false

    init(completion: @escaping (UIImage?, Data?, Error?) -> Void) {
        self.completion = completion
        super.init()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard !finished else { return }
        finished = true
        if let error = error {
            completion(nil, nil, error)
            return
        }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            completion(nil, nil, nil)
            return
        }
        completion(image, data, nil)
    }
}