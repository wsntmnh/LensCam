# LensCam

自研 iPhone 相机 App（SwiftUI + AVFoundation），不依赖任何第三方相机 SDK。

## 功能

- **多镜头**：自动发现后置超广角 / 广角 / 长焦，按实际视场角换算成 `0.5x / 1x / 3x` 标注，点按切换；前置单摄
- **手势变焦**：双指捏合连续变焦，上限取设备 `maxAvailableVideoZoomFactor`（封顶 8x）
- **点按对焦 + 独立曝光**：对焦框右侧的太阳滑条单独调曝光补偿，框 2.2 秒后自动淡出
- **手动曝光**：ISO 与快门（对数刻度）双滑杆，范围取自当前 `activeFormat` 的 `minISO/maxISO` 与 `minExposureDuration/maxExposureDuration`，可一键切回自动
- **构图网格**、**闪光灯 关/自动/开 三态**、**定时 0/3/10 秒**（带倒数）
- **拍摄**：`AVCapturePhotoOutput` + `.quality` 优先级，JPEG/HEIC 原始数据直接写入相册（`PHAssetCreationRequest`）
- 前置预览自动镜像，照片按人眼习惯输出
- 竖屏锁定，状态栏隐藏

## 结构

| 文件 | 作用 |
| --- | --- |
| `LensCam/CameraModel.swift` | 会话配置、镜头发现与切换、变焦、对焦测光、手动曝光、拍摄与存相册 |
| `LensCam/CameraPreview.swift` | `AVCaptureVideoPreviewLayer` 封装，负责把点击坐标转换为 `captureDevicePoint` |
| `LensCam/ContentView.swift` | 全部界面：顶栏、镜头药丸、手动面板、对焦框、网格、快门 |
| `LensCam/Info.plist` | 相机 / 相册权限文案，竖屏锁定 |

## 构建

```bash
xcodebuild -project LensCam.xcodeproj -scheme LensCam -configuration Release \
  -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

CI：`.github/workflows/build-ipa.yml`（macOS，未签名 ipa）。Bundle ID `com.shidongliang.lenscam`，最低 iOS 16.0。

## 说明

只做拍照，不含录像/RAW/景深。手动曝光在个别镜头（尤其超广角）上可调区间很窄，这是 `activeFormat` 的真实限制，不是 bug。
