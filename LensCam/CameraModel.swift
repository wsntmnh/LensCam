import AVFoundation
import Combine
import CoreImage
import Photos
import UIKit

enum CaptureRatio: String, CaseIterable, Identifiable {
    case fourThree = "4:3"
    case square = "1:1"
    case wide = "16:9"

    var id: String { rawValue }

    /// 竖屏下的 宽/高
    var value: Double {
        switch self {
        case .fourThree: return 3.0 / 4.0
        case .square: return 1.0
        case .wide: return 9.0 / 16.0
        }
    }
}

enum GuideStyle: String, CaseIterable, Identifiable {
    case none = "关"
    case thirds = "三分"
    case golden = "黄金"
    case center = "中心"
    case symmetric = "对称"

    var id: String { rawValue }
}

struct ShotSuggestion: Equatable {
    var title: String
    var detail: String
    var zoom: CGFloat?
    var lookID: String?
}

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

enum PreviewMode {
    case metal
    case layer
}

struct Lens: Identifiable {
    let id: Int
    let label: String
    let device: AVCaptureDevice
}

final class CameraModel: NSObject, ObservableObject {

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let sessionQueue = DispatchQueue(label: "lenscam.session")
    private let videoQueue = DispatchQueue(label: "lenscam.video")
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private var currentInput: AVCaptureDeviceInput?
    private var processors: [PhotoProcessor] = []
    private var lastSuggestionAt: Date?

    let renderer: PreviewRenderer?

    @Published var previewMode: PreviewMode = .metal
    @Published var debugLine = ""
    private var frameCount = 0
    private var fpsSeen = 0
    private var restartAttempt = 0
    private var stallDrawn = -1
    private var stallCount = 0
    private var statsTimer: Timer?

    // 权限
    @Published var isAuthorized = false
    @Published var errorText: String?

    // 镜头与参数
    @Published var lenses: [Lens] = []
    @Published var selectedLens = 0
    @Published var position: AVCaptureDevice.Position = .back
    @Published var zoomFactor: CGFloat = 1
    @Published var maxZoom: CGFloat = 8

    // 拍摄设置
    @Published var flash: FlashSetting = .off
    @Published var timerSeconds = 0
    @Published var ratio: CaptureRatio = .fourThree
    @Published var guide: GuideStyle = .thirds
    @Published var showDateStamp = false
    @Published var countdown: Int?
    @Published var isCapturing = false
    @Published var lastPhoto: UIImage?

    // 胶片
    @Published var look: FilmLook = FilmLook.original { didSet { syncRenderer() } }
    @Published var lookIntensity: Double = 1 { didSet { syncRenderer() } }

    // 构图建议
    @Published var suggestion: ShotSuggestion?
    @Published var aiInsight: AIInsight?
    private let analyzer = SceneAnalyzer()
    private var lastAISignature = ""
    @Published var guideHint: String?
    @Published var faceCount = 0
    @Published var suggestionHidden = false

