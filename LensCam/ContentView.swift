import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraModel()

    @State private var focusPoint: CGPoint?
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var exposureBase: Float?
    @State private var showManual = false
    @State private var flashOpacity: Double = 0
    @State private var showPhoto = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.isAuthorized {
                CameraPreview(session: camera.session,
                              mirrored: camera.position == .front,
                              onTap: { devicePoint, viewPoint in
                                  camera.focus(devicePoint: devicePoint)
                                  withAnimation(.easeOut(duration: 0.15)) { focusPoint = viewPoint }
                                  scheduleFocusHide()
                              },
                              onPinch: { scale in
                                  camera.zoom(by: scale)
                              })
                    .ignoresSafeArea()

                if camera.showGrid {
                    GridOverlay().ignoresSafeArea()
                }

                if let point = focusPoint {
                    focusIndicator(at: point)
                }

                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    if let countdown = camera.countdown {
                        Text("\(countdown)")
                            .font(.system(size: 96, weight: .thin, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.bottom, 40)
                    }
                    bottomArea
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 18)

                Color.white
                    .opacity(flashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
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
                    .padding(.top, 60)
                    .onTapGesture { camera.errorText = nil }
            }
        }
        .sheet(isPresented: $showPhoto) {
            if let image = camera.lastPhoto {
                PhotoViewer(image: image)
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            pillButton(symbol: camera.flash.symbol, active: camera.flash != .off, width: 62) {
                camera.flash = camera.flash.next
            }

            pillButton(symbol: camera.showGrid ? "grid" : "grid.circle", active: camera.showGrid, width: 46) {
                camera.showGrid.toggle()
            }

            pillButton(symbol: "timer", text: camera.timerSeconds == 0 ? nil : "\(camera.timerSeconds)s",
                       active: camera.timerSeconds > 0, width: 58) {
                camera.timerSeconds = camera.timerSeconds == 0 ? 3 : (camera.timerSeconds == 3 ? 10 : 0)
            }

            Spacer()

            pillButton(symbol: "slider.horizontal.3", text: camera.isManualExposure ? "手动" : nil,
                       active: camera.isManualExposure, width: camera.isManualExposure ? 66 : 46) {
                withAnimation(.easeInOut(duration: 0.2)) { showManual.toggle() }
                if !showManual && camera.isManualExposure {
                    camera.toggleManualExposure()
                }
            }
        }
    }

    // MARK: - 底部

    private var bottomArea: some View {
        VStack(spacing: 14) {
            if camera.lenses.count > 1 {
                HStack(spacing: 8) {
                    ForEach(camera.lenses) { lens in
                        Button {
                            camera.selectLens(index: lens.id)
                        } label: {
                            Text(lens.label)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(lens.id == camera.selectedLens ? Color.black : Color.white)
                                .frame(width: 38, height: 38)
                                .background(lens.id == camera.selectedLens ? Color.yellow : Color.white.opacity(0.18))
                                .clipShape(Circle())
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.32))
                .clipShape(Capsule())
            }

            if showManual {
                manualPanel
            }

            if camera.zoomFactor > 1.05 {
                Text(String(format: "%.1fx", camera.zoomFactor))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.yellow)
            }

            HStack {
                thumbnail
                Spacer()
                shutterButton
                Spacer()
                Button {
                    camera.flip()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 22))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(Color.white.opacity(0.14))
                        .clipShape(Circle())
                }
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
                    .frame(width: 78, height: 78)
                Circle()
                    .fill(camera.isCapturing ? Color.gray : Color.white)
                    .frame(width: 64, height: 64)
            }
        }
        .disabled(camera.isCapturing || camera.countdown != nil)
    }

    private var thumbnail: some View {
        Button {
            if camera.lastPhoto != nil { showPhoto = true }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 52, height: 52)
                if let image = camera.lastPhoto {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
    }

    private var manualPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("手动曝光")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text(camera.isManualExposure ? "已接管" : "自动")
                    .font(.caption2)
                    .foregroundStyle(camera.isManualExposure ? Color.yellow : Color.white.opacity(0.6))
                Toggle("", isOn: Binding(get: { camera.isManualExposure },
                                         set: { _ in camera.toggleManualExposure() }))
                    .labelsHidden()
                    .tint(.yellow)
                    .scaleEffect(0.85)
            }

            sliderRow(title: "ISO", value: String(format: "%.0f", camera.isoValue),
                      binding: Binding(get: { Double(camera.isoValue) },
                                       set: { camera.setISO(Float($0)) }),
                      range: Double(camera.isoRange.lowerBound)...Double(camera.isoRange.upperBound))
                .disabled(!camera.isManualExposure)

            sliderRow(title: "快门", value: shutterText,
                      binding: shutterBinding,
                      range: 0...1)
                .disabled(!camera.isManualExposure)

            sliderRow(title: "曝光", value: String(format: "%+.1f", camera.exposureBias),
                      binding: Binding(get: { Double(camera.exposureBias) },
                                       set: { camera.setExposureBias(Float($0)) }),
                      range: -2...2)
                .disabled(camera.isManualExposure)
        }
        .padding(14)
        .background(Color.black.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func sliderRow(title: String, value: String,
                           binding: Binding<Double>,
                           range: ClosedRange<Double>) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(value)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.yellow)
            }
            Slider(value: binding, in: range)
                .tint(.yellow)
        }
    }

    // MARK: - 对焦指示

    private func focusIndicator(at point: CGPoint) -> some View {
        GeometryReader { proxy in
            let x = point.x * proxy.size.width
            let y = point.y * proxy.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.yellow, lineWidth: 1.5)
                    .frame(width: 74, height: 74)
                    .position(x: x, y: y)

                VStack(spacing: 0) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.yellow)
                    Capsule()
                        .fill(Color.yellow.opacity(0.9))
                        .frame(width: 2, height: 74)
                }
                .position(x: x + 52, y: y)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if exposureBase == nil { exposureBase = camera.exposureBias }
                            let base = exposureBase ?? 0
                            camera.setExposureBias(base - Float(value.translation.height / 45))
                        }
                        .onEnded { _ in
                            exposureBase = nil
                            scheduleFocusHide()
                        }
                )
            }
        }
        .allowsHitTesting(true)
        .transition(.opacity)
    }

    private func scheduleFocusHide() {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) { focusPoint = nil }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    // MARK: - 权限

    private var permissionView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.metering.unknown")
                .font(.system(size: 46))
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

    // MARK: - 组件

    private func pillButton(symbol: String, text: String? = nil, active: Bool,
                            width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                if let text = text {
                    Text(text)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(active ? Color.black : Color.white)
            .frame(width: width, height: 34)
            .background(active ? Color.yellow : Color.black.opacity(0.32))
            .clipShape(Capsule())
        }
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
}

struct GridOverlay: View {
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            Path { path in
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: w * 2 / 3, y: 0))
                path.addLine(to: CGPoint(x: w * 2 / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: h * 2 / 3))
                path.addLine(to: CGPoint(x: w, y: h * 2 / 3))
            }
            .stroke(Color.white.opacity(0.25), lineWidth: 0.6)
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