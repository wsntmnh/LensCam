import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraModel()

    @State private var focusPoint: CGPoint?
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var exposureBase: Float?
    @State private var pinchBase: CGFloat?
    @State private var showManual = false
    @State private var flashOpacity: Double = 0
    @State private var showPhoto = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.isAuthorized {
                VStack(spacing: 8) {
                    topBar
                    if let suggestion = camera.suggestion, !camera.suggestionHidden {
                        suggestionChip(suggestion)
                    }
                    previewArea
                    if let hint = camera.guideHint {
                        Text(hint)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Capsule())
                    }
                    filterStrip
                    if camera.look.id != "original" {
                        intensityRow
                    }
                    lensRow
                    if showManual {
                        manualPanel
                    }
                    controlRow
                    bottomRow
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)

                Color.white
                    .opacity(flashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                if let countdown = camera.countdown {
                    Text("\(countdown)")
                        .font(.system(size: 110, weight: .thin, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 12)
                }
            } else {
                permissionView
            }
        }
        .statusBarHidden(true)
        .onAppear { camera.start() }
        .overlay(alignment: .top) {
            if let error = camera.errorText {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.red.opacity(0.85))
                    .clipShape(Capsule())
                    .padding(.top, 54)
                    .onTapGesture { camera.errorText = nil }
            }
        }
        .sheet(isPresented: $showPhoto) {
            if let image = camera.lastPhoto {
                PhotoViewer(image: image)
            }
        }
    }

    // MARK: - 取景区

    private var previewArea: some View {
        GeometryReader { proxy in
            ZStack {
                if camera.previewMode == .metal, let renderer = camera.renderer {
                    MetalPreviewView(renderer: renderer)
                } else {
                    PreviewLayerView(session: camera.session,
                                     mirrored: camera.position == .front)
                }

                GuideOverlay(style: camera.guide)

                if let point = focusPoint {
                    focusIndicator(at: point, size: proxy.size)
                }

                // 诊断信息（定位预览问题用，修好后删除）
                VStack {
                    HStack {
                        Text(camera.debugLine)
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(.yellow.opacity(0.9))
                            .lineLimit(2)
                            .padding(4)
                            .background(Color.black.opacity(0.5))
                        Spacer()
                    }
                    Spacer()
                }
                .allowsHitTesting(false)

                if camera.previewMode == .layer {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text("兼容预览 · 成片仍套滤镜")
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.7))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Capsule())
                                .padding(8)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { location in
                let normalized = CGPoint(x: location.x / max(proxy.size.width, 1),
                                         y: location.y / max(proxy.size.height, 1))
                camera.focus(normalized: normalized)
                withAnimation(.easeOut(duration: 0.12)) { focusPoint = normalized }
                scheduleFocusHide()
            }
            .gesture(
                MagnificationGesture()
                    .onChanged { scale in
                        if pinchBase == nil { pinchBase = camera.zoomFactor }
                        camera.setZoom((pinchBase ?? 1) * scale)
                    }
                    .onEnded { _ in pinchBase = nil }
            )
        }
        .aspectRatio(camera.ratio.value, contentMode: .fit)
    }

    private func focusIndicator(at point: CGPoint, size: CGSize) -> some View {
        let x = point.x * size.width
        let y = point.y * size.height
        return ZStack {
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.yellow, lineWidth: 1.5)
                .frame(width: 70, height: 70)
                .position(x: x, y: y)

            VStack(spacing: 2) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow)
                Capsule()
                    .fill(Color.yellow.opacity(0.9))
                    .frame(width: 2, height: 66)
            }
            .position(x: min(x + 50, size.width - 20), y: y)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if exposureBase == nil { exposureBase = camera.exposureBias }
                        let base = exposureBase ?? 0
                        camera.setExposureBias(base - Float(value.translation.height / 40))
                    }
                    .onEnded { _ in
                        exposureBase = nil
                        scheduleFocusHide()
                    }
            )
        }
        .transition(.opacity)
    }

    private func scheduleFocusHide() {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) { focusPoint = nil }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: item)
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            pill(symbol: camera.flash.symbol, active: camera.flash != .off, width: 58) {
                camera.flash = camera.flash.next
            }

            Menu {
                ForEach(GuideStyle.allCases) { style in
                    Button {
                        camera.guide = style
                    } label: {
                        Label(style.rawValue, systemImage: camera.guide == style ? "checkmark" : "grid")
                    }
                }
            } label: {
                pillLabel(symbol: "grid", text: camera.guide.rawValue,
                          active: camera.guide != .none, width: 64)
            }

            pill(symbol: "timer", text: camera.timerSeconds == 0 ? nil : "\(camera.timerSeconds)",
                 active: camera.timerSeconds > 0, width: 52) {
                camera.timerSeconds = camera.timerSeconds == 0 ? 3 : (camera.timerSeconds == 3 ? 10 : 0)
            }

            pill(symbol: "calendar.badge.clock", active: camera.showDateStamp, width: 46) {
                camera.showDateStamp.toggle()
            }

            Spacer()

            pill(symbol: "slider.horizontal.3", text: camera.isManualExposure ? "手动" : nil,
                 active: camera.isManualExposure, width: camera.isManualExposure ? 64 : 44) {
                withAnimation(.easeInOut(duration: 0.2)) { showManual.toggle() }
                if !showManual && camera.isManualExposure {
                    camera.toggleManualExposure()
                }
            }
        }
    }

    private func suggestionChip(_ suggestion: ShotSuggestion) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11))
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Text(suggestion.detail)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                camera.adoptSuggestion()
            } label: {
                Text("采用")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.yellow)
                    .clipShape(Capsule())
            }
            Button {
                camera.suggestionHidden = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 滤镜条

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(FilmLook.all) { look in
                    Button {
                        camera.look = look
                    } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                Circle()
                                    .fill(LinearGradient(colors: [Color(hex: look.swatch),
                                                                  Color(hex: look.swatch).opacity(0.5)],
                                                         startPoint: .topLeading,
                                                         endPoint: .bottomTrailing))
                                    .frame(width: 40, height: 40)
                                if camera.look.id == look.id {
                                    Circle()
                                        .stroke(Color.yellow, lineWidth: 1.8)
                                        .frame(width: 46, height: 46)
                                }
                            }
                            .frame(width: 46, height: 46)
                            Text(look.name)
                                .font(.system(size: 9, weight: camera.look.id == look.id ? .bold : .regular))
                                .foregroundStyle(camera.look.id == look.id ? Color.yellow : Color.white.opacity(0.7))
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 68)
    }

    private var intensityRow: some View {
        HStack(spacing: 8) {
            Text("强度")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.6))
            Slider(value: Binding(get: { camera.lookIntensity },
                                  set: { camera.lookIntensity = $0 }), in: 0...1)
                .tint(.yellow)
            Text("\(Int(camera.lookIntensity * 100))%")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.yellow)
                .frame(width: 34, alignment: .trailing)
        }
        .frame(height: 22)
    }

    private var lensRow: some View {
        HStack(spacing: 8) {
            if camera.lenses.count > 1 {
                ForEach(camera.lenses) { lens in
                    Button {
                        camera.selectLens(index: lens.id)
                    } label: {
                        Text(lens.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(lens.id == camera.selectedLens ? Color.black : Color.white)
                            .frame(width: 34, height: 34)
                            .background(lens.id == camera.selectedLens ? Color.yellow : Color.white.opacity(0.16))
                            .clipShape(Circle())
                    }
                }
            }
            Spacer()
            if camera.zoomFactor > 1.05 {
                Text(String(format: "%.1fx", camera.zoomFactor))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.yellow)
            }
        }
        .frame(height: 36)
    }

    // MARK: - 手动曝光

    private var manualPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("手动曝光")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Toggle("", isOn: Binding(get: { camera.isManualExposure },
                                         set: { _ in camera.toggleManualExposure() }))
                    .labelsHidden()
                    .tint(.yellow)
                    .scaleEffect(0.8)
            }
            sliderRow(title: "ISO", value: String(format: "%.0f", camera.isoValue),
                      binding: Binding(get: { Double(camera.isoValue) },
                                       set: { camera.setISO(Float($0)) }),
                      range: Double(camera.isoRange.lowerBound)...Double(camera.isoRange.upperBound))
                .disabled(!camera.isManualExposure)
            sliderRow(title: "快门", value: shutterText, binding: shutterBinding, range: 0...1)
                .disabled(!camera.isManualExposure)
            sliderRow(title: "曝光", value: String(format: "%+.1f", camera.exposureBias),
                      binding: Binding(get: { Double(camera.exposureBias) },
                                       set: { camera.setExposureBias(Float($0)) }),
                      range: -2...2)
                .disabled(camera.isManualExposure)
        }
        .padding(12)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func sliderRow(title: String, value: String,
                           binding: Binding<Double>,
                           range: ClosedRange<Double>) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(value)
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.yellow)
            }
            Slider(value: binding, in: range)
                .tint(.yellow)
                .scaleEffect(x: 1, y: 0.8)
        }
    }

    // MARK: - 快门区

    private var controlRow: some View {
        HStack {
            thumbnail
            Spacer()
            shutterButton
            Spacer()
            Button {
                camera.flip()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 20))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
        }
    }

    private var shutterButton: some View {
        Button {
            camera.capture()
            flashOpacity = 0.85
            withAnimation(.easeOut(duration: 0.25)) { flashOpacity = 0 }
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.9), lineWidth: 4)
                    .frame(width: 74, height: 74)
                Circle()
                    .fill(camera.isCapturing ? Color.gray : Color.white)
                    .frame(width: 60, height: 60)
            }
        }
        .disabled(camera.isCapturing || camera.countdown != nil)
    }

    private var thumbnail: some View {
        Button {
            if camera.lastPhoto != nil { showPhoto = true }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 48, height: 48)
                if let image = camera.lastPhoto {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private var bottomRow: some View {
        HStack(spacing: 8) {
            ForEach(CaptureRatio.allCases) { ratio in
                Button {
                    camera.ratio = ratio
                } label: {
                    Text(ratio.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(camera.ratio == ratio ? Color.black : Color.white.opacity(0.7))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(camera.ratio == ratio ? Color.white : Color.white.opacity(0.1))
                        .clipShape(Capsule())
                }
            }
            Spacer()
            Text(camera.look.id == "original" ? "原片直出" : "\(camera.look.name) · \(Int(camera.lookIntensity * 100))%")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    // MARK: - 组件

    private func pill(symbol: String, text: String? = nil, active: Bool,
                      width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            pillLabel(symbol: symbol, text: text, active: active, width: width)
        }
    }

    private func pillLabel(symbol: String, text: String?, active: Bool, width: CGFloat) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
            if let text = text {
                Text(text)
                    .font(.system(size: 10, weight: .semibold))
            }
        }
        .foregroundStyle(active ? Color.black : Color.white)
        .frame(width: width, height: 30)
        .background(active ? Color.yellow : Color.white.opacity(0.12))
        .clipShape(Capsule())
    }

    private var shutterText: String {
        let seconds = camera.shutterSeconds
        if seconds < 1 {
            return "1/\(Int((1 / max(seconds, 0.00001)).rounded()))"
        }
        return String(format: "%.1fs", seconds)
    }

    private var shutterBinding: Binding<Double> {
        let lo = max(camera.shutterRange.lowerBound, 0.00001)
        let hi = max(camera.shutterRange.upperBound, lo * 1.0001)
        return Binding(get: {
            let t = log(max(camera.shutterSeconds, lo) / lo) / log(hi / lo)
            return min(max(t, 0), 1)
        }, set: { t in
            camera.setShutter(lo * pow(hi / lo, t))
        })
    }

    private var permissionView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.metering.unknown")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.8))
            Text("没有相机权限")
                .font(.headline)
                .foregroundStyle(.white)
            Text("去 设置 → LensCam 打开相机，才能取景和拍摄。")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text("打开设置")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Color.yellow)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(30)
    }
}

