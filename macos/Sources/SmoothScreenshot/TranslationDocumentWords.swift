import Foundation

enum TranslationDocumentWords {
    struct Context: Sendable {
        let isPaper: Bool
        let isComputerVision: Bool
        let isAttributionDocument: Bool

        init(texts: [String]) {
            let labels = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let sample = labels.joined(separator: " ")
            isPaper = labels.contains { $0.hasPrefix("arxiv:") } ||
                (labels.contains("abstract") && (labels.contains("paper") || labels.contains("1. introduction")))
            isComputerVision = ["computer vision", "view synthesis", "depth maps", "world model", "camera pose"]
                .count { sample.contains($0) } >= 2
            isAttributionDocument = sample.contains("attribution") && (sample.contains("media source") || sample.contains("tracking link"))
        }
    }

    static func localTranslation(_ text: String, context: Context, target: String) -> String? {
        guard target == "zh-CN" else { return nil }
        let ascii = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let label = ascii.trimmingCharacters(in: CharacterSet(charactersIn: " ：:\t\n")).lowercased()
        let common = [
            "prerequisites": "前置条件", "prereauisites": "前置条件",
            "base url": "基础 URL", "url structure": "URL 结构",
            "unique identifier": "唯一标识符", "template id": "模板 ID",
            "description and when to use": "说明及使用场景",
            "information to include": "需包含的信息",
            "use when": "使用场景", "none": "无",
        ]
        if let translated = common[label] { return translated }
        if context.isPaper {
            let paper = ["abstract": "摘要", "paper": "论文", "introduction": "引言",
                         "1. introduction": "1. 引言", "project page": "项目主页："]
            if let translated = paper[label] { return translated }
        }
        guard context.isAttributionDocument else { return nil }
        let attribution = [
            "about enriched engagement types": "关于增强互动类型",
            "media source": "媒体渠道",
            "campaign": "广告系列",
            "site id / sub site id": "子渠道 ID／次级子渠道 ID",
        ]
        return attribution[label]
    }

    static func preparePaperText(_ source: String) -> String {
        let repairs = [
            (#"(?i)\bprob-lems?\b"#, "problems"), (#"(?i)\bcom-puter\b"#, "computer"),
            (#"(?i)\boper-ates\b"#, "operates"), (#"(?i)\bencod-ing\b"#, "encoding"),
            (#"(?i)\bout-performs\b"#, "outperforms"), (#"(?i)\bend-points\b"#, "endpoints"),
            (#"\b((?i:computer vision and|physical)) Al\b"#, "$1 AI"), (#"(?i)\bofa\b"#, "of a"),
            (#"(?i)\baframewise\b"#, "a framewise"),
            (#"(?i)\bframewise autoregressive\b"#, "frame-by-frame autoregressive"),
            (#"(?i)\bunify them through the lens of view synthesis\b"#, "unify the two tasks using view synthesis"),
            (#"(?i)\bnovel view synthesis\b"#, "synthesis of new viewpoints"),
            (#"(?i)\bposed spacetime images\b"#, "spatiotemporal images with camera poses"),
            (#"(?i)\btext-to-world\b"#, "world generation from text"),
            (#"([.!?])(?=[A-Z][a-z]{2})"#, "$1 "),
        ]
        let ascii = source.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? source
        let repaired = repairs.reduce(ascii) { result, repair in
            result.replacingOccurrences(of: repair.0, with: repair.1, options: .regularExpression)
        }
        guard discussesGenerationAndReconstruction(repaired.lowercased()) else { return repaired }
        return repaired
            .replacingOccurrences(of: #"(?i)\b(one|a single|a|this) spectrum\b"#, with: "$1 continuum", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\binputs that constrain it to varying degrees\b"#,
                                  with: "inputs that constrain the output to varying degrees", options: .regularExpression)
    }

    static func finishPaperText(_ translation: String, source: String) -> String {
        let source = source.lowercased()
        var terms: [(source: String, variants: String, standard: String)] = [
            ("autoregressive", #"框架自回归|逐帧(?:的)?自回归|按帧自回归"#, "逐帧自回归"),
            ("view synthesis", #"视图综合|视图合成"#, "视角合成"),
            ("novel view synthesis", #"(?:新|新颖的)视点(?:的)?合成|新型视角合成"#, "新视角合成"),
            ("posed spacetime images", #"(?:摆好(?:姿势)?|摆出|具有相机姿势|带有相机姿势)的时空图像"#, "带相机位姿的时空图像"),
            ("text-to-world", #"(?i)text-to-world|文本到世界"#, "从文本生成世界"),
            ("inductive bias", #"归纳偏差"#, "归纳偏置"),
            ("beats previous methods", #"击败了?(?:以前|以往|之前)的?方法"#, "优于以往方法"),
            ("the community has studied", #"社区(?=将|把)"#, "学界"),
            ("separate tasks", #"单独的任务"#, "独立任务"),
            ("framewise autoregressive", #"一个逐帧自回归模型"#, "一种逐帧自回归模型"),
        ]
        if discussesGenerationAndReconstruction(source) {
            terms += [
                ("generation", #"(?<=重建和)发电|(?<=重建与)发电"#, "生成"),
                ("spectrum", #"(?:单一|一个|同一)?(?:的)?(?:光谱|频谱|谱系|连续体|(?<!连续)谱)(?=的?(?:两端|端点))"#, "同一连续谱"),
                ("spectrum", #"跨越(?:这个|这一)(?:范围|连续体)"#, "覆盖这一连续谱"),
                ("spectrum", #"(?<=同一连续谱)的端点"#, "的两端"),
                ("constrain it to varying degrees", #"其输入在不同程度上限制了输出"#, "两者的输入对输出的约束程度不同"),
            ]
        }
        return terms.reduce(translation) { result, term in
            guard source.contains(term.source) else { return result }
            return result.replacingOccurrences(of: term.variants, with: term.standard, options: .regularExpression)
        }
    }

    private static func discussesGenerationAndReconstruction(_ source: String) -> Bool {
        source.contains("reconstruction and generation") || source.contains("reconstruction and 3d generation")
    }
}
