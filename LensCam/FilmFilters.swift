import Foundation
import CoreImage
import UIKit

/// 一套胶片观感的参数。命名与配色都是自己调出来的，不对应任何具体品牌胶卷。
struct FilmLook: Identifiable, Equatable {
    let id: String
    let name: String
    let family: String
    let swatch: String

    let brightness: Double
    let contrast: Double
    let saturation: Double
    let warmth: Double
    let tint: Double
    let fade: Double
    let grain: Double
    let vignette: Double
    let mono: Bool

    static let original = FilmLook(id: "original", name: "原片", family: "通用", swatch: "8E8E93",
                                   brightness: 0, contrast: 1, saturation: 1, warmth: 0,
                                   tint: 0, fade: 0, grain: 0, vignette: 0, mono: false)

    static let cream = FilmLook(id: "cream", name: "奶油", family: "人像", swatch: "E4C9A8",
                                brightness: 0.03, contrast: 0.94, saturation: 1.02, warmth: 180,
                                tint: 4, fade: 0.035, grain: 0.02, vignette: 0.15, mono: false)

    static let gold = FilmLook(id: "gold", name: "金调", family: "街拍", swatch: "D9A24A",
                               brightness: 0.015, contrast: 1.06, saturation: 1.06, warmth: 520,
                               tint: -2, fade: 0.04, grain: 0.045, vignette: 0.3, mono: false)

    static let jade = FilmLook(id: "jade", name: "青绿", family: "日常", swatch: "7FA893",
                               brightness: 0.04, contrast: 0.95, saturation: 1.0, warmth: -420,
                               tint: -6, fade: 0.06, grain: 0.035, vignette: 0.2, mono: false)

    static let crimson = FilmLook(id: "crimson", name: "绯红", family: "街拍", swatch: "B4553F",
                                  brightness: 0.0, contrast: 1.05, saturation: 1.14, warmth: 300,
                                  tint: 2, fade: 0.03, grain: 0.05, vignette: 0.34, mono: false)

    static let slate = FilmLook(id: "slate", name: "冷灰", family: "风景", swatch: "8A99A8",
                                brightness: 0.02, contrast: 1.02, saturation: 0.72, warmth: -900,
                                tint: 0, fade: 0.03, grain: 0.045, vignette: 0.25, mono: false)

    static let silver = FilmLook(id: "silver", name: "银盐", family: "黑白", swatch: "9E9E9E",
                                 brightness: 0.0, contrast: 1.16, saturation: 0, warmth: 0,
                                 tint: 0, fade: 0.02, grain: 0.08, vignette: 0.36, mono: true)

    static let faded = FilmLook(id: "faded", name: "褪色", family: "日常", swatch: "C9BCA8",
                                brightness: 0.03, contrast: 0.9, saturation: 0.86, warmth: 120,
                                tint: 0, fade: 0.13, grain: 0.05, vignette: 0.18, mono: false)

    static let night = FilmLook(id: "night", name: "夜蓝", family: "夜景", swatch: "4A5A78",
                                brightness: -0.02, contrast: 1.12, saturation: 1.05, warmth: -1300,
                                tint: -3, fade: 0.04, grain: 0.055, vignette: 0.5, mono: false)

    static let mist = FilmLook(id: "mist", name: "柔雾", family: "人像", swatch: "CFD6D3",
                               brightness: 0.06, contrast: 0.86, saturation: 0.92, warmth: 60,
                               tint: 2, fade: 0.1, grain: 0.02, vignette: 0.12, mono: false)

    static let all: [FilmLook] = [original, cream, gold, jade, crimson, slate, silver, faded, night, mist]

    static func look(id: String) -> FilmLook {
        all.first { $0.id == id } ?? original
    }
}

enum FilmEngine {

    static func makeImage(_ look: FilmLook, image: CIImage, intensity: Double) -> CIImage {
        guard !look.isIdentity, intensity > 0.001 else { return image }
        var output = image

        if let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(look.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(look.contrast, forKey: kCIInputContrastKey)
            filter.setValue(look.saturation, forKey: kCIInputSaturationKey)
            output = filter.outputImage ?? output
        }

        if look.warmth != 0 || look.tint != 0, let filter = CIFilter(name: "CITemperatureAndTint") {
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            filter.setValue(CIVector(x: 6500 + look.warmth, y: look.tint), forKey: "inputTargetNeutral")
            output = filter.outputImage ?? output
        }

        if look.fade > 0, let filter = CIFilter(name: "CIColorMatrix") {
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
            filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            filter.setValue(CIVector(x: look.fade, y: look.fade, z: look.fade, w: 0), forKey: "inputBiasVector")
            output = filter.outputImage ?? output
        }

        if look.mono, let filter = CIFilter(name: "CIPhotoEffectMono") {
            filter.setValue(output, forKey: kCIInputImageKey)
            output = filter.outputImage ?? output
        }

        if look.grain > 0 {
            output = addGrain(output, amount: look.grain)
        }

        if look.vignette > 0, let filter = CIFilter(name: "CIVignette") {
            let shortSide = min(image.extent.width, image.extent.height)
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(look.vignette * 1.8, forKey: kCIInputIntensityKey)
            filter.setValue(shortSide * (0.55 + look.vignette * 0.4), forKey: kCIInputRadiusKey)
            output = filter.outputImage ?? output
        }

        return dissolve(image, output, amount: intensity)
    }

    static func dissolve(_ base: CIImage, _ target: CIImage, amount: Double) -> CIImage {
        if amount <= 0 { return base }
        if amount >= 1 { return target }
        guard let filter = CIFilter(name: "CIDissolveTransition") else { return target }
        filter.setValue(base, forKey: kCIInputImageKey)
        filter.setValue(target, forKey: "inputTargetImage")
        filter.setValue(amount, forKey: kCIInputTimeKey)
        return filter.outputImage ?? target
    }

    private static func addGrain(_ image: CIImage, amount: Double) -> CIImage {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage?.cropped(to: image.extent),
              let desaturated = CIFilter(name: "CIColorControls", parameters: [
                  kCIInputImageKey: noise,
                  kCIInputSaturationKey: 0.0,
                  kCIInputContrastKey: 1.5
              ])?.outputImage,
              let blended = CIFilter(name: "CIOverlayBlendMode", parameters: [
                  kCIInputImageKey: desaturated,
                  kCIInputBackgroundImageKey: image
              ])?.outputImage else {
            return image
        }
        return dissolve(image, blended, amount: min(amount * 2.4, 1))
    }

    /// 按比例居中裁切（4:3 / 1:1 / 16:9）
    static func centerCrop(_ image: CIImage, ratio: Double) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, ratio > 0 else { return image }
        let currentRatio = extent.width / extent.height
        if currentRatio > ratio {
            let width = extent.height * ratio
            let rect = CGRect(x: extent.midX - width / 2, y: extent.minY, width: width, height: extent.height)
            return image.cropped(to: rect)
        } else {
            let height = extent.width / ratio
            let rect = CGRect(x: extent.minX, y: extent.midY - height / 2, width: extent.width, height: height)
            return image.cropped(to: rect)
        }
    }
}

private extension FilmLook {
    var isIdentity: Bool {
        brightness == 0 && contrast == 1 && saturation == 1 && warmth == 0 && tint == 0
            && fade == 0 && grain == 0 && vignette == 0 && !mono
    }
}