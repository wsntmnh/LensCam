import SwiftUI
import MetalKit
import CoreImage

/// 用 Metal 把 CIImage 画到 MTKView 上：滤镜在 GPU 上跑，预览就是成片效果
final class PreviewRenderer: NSObject, MTKViewDelegate {

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let context: CIContext
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private var frame: CIImage?
    /// 已提交上屏的帧数，用来判断“有帧但没画出来”
    private(set) var presentedCount = 0
    /// GPU 侧报错（CoreImage 写不进 drawable 时会在这里体现）
    private(set) var gpuError: String?
    private var checkedFrames = 0

    private var look: FilmLook = FilmLook.original
    private var intensity: Double = 1
    private var mirrored = false

    init?(metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device = metalDevice, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        super.init()
    }

    func configure(look: FilmLook, intensity: Double, mirrored: Bool) {
        lock.lock()
        self.look = look
        self.intensity = intensity
        self.mirrored = mirrored
        lock.unlock()
    }

    func update(_ image: CIImage?) {
        lock.lock()
        frame = image
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        lock.lock()
        let source = frame
        let currentLook = look
        let currentIntensity = intensity
        let shouldMirror = mirrored
        lock.unlock()

        let target = view.drawableSize
        guard target.width > 1, target.height > 1 else { return }
        let bounds = CGRect(origin: .zero, size: target)

        // 没拿到帧也必须把 drawable 涂满，否则 CAMetalLayer 会露出未初始化的洋红
        guard var image = source else {
            fill(drawable: drawable, commandBuffer: commandBuffer, bounds: bounds, color: CIColor.black)
            return
        }

        if shouldMirror {
            let extent = image.extent
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.minX + extent.maxX, y: 0))
        }

        image = FilmEngine.makeImage(currentLook, image: image, intensity: currentIntensity)

        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else {
            fill(drawable: drawable, commandBuffer: commandBuffer, bounds: bounds, color: CIColor.black)
            return
        }

        let scale = max(target.width / extent.width, target.height / extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (target.width - scaled.extent.width) / 2 - scaled.extent.origin.x
        let dy = (target.height - scaled.extent.height) / 2 - scaled.extent.origin.y
        let filled = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))

        context.render(filled,
                       to: drawable.texture,
                       commandBuffer: commandBuffer,
                       bounds: bounds,
                       colorSpace: colorSpace)

        commandBuffer.present(drawable)
        commandBuffer.commit()
        presentedCount += 1
        verifyIfNeeded(commandBuffer)
    }

    /// 用纯色填满整个 drawable（没有可用帧时避免出现未初始化的洋红）
    /// 只在最前面几帧同步检查一次，确认 GPU 真的写成功了
    private func verifyIfNeeded(_ commandBuffer: MTLCommandBuffer) {
        guard checkedFrames < 6, gpuError == nil else { return }
        checkedFrames += 1
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            gpuError = error.localizedDescription
        }
    }

    private func fill(drawable: CAMetalDrawable, commandBuffer: MTLCommandBuffer,
                      bounds: CGRect, color: CIColor) {
        let patch = CIImage(color: color).cropped(to: bounds)
        context.render(patch, to: drawable.texture, commandBuffer: commandBuffer,
                       bounds: bounds, colorSpace: colorSpace)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        presentedCount += 1
    }
}

struct MetalPreviewView: UIViewRepresentable {
    let renderer: PreviewRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = renderer
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}