# LensCam 2.1

自研 iPhone 相机（SwiftUI + AVFoundation + Core Image + Metal）。2.0 参考了同类「AI 相机」的功能思路——实时胶片滤镜、构图引导、场景焦段/滤镜建议——但代码、滤镜参数和视觉全部自己实现，不含任何第三方相机 SDK、滤镜包或品牌素材。

## 2.1 新增

- 默认镜头改为 1x 主摄（之前误落在超广角）。
- 端侧 AI（Apple Vision，画面不出设备）：场景识别（食物/人像/夜景/天空/海景/风景/植物/街景/宠物）、构图评分与具体动作提示、滤镜推荐、焦段建议。
- 取景区上方 AI 提示条：`AI · 场景 · 分数`，可一键「采用」推荐组合。

## 2.0 新增

**实时胶片滤镜（所见即所得）**
预览不再是 `AVCaptureVideoPreviewLayer`，改成 `AVCaptureVideoDataOutput → Core Image → Metal(MTKView)`，滤镜在 GPU 上每帧渲染，屏幕上看到的就是按下快门得到的结果。

内置 10 个自调预设：原片、奶油、金调、青绿、绯红、冷灰、银盐、褪色、夜蓝、柔雾。
每个预设由亮度 / 对比 / 饱和 / 色温 / 色调 / 提黑 / 颗粒 / 暗角 8 个参数描述，滤镜链是 `CIColorControls → CITemperatureAndTint → CIColorMatrix(提黑) → CIPhotoEffectMono → 颗粒(CIOverlayBlendMode + CIRandomGenerator) → CIVignette`，最后用 `CIDissolveTransition` 按强度与原片混合，强度 0–100% 连续可调。

**构图引导**
4 种引导线：三分、黄金分割（带四个交点）、中心（含中心圆）、对称。顶栏菜单切换，关闭即隐藏。

**场景焦段与滤镜建议**
用 `AVCaptureMetadataOutput` 的人脸检测（系统元数据，不跑模型，零额外功耗）：

- 检测到人脸 → 建议 `2x` + 「奶油」，并提示「主体偏左/偏右，手机往左/右带一点」
- 无人脸 → 建议 `1x` + 「青绿」

建议以卡片出现，点「采用」一次性套用焦段和滤镜，点 × 收起。人脸位置来自 `AVMetadataFaceObject.bounds`（传感器横屏坐标换算到竖屏）。

**其它**
- 比例切换 4:3 / 1:1 / 16:9，预览框与成片裁切完全一致
- 日期时间戳（可选），画在左下角
- 保留 1.0 的多镜头切换、手势变焦、点按对焦 + 曝光滑条、手动 ISO/快门、闪光三态、定时 0/3/10、前置镜像

## 结构

| 文件 | 作用 |
| --- | --- |
| `CameraModel.swift` | 会话、镜头、变焦、对焦、手动曝光、拍摄、成片管线（旋转→翻转→滤镜→裁切→日期戳→JPEG）、人脸建议 |
| `FilmFilters.swift` | `FilmLook` 预设 + `FilmEngine` 滤镜链与居中裁切 |
| `MetalPreviewView.swift` | `PreviewRenderer`（MTKViewDelegate + CIContext）把 CIImage 画到 MTKView，含填充与镜像 |
| `ContentView.swift` | 界面：取景区、引导线、对焦框、滤镜条、强度、镜头、快门、比例 |
| `Info.plist` | 相机 / 相册权限，竖屏锁定 |

## 构建

```bash
xcodebuild -project LensCam.xcodeproj -scheme LensCam -configuration Release \
  -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

CI：`.github/workflows/build-ipa.yml`。Bundle ID `com.shidongliang.lenscam`，最低 iOS 16.0。

## 边界说明

- 只拍照，不含录像与 RAW。
- 建议逻辑是**规则**（人脸 → 2x 人像），不是训练过的构图模型；不做「AI 生成/重绘」。
- 超广角与前摄的手动曝光可调区间较窄，取决于 `activeFormat`，属硬件限制。