// MARK: - 构图引导线

struct GuideOverlay: View {
    let style: GuideStyle

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack {
                Path { path in
                    switch style {
                    case .none:
                        break
                    case .thirds:
                        for index in 1...2 {
                            let x = w * CGFloat(index) / 3
                            let y = h * CGFloat(index) / 3
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: h))
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: w, y: y))
                        }
                    case .golden:
                        for ratio in [0.382, 0.618] {
                            path.move(to: CGPoint(x: w * CGFloat(ratio), y: 0))
                            path.addLine(to: CGPoint(x: w * CGFloat(ratio), y: h))
                            path.move(to: CGPoint(x: 0, y: h * CGFloat(ratio)))
                            path.addLine(to: CGPoint(x: w, y: h * CGFloat(ratio)))
                        }
                    case .center:
                        path.move(to: CGPoint(x: w / 2, y: 0))
                        path.addLine(to: CGPoint(x: w / 2, y: h))
                        path.move(to: CGPoint(x: 0, y: h / 2))
                        path.addLine(to: CGPoint(x: w, y: h / 2))
                        let radius = min(w, h) * 0.16
                        path.addEllipse(in: CGRect(x: w / 2 - radius, y: h / 2 - radius,
                                                   width: radius * 2, height: radius * 2))
                    case .symmetric:
                        path.move(to: CGPoint(x: w / 2, y: 0))
                        path.addLine(to: CGPoint(x: w / 2, y: h))
                        path.move(to: CGPoint(x: 0, y: h * 0.28))
                        path.addLine(to: CGPoint(x: w, y: h * 0.28))
                        path.move(to: CGPoint(x: 0, y: h * 0.72))
                        path.addLine(to: CGPoint(x: w, y: h * 0.72))
                    }
                }
                .stroke(Color.white.opacity(0.32), lineWidth: 0.6)

                if style == .golden {
                    ForEach(0..<4, id: \.self) { index in
                        let xs: [CGFloat] = [0.382, 0.618, 0.382, 0.618]
                        let ys: [CGFloat] = [0.382, 0.382, 0.618, 0.618]
                        Circle()
                            .fill(Color.yellow.opacity(0.7))
                            .frame(width: 6, height: 6)
                            .position(x: w * xs[index], y: h * ys[index])
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct PhotoViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .ignoresSafeArea()
        }
        .onTapGesture { dismiss() }
    }
}

extension Color {
    init(hex: String) {
        let value = UInt64(hex, radix: 16) ?? 0x888888
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}