    // 手动曝光
    @Published var exposureBias: Float = 0
    @Published var isManualExposure = false
    @Published var isoValue: Float = 100
    @Published var shutterSeconds: Double = 1.0 / 120.0
    @Published var isoRange: ClosedRange<Float> = 20...1600
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000.0)...0.5

    override init() {
        renderer = PreviewRenderer()
        super.init()
    }

    // MARK: - 启动与配置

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
            // metadataObjectTypes 必须在会话跑起来、且已有连接之后才设，否则会被静默忽略
            if self.metadataOutput.connection(with: .video) != nil,
               self.metadataOutput.availableMetadataObjectTypes.contains(.face) {
                self.metadataOutput.metadataObjectTypes = [.face]
            }
            DispatchQueue.main.async {
                self.startStats()
                self.armPreviewWatchdog()
            }
        }
    }

    /// 启动后逐级自检：没帧就重启会话（最多两次，第二次换 high 预设），有帧但没上屏就退回系统预览层
    private func armPreviewWatchdog() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            if self.frameCount == 0 {
                if self.restartAttempt < 2 {
                    self.restartAttempt += 1
                    self.rebuildSession()
                } else {
                    self.previewMode = .layer
                }
            } else if self.previewMode == .metal,
                      self.renderer?.gpuError != nil || (self.renderer?.presentedCount ?? 0) == 0 {
                self.previewMode = .layer
            }
        }
    }

    private func rebuildSession() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
            if self.restartAttempt >= 2 {
                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                if self.session.outputs.contains(self.metadataOutput) {
                    self.session.removeOutput(self.metadataOutput)
                }
                self.session.commitConfiguration()
            }
            self.session.startRunning()
            DispatchQueue.main.async { self.armPreviewWatchdog() }
        }
    }

    /// 每秒刷新一次屏上诊断信息
    private func startStats() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let total = self.frameCount
            let fps = total - self.fpsSeen
            self.fpsSeen = total
            let run = self.session.isRunning ? 1 : 0
            let conn = self.videoOutput.connection(with: .video)?.isEnabled == true ? 1 : 0
            let dev = self.currentInput?.device.localizedName ?? "-"
            let mode = self.previewMode == .metal ? "M" : "L"
            let drawn = self.renderer?.presentedCount ?? 0
            let gpu = self.renderer?.gpuError.map { String($0.prefix(28)) } ?? "-"
            self.debugLine = "auth:\(self.isAuthorized ? 1 : 0) run:\(run) conn:\(conn) fps:\(fps) drawn:\(drawn) \(mode) gpu:\(gpu)"

            // 有帧但画不上去（画的数量不再增长或 GPU 报错）就退回系统预览
            if self.previewMode == .metal {
                if self.stallDrawn == drawn && fps > 0 {
                    self.stallCount += 1
                } else {
                    self.stallDrawn = drawn
                    self.stallCount = 0
                }
                if self.stallCount >= 2 || self.renderer?.gpuError != nil {
                    self.previewMode = .layer
                }
            }
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        let backLenses = buildLenses(for: .back)
        let startIndex = defaultIndex(in: backLenses)
        if backLenses.indices.contains(startIndex) {
            attach(device: backLenses[startIndex].device)
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }

        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: videoQueue)
        }

        if session.canAddOutput(videoOutput) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            session.addOutput(videoOutput)
            // 代理必须在 addOutput 之后设置，否则有时收不到回调
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            videoOutput.connection(with: .video)?.isEnabled = true
        } else {
            DispatchQueue.main.async { self.previewMode = .layer }
        }

        session.commitConfiguration()

        DispatchQueue.main.async {
            self.lenses = backLenses
            self.selectedLens = startIndex
            self.position = .back
            if let device = backLenses.dropFirst(startIndex).first?.device {
                self.refreshRanges(for: device)
            }
            self.syncRenderer()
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

    /// 默认用 1x（广角主摄），不再默认跳到超广角
    private func defaultIndex(in list: [Lens]) -> Int {
        list.firstIndex { $0.device.deviceType == .builtInWideAngleCamera } ?? 0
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
        guard let wide = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) else { return [] }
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
            (Double(lhs.label.dropLast()) ?? 1) < (Double(rhs.label.dropLast()) ?? 1)
        }
        return items.enumerated().map { Lens(id: $0.offset, label: $0.element.label, device: $0.element.device) }
    }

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
            let index = self.defaultIndex(in: list)
            DispatchQueue.main.async {
                self.lenses = list
                self.selectedLens = index
                self.position = target
                self.zoomFactor = 1
                self.refreshRanges(for: chosen.device)
                self.syncRenderer()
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
    }

    // MARK: - 胶片预览

    private func syncRenderer() {
        renderer?.configure(look: look, intensity: lookIntensity, mirrored: position == .front)
    }

    // MARK: - 变焦 / 对焦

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

    /// 竖屏预览坐标（0..1）换算到传感器坐标
    func focus(normalized point: CGPoint) {
        guard let device = currentInput?.device else { return }
        let devicePoint = CGPoint(x: min(max(point.y, 0.02), 0.98),
                                  y: min(max(1 - point.x, 0.02), 0.98))
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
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
        let seconds = min(max(shutterSeconds, CMTimeGetSeconds(format.minExposureDuration)),
                          CMTimeGetSeconds(format.maxExposureDuration))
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

    // MARK: - 建议

    func adoptSuggestion() {
        guard let suggestion = suggestion else { return }
        if let zoom = suggestion.zoom {
            setZoom(zoom)
        }
        if let id = suggestion.lookID {
            look = FilmLook.look(id: id)
        }
    }

    private func applyAI(_ insight: AIInsight) {
        aiInsight = insight
        guard !suggestionHidden else { return }

        let signature = "\(insight.sceneLabel)|\(insight.score)|\(insight.compositionHint)"
        guard signature != lastAISignature else { return }
        lastAISignature = signature

        var detail = insight.detail
        if insight.lookID != "original" {
            detail += "（推荐「\(FilmLook.look(id: insight.lookID).name)」）"
        }
        suggestion = ShotSuggestion(title: "AI · \(insight.sceneLabel) · \(insight.score) 分",
                                    detail: detail,
                                    zoom: insight.zoom,
                                    lookID: insight.lookID == "original" ? nil : insight.lookID)
        guideHint = insight.compositionHint
    }

    private func updateSuggestion(faceCount: Int, subjectX: CGFloat) {
        self.faceCount = faceCount
        guard !suggestionHidden else { return }
        // 已经有 AI 结果就交给 AI，不再用规则覆盖
        if aiInsight != nil { return }

        let now = Date()
        if let last = lastSuggestionAt, now.timeIntervalSince(last) < 1.5 { return }
        lastSuggestionAt = now

        if faceCount > 0 {
            suggestion = ShotSuggestion(title: "\(faceCount) 张人脸 · 建议 2x 人像",
                                        detail: "人像用 2x 主体更突出，「奶油」更贴肤色",
                                        zoom: 2,
                                        lookID: "cream")
            if subjectX < 0.4 {
                guideHint = "主体偏左，手机往左带一点"
            } else if subjectX > 0.6 {
                guideHint = "主体偏右，手机往右带一点"
            } else {
                guideHint = nil
            }
        } else {
            suggestion = ShotSuggestion(title: "没有人脸 · 建议 1x 广角",
                                        detail: "风景静物用 1x 更自然，「青绿」适合日常光",
                                        zoom: 1,
                                        lookID: "jade")
            guideHint = nil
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

        let look = self.look
        let intensity = self.lookIntensity
        let ratio = self.ratio.value
        let mirror = position == .front
        let stamp = showDateStamp

        let processor = PhotoProcessor { [weak self] data, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorText = "拍摄失败：\(error.localizedDescription)"
                }
                return
            }
            guard let data = data else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorText = "没有拿到照片数据"
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                self.develop(data: data, look: look, intensity: intensity,
                             ratio: ratio, mirror: mirror, stamp: stamp)
            }
        }

        processors.append(processor)
        if processors.count > 24 {
            processors.removeFirst(processors.count - 24)
        }
        photoOutput.capturePhoto(with: settings, delegate: processor)
    }

    /// 成片：旋转 → 翻转 → 套滤镜 → 裁比例 → 日期戳 → JPEG
    private func develop(data: Data, look: FilmLook, intensity: Double,
                         ratio: Double, mirror: Bool, stamp: Bool) {
        guard let raw = CIImage(data: data) else {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorText = "照片解析失败"
            }
            return
        }
        var image = raw.oriented(.right)
        if mirror {
            let extent = image.extent
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.minX + extent.maxX, y: 0))
        }
        let filtered = FilmEngine.makeImage(look, image: image, intensity: intensity)
        let cropped = FilmEngine.centerCrop(filtered, ratio: ratio)

        guard let cgImage = ciContext.createCGImage(cropped, from: cropped.extent) else {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorText = "照片生成失败"
            }
            return
        }
        var photo = UIImage(cgImage: cgImage)
        if stamp {
            photo = self.dateStamped(photo)
        }
        guard let jpeg = photo.jpegData(compressionQuality: 0.95) else {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorText = "压缩失败"
            }
            return
        }
        DispatchQueue.main.async {
            self.isCapturing = false
            self.lastPhoto = photo
            self.suggestionHidden = false
            self.saveToLibrary(data: jpeg)
        }
    }

    private func dateStamped(_ image: UIImage) -> UIImage {
        let size = image.size
        let renderer = UIGraphicsImageRenderer(size: size)
        let text = Date().formatted(date: .numeric, time: .shortened)
        return renderer.image { _ in
            image.draw(at: .zero)
            let fontSize = max(size.height * 0.021, 14)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.94)
            ]
            let textSize = text.size(withAttributes: attributes)
            let margin = size.width * 0.045
            let origin = CGPoint(x: margin, y: size.height - textSize.height - margin)
            let padding = max(size.width * 0.012, 4)
            let plate = CGRect(x: origin.x - padding, y: origin.y - padding * 0.45,
                               width: textSize.width + padding * 2, height: textSize.height + padding * 0.9)
            UIColor.black.withAlphaComponent(0.3).setFill()
            UIBezierPath(roundedRect: plate, cornerRadius: padding).fill()
            text.draw(at: origin, withAttributes: attributes)
        }
    }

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

// MARK: - 视频帧与元数据

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureMetadataOutputObjectsDelegate {

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameCount += 1

        let faces = faceCount
        analyzer.request(buffer, faces: faces) { [weak self] insight in
            self?.applyAI(insight)
        }

        guard previewMode == .metal else { return }
        let image = CIImage(cvPixelBuffer: buffer).oriented(.right)
        renderer?.update(image)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        var count = 0
        var sum: CGFloat = 0
        for object in metadataObjects {
            guard let face = object as? AVMetadataFaceObject else { continue }
            count += 1
            // 传感器是横向的：横向的 midY 对应竖屏画面的横轴
            sum += 1 - face.bounds.midY
        }
        let center = count > 0 ? sum / CGFloat(count) : 0.5
        DispatchQueue.main.async {
            self.updateSuggestion(faceCount: count, subjectX: center)
        }
    }
}

final class PhotoProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (Data?, Error?) -> Void
    private var finished = false

    init(completion: @escaping (Data?, Error?) -> Void) {
        self.completion = completion
        super.init()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard !finished else { return }
        finished = true
        if let error = error {
            completion(nil, error)
            return
        }
        completion(photo.fileDataRepresentation(), nil)
    }
}