import Foundation
import Vision
import CoreVideo
import CoreImage

/// 端侧 AI 分析结果：场景识别 + 构图评分 + 主体位置 + 滤镜/焦段建议
struct AIInsight: Equatable {
    var sceneLabel: String
    var lookID: String
    var score: Int
    var compositionHint: String
    var detail: String
    var zoom: CGFloat?
    var subjectDX: CGFloat
    var subjectDY: CGFloat
}

/// 用系统 Vision 在本机做实时分析，不上传任何画面
final class SceneAnalyzer {
    private let queue = DispatchQueue(label: "lenscam.scene-ai", qos: .userInitiated)
    private var busy = false
    private var lastAt = Date.distantPast
    private let interval: TimeInterval = 1.0

    func request(_ buffer: CVPixelBuffer, faces: Int, completion: @escaping (AIInsight) -> Void) {
        let now = Date()
        guard !busy, now.timeIntervalSince(lastAt) >= interval else { return }
        busy = true
        lastAt = now

        queue.async { [weak self] in
            guard let self else { return }
            let insight = self.run(buffer, faces: faces)
            self.busy = false
            guard let insight else { return }
            DispatchQueue.main.async { completion(insight) }
        }
    }

    private func run(_ buffer: CVPixelBuffer, faces: Int) -> AIInsight? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer,
                                            orientation: .right,
                                            options: [:])

        let classify = VNClassifyImageRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()

        do {
            try handler.perform([classify, saliency])
        } catch {
            return nil
        }

        // 场景识别
        var sceneKey = "general"
        var sceneConfidence: Float = 0
        for observation in classify.results ?? [] {
            guard observation.confidence > 0.12 else { continue }
            if let key = Self.sceneKey(for: observation.identifier), observation.confidence > sceneConfidence {
                sceneKey = key
                sceneConfidence = observation.confidence
            }
            if sceneConfidence > 0.5 { break }
        }

        // 主体位置与占比
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var area: CGFloat = 0
        if let observation = saliency.results?.first,
           let salient = observation.salientObjects, !salient.isEmpty {
            var box = CGRect.null
            for object in salient where object.confidence > 0.2 {
                box = box.union(object.boundingBox)
            }
            if !box.isNull {
                dx = box.midX - 0.5
                dy = 0.5 - box.midY
                area = box.width * box.height
            }
        }

        let profile = Self.profile(for: sceneKey, faces: faces)
        let score = Self.compositionScore(dx: dx, dy: dy)
        let hint = Self.hint(dx: dx, dy: dy, area: area, score: score)

        var zoom: CGFloat?
        if faces > 0 {
            zoom = 2
        } else if area > 0, area < 0.06 {
            zoom = 2
        } else if sceneKey == "landscape" || sceneKey == "sky" {
            zoom = 1
        }

        let detail: String
        switch sceneKey {
        case "food": detail = "识别到食物，试试「金调」提暖，拍近一点"
        case "portrait": detail = "有人像，2x 加「奶油」更贴肤色"
        case "night": detail = "光线偏暗，用「夜蓝」压住噪点感"
        case "sky", "landscape": detail = "大场景，1x 保完整，「青绿」更通透"
        case "sea": detail = "海景，压低曝光一点，配「青绿」"
        case "plant": detail = "植物近景，1x 贴近拍质感最好"
        case "city": detail = "街景，试试「绯红」加一点故事感"
        case "pet": detail = "宠物，蹲低到眼睛高度拍"
        default: detail = "场景通用，先按三分线放主体"
        }

        return AIInsight(sceneLabel: profile.0,
                         lookID: profile.1,
                         score: score,
                         compositionHint: hint,
                         detail: detail,
                         zoom: zoom,
                         subjectDX: dx,
                         subjectDY: dy)
    }

    // MARK: - 映射表

    private static func sceneKey(for identifier: String) -> String? {
        let id = identifier.lowercased()
        if id.contains("food") || id.contains("cuisine") || id.contains("meal") || id.contains("dish") || id.contains("dessert") { return "food" }
        if id.contains("face") || id.contains("portrait") || id.contains("selfie") || id.contains("person") || id.contains("people") { return "portrait" }
        if id.contains("night") || id.contains("dark") || id.contains("firework") { return "night" }
        if id.contains("beach") || id.contains("ocean") || id.contains("sea") || id.contains("wave") { return "sea" }
        if id.contains("sky") || id.contains("cloud") || id.contains("sunset") || id.contains("sunrise") { return "sky" }
        if id.contains("mountain") || id.contains("landscape") || id.contains("field") || id.contains("valley") { return "landscape" }
        if id.contains("plant") || id.contains("flower") || id.contains("tree") || id.contains("leaf") || id.contains("garden") { return "plant" }
        if id.contains("building") || id.contains("architecture") || id.contains("city") || id.contains("street") || id.contains("road") { return "city" }
        if id.contains("dog") || id.contains("cat") || id.contains("pet") || id.contains("animal") { return "pet" }
        return nil
    }

    private static func profile(for key: String, faces: Int) -> (String, String) {
        if faces > 0 && key == "general" { return ("人像", "cream") }
        switch key {
        case "food": return ("食物", "gold")
        case "portrait": return ("人像", "cream")
        case "night": return ("夜景", "night")
        case "sky": return ("天空", "slate")
        case "landscape": return ("风景", "jade")
        case "sea": return ("海景", "jade")
        case "plant": return ("植物", "jade")
        case "city": return ("街景", "crimson")
        case "pet": return ("宠物", "cream")
        default: return ("通用", "original")
        }
    }

    /// 主体越靠近三分交点，分越高
    private static func compositionScore(dx: CGFloat, dy: CGFloat) -> Int {
        let cx = 0.5 + dx
        let cy = 0.5 + dy
        let targets: [CGPoint] = [CGPoint(x: 1.0/3, y: 1.0/3), CGPoint(x: 2.0/3, y: 1.0/3),
                                  CGPoint(x: 1.0/3, y: 2.0/3), CGPoint(x: 2.0/3, y: 2.0/3)]
        var best = CGFloat.greatestFiniteMagnitude
        for target in targets {
            let d = hypot(cx - target.x, cy - target.y)
            best = min(best, d)
        }
        let centerDistance = hypot(dx, dy)
        // 正中构图也算合格
        let effective = min(best, centerDistance * 1.15)
        let score = 100 - effective * 190
        return Int(max(35, min(99, score)))
    }

    private static func hint(dx: CGFloat, dy: CGFloat, area: CGFloat, score: Int) -> String {
        if area > 0 && area < 0.02 {
            return "主体太小，拉近到 2x 或再靠近一步"
        }
        if abs(dx) > 0.13 {
            return dx > 0 ? "主体偏右，手机往右带一点" : "主体偏左，手机往左带一点"
        }
        if score >= 82 {
            return "主体压在三分点上，可以直接拍"
        }
        if abs(dy) > 0.16 {
            return dy > 0 ? "主体偏下，抬高一点取景" : "主体偏上，压低一点取景"
        }
        return "稍微把主体挪到三分线上会更稳"
    }
}
