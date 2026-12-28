import AVFoundation
import CoreImage
import Photos
import SwiftUI
import UIKit

// MARK: - 灰阶卡配置（以卡片自带数据为准，可以在这里修改）

enum ChartConfig {
    /// 界面上显示的名称（随系统语言变化）。从左到右：白、N8、N6.5、N5、N3.5、黑
    static var labels: [String] {
        [NSLocalizedString("patch.white", comment: ""), "N8", "N6.5", "N5", "N3.5",
         NSLocalizedString("patch.black", comment: "")]
    }
    /// CSV 里用的固定名称（不随语言变化，方便汇总）
    static let ids = ["White", "N8", "N6.5", "N5", "N3.5", "Black"]
    /// 各灰块的光学密度（反射率 = 10^-密度）。请对照你的卡片数据确认。
    static let densities: [Double] = [0.05, 0.23, 0.44, 0.70, 1.05, 1.50]
    /// 基准块的序号（从 0 起算），N5 反射率约 20%
    static let referenceIndex = 3

    static var count: Int { ids.count }

    /// 每个灰块相对基准块的真实 EV 差
    static var trueDeltaEV: [Double] {
        let refl = densities.map { pow(10.0, -$0) }
        let ref = refl[referenceIndex]
        return refl.map { log2($0 / ref) }
    }
}

// MARK: - 数据结构

struct FrameStats: Codable {
    var linY: [Double]      // 线性亮度均值
    var encR: [Double]      // 编码后的 R 均值（0...1）
    var encG: [Double]
    var encB: [Double]
    var clipped: [Double]   // 接近饱和（>=250）的像素比例

    static func zero() -> FrameStats {
        let z = [Double](repeating: 0, count: ChartConfig.count)
        return FrameStats(linY: z, encR: z, encG: z, encB: z, clipped: z)
    }
}

/// 相对基准块的 EV 差
func deltaEV(from linY: [Double]) -> [Double] {
    let ref = max(linY[ChartConfig.referenceIndex], 1e-9)
    return linY.map { log2(max($0, 1e-9) / ref) }
}

/// 快门时间的文字，例如 1/120 或 0.8
func shutterText(_ secs: Double) -> String {
    if secs <= 0 { return "—" }
    if secs >= 0.5 { return String(format: "%.1f", secs) }
    return "1/\(Int((1.0 / secs).rounded()))"
}

struct Accum {
    var n = 0
    var sum = FrameStats.zero()

    mutating func add(_ s: FrameStats) {
        n += 1
        for i in 0..<ChartConfig.count {
            sum.linY[i] += s.linY[i]
            sum.encR[i] += s.encR[i]
            sum.encG[i] += s.encG[i]
            sum.encB[i] += s.encB[i]
            sum.clipped[i] += s.clipped[i]
        }
    }

    func averaged() -> FrameStats {
        var out = sum
        let d = Double(max(n, 1))
        for i in 0..<ChartConfig.count {
            out.linY[i] /= d
            out.encR[i] /= d
            out.encG[i] /= d
            out.encB[i] /= d
            out.clipped[i] /= d
        }
        return out
    }
}

// MARK: - 设备与软件信息（自动识别）

enum DeviceInfo {
    /// 机型标识，例如 iPhone16,1（模拟器上取模拟的机型）
    static var identifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return sim
        }
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        return mirror.children.reduce("") { result, element in
            guard let value = element.value as? Int8, value != 0 else { return result }
            return result + String(UnicodeScalar(UInt8(value)))
        }
    }

    /// 可读的机型名称；对照表里没有就直接显示机型标识
    static var modelName: String { names[identifier] ?? identifier }

    /// iOS 版本，例如 18.2 或 26.0.1
    static var iosVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)"
                                   : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// 测试 App 自己的版本，例如 1.0 (1)
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    /// 机型标识 -> 机型名称。CSV 里始终保留原始标识，以标识为准。
    static let names: [String: String] = [
        // iPhone 12
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        // iPhone 13
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
        "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,6": "iPhone SE (3rd generation)",
        // iPhone 14
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        // iPhone 15
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        // iPhone 16
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,5": "iPhone 16e",
        // iPhone 17
        "iPhone18,3": "iPhone 17", "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,4": "iPhone Air",
        "iPhone18,5": "iPhone 17e",
        // iPhone 18（只收录查到的标识）
        "iPhone19,3": "iPhone 18 Pro Max", "iPhone19,7": "iPhone 18 Pro Max"
    ]
}

/// 每次记录时固定下来的拍摄环境信息（保存进记录，之后系统升级也不会改变）
struct CaptureInfo: Codable {
    var modelID: String
    var modelName: String
    var ios: String
    var appVersion: String
    var camera: String      // 摄像头名称
    var videoHDR: String    // on / off / unsupported
    var colorSpace: String
    var videoSize: String   // 例如 1920x1080
    // 白平衡（旧版本保存的记录没有这些项）
    var wbMode: String? = nil
    var wbTempK: Double? = nil
    var wbTint: Double? = nil
    var gainR: Double? = nil
    var gainG: Double? = nil
    var gainB: Double? = nil
}

struct Record: Identifiable, Codable {
    let id: Int
    let timestamp: Date
    let lighting: String
    let iso: Float
    let exposureSeconds: Double
    let aperture: Float
    let stats: FrameStats
    let capture: CaptureInfo?   // 旧版本保存的记录没有这一项
}

// MARK: - 曝光阶梯测试的数据

struct LadderStep: Codable {
    var stepEV: Int              // 相对基准曝光的档数，例如 -3...+2
    var requestedSeconds: Double
    var actualSeconds: Double
    var iso: Float
    var stats: FrameStats?       // 被跳过的档位没有数据
    var skipped: Bool
}

struct LadderRun: Identifiable, Codable {
    let id: Int
    let timestamp: Date
    let lighting: String
    let baseSeconds: Double
    let baseISO: Float
    let steps: [LadderStep]
    let capture: CaptureInfo?
}

enum LadderStatus { case ok, clipped, dark, skipped }

struct LadderRow: Identifiable {
    let id: Int
    let stepEV: Int
    let seconds: Double
    let measured: Double?        // 各有效取样位置的平均
    let status: LadderStatus
}

enum LadderMath {
    static let darkFloor = 0.004   // 线性亮度低于它，认为噪点太大
    static let clipLimit = 0.02    // 饱和像素比例超过它，认为被截断

    static func baseStats(_ run: LadderRun) -> FrameStats? {
        for s in run.steps where s.stepEV == 0 && !s.skipped {
            if let st = s.stats { return st }
        }
        return nil
    }

    /// 基准曝光下 6 个取样位置之间的亮度差（EV），用来检查画面是否均匀
    static func uniformity(_ run: LadderRun) -> Double? {
        guard let b = baseStats(run) else { return nil }
        let ys = b.linY.filter { $0 > 1e-9 }
        guard let mx = ys.max(), let mn = ys.min() else { return nil }
        return log2(mx / mn)
    }

    /// 某一档、某个取样位置的测得 EV 差（相对 0 档）；数据无效时返回 nil
    static func boxMeasured(_ step: LadderStep, base: FrameStats, box i: Int) -> Double? {
        guard !step.skipped, let s = step.stats else { return nil }
        if s.clipped[i] > clipLimit || base.clipped[i] > clipLimit { return nil }
        if s.linY[i] < darkFloor || base.linY[i] < darkFloor { return nil }
        return log2(s.linY[i] / base.linY[i])
    }

    static func rows(_ run: LadderRun) -> [LadderRow] {
        guard let base = baseStats(run) else { return [] }
        var out: [LadderRow] = []
        for st in run.steps {
            guard !st.skipped, let s = st.stats else {
                out.append(LadderRow(id: st.stepEV, stepEV: st.stepEV, seconds: st.requestedSeconds,
                                     measured: nil, status: .skipped))
                continue
            }
            var vals: [Double] = []
            var clipped = false
            var dark = false
            for i in 0..<ChartConfig.count {
                if let v = boxMeasured(st, base: base, box: i) {
                    vals.append(v)
                } else if s.clipped[i] > clipLimit || base.clipped[i] > clipLimit {
                    clipped = true
                } else {
                    dark = true
                }
            }
            if vals.count >= 3 {
                let mean = vals.reduce(0, +) / Double(vals.count)
                out.append(LadderRow(id: st.stepEV, stepEV: st.stepEV, seconds: st.actualSeconds,
                                     measured: mean, status: .ok))
            } else {
                let status: LadderStatus = clipped ? .clipped : (dark ? .dark : .skipped)
                out.append(LadderRow(id: st.stepEV, stepEV: st.stepEV, seconds: st.actualSeconds,
                                     measured: nil, status: status))
            }
        }
        return out
    }
}

// MARK: - 画面分析

enum FrameAnalyzer {
    /// sRGB 解码表：0...255 -> 线性值
    static let lut: [Double] = (0...255).map { v in
        let c = Double(v) / 255.0
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// 把一个 0...1 的 sRGB 编码值还原成线性值
    static func decode(_ v: Double) -> Double {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    /// rois 是相对于视频帧的归一化矩形（0...1，原点在左上）
    static func analyze(_ pb: CVPixelBuffer, rois: [CGRect]) -> FrameStats? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }

        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var out = FrameStats.zero()

        for (i, roi) in rois.enumerated() {
            let x0 = max(0, min(w - 1, Int(Double(roi.minX) * Double(w))))
            let x1 = max(0, min(w, Int(Double(roi.maxX) * Double(w))))
            let y0 = max(0, min(h - 1, Int(Double(roi.minY) * Double(h))))
            let y1 = max(0, min(h, Int(Double(roi.maxY) * Double(h))))
            if x1 - x0 < 4 || y1 - y0 < 4 { return nil }

            var sumY = 0.0, sumR = 0.0, sumG = 0.0, sumB = 0.0
            var clipped = 0.0
            var n = 0.0

            var y = y0
            while y < y1 {
                let row = p + y * rowBytes
                var x = x0
                while x < x1 {
                    let px = row + x * 4          // BGRA
                    let b = Int(px[0])
                    let g = Int(px[1])
                    let r = Int(px[2])
                    let yy = 0.2126 * lut[r] + 0.7152 * lut[g] + 0.0722 * lut[b]
                    sumY += yy
                    sumR += Double(r)
                    sumG += Double(g)
                    sumB += Double(b)
                    if max(r, max(g, b)) >= 250 { clipped += 1 }
                    n += 1
                    x += 2
                }
                y += 2
            }

            out.linY[i] = sumY / n
            out.encR[i] = sumR / n / 255.0
            out.encG[i] = sumG / n / 255.0
            out.encB[i] = sumB / n / 255.0
            out.clipped[i] = clipped / n
        }
        return out
    }
}

// MARK: - 记录卡图片（保存到相册和“文件”）

enum CardRenderer {
    /// 在原始画面上画出 6 个取样框（用来检查取样位置是否正确）
    static func annotatedFrame(_ cg: CGImage, rois: [CGRect], clipped: [Double]) -> CGImage? {
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
        let image = renderer.image { _ in
            UIImage(cgImage: cg).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            for (i, roi) in rois.enumerated() {
                let rect = CGRect(x: roi.minX * w, y: roi.minY * h,
                                  width: roi.width * w, height: roi.height * h)
                let color: UIColor = (i < clipped.count && clipped[i] > 0.02) ? .red : .green
                color.setStroke()
                let path = UIBezierPath(rect: rect)
                path.lineWidth = 6
                path.stroke()
            }
        }
        return image.cgImage
    }

    static func render(record r: Record, frame: CGImage?, rois: [CGRect]) -> UIImage {
        let size = CGSize(width: 1080, height: 1700)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let trueEV = ChartConfig.trueDeltaEV
        let measured = deltaEV(from: r.stats.linY)
        let labels = ChartConfig.labels

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"

        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            let ink = UIColor(white: 0.1, alpha: 1)
            let sub = UIColor(white: 0.4, alpha: 1)

            func text(_ s: String, x: CGFloat, y: CGFloat, size fs: CGFloat,
                      bold: Bool = false, color: UIColor = UIColor(white: 0.1, alpha: 1),
                      width: CGFloat = 1000, align: NSTextAlignment = .left) {
                let style = NSMutableParagraphStyle()
                style.alignment = align
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: bold ? UIFont.boldSystemFont(ofSize: fs) : UIFont.systemFont(ofSize: fs),
                    .foregroundColor: color,
                    .paragraphStyle: style
                ]
                (s as NSString).draw(in: CGRect(x: x, y: y, width: width, height: fs * 1.4),
                                     withAttributes: attrs)
            }

            // 标题和基本信息
            text("ChartMeter  #\(r.id)", x: 40, y: 28, size: 42, bold: true, color: ink)
            text(df.string(from: r.timestamp), x: 40, y: 84, size: 28, color: sub)

            let cap = r.capture
            let modelText = "\(cap?.modelName ?? DeviceInfo.modelName) (\(cap?.modelID ?? DeviceInfo.identifier))  ·  iOS \(cap?.ios ?? DeviceInfo.iosVersion)"
            text(modelText, x: 40, y: 120, size: 28, color: sub)
            text(String(format: "ISO %.0f   %@ s   f/%.2f", r.iso, shutterText(r.exposureSeconds), r.aperture),
                 x: 40, y: 154, size: 28, color: sub)

            var wbText = "WB ?"
            if let mode = cap?.wbMode {
                wbText = "WB \(mode)"
                if let t = cap?.wbTempK { wbText += String(format: " %.0fK", t) }
            }
            let setup = "HDR \(cap?.videoHDR ?? "?")  ·  \(wbText)  ·  \(cap?.videoSize ?? "?")  ·  \(cap?.colorSpace ?? "?")  ·  v\(cap?.appVersion ?? "?")"
            text(setup, x: 40, y: 188, size: 24, color: sub)
            text("\(NSLocalizedString("card.lighting", comment: "")): \(r.lighting)",
                 x: 40, y: 224, size: 30, color: ink)

            // 画面（竖屏方向）和取样框
            if let cg = frame, let annotated = annotatedFrame(cg, rois: rois, clipped: r.stats.clipped) {
                let portrait = UIImage(cgImage: annotated, scale: 1, orientation: .right)
                let h: CGFloat = 780
                let w: CGFloat = h * 9.0 / 16.0
                portrait.draw(in: CGRect(x: 40, y: 280, width: w, height: h))
            }

            // 右侧：说明
            text(NSLocalizedString("card.note", comment: ""), x: 520, y: 280, size: 26, color: sub, width: 520)

            // 表格
            let top: CGFloat = 1100
            let rowH: CGFloat = 72
            let cols: [(String, CGFloat, CGFloat)] = [
                (NSLocalizedString("col.patch", comment: ""), 40, 170),
                (NSLocalizedString("col.true", comment: ""), 210, 190),
                (NSLocalizedString("col.measured", comment: ""), 400, 210),
                (NSLocalizedString("col.error", comment: ""), 610, 210),
                (NSLocalizedString("col.clip", comment: ""), 820, 220)
            ]
            UIColor(white: 0.92, alpha: 1).setFill()
            ctx.fill(CGRect(x: 40, y: top, width: 1000, height: rowH))
            for c in cols {
                text(c.0, x: c.1 + 8, y: top + 18, size: 28, bold: true, color: ink, width: c.2 - 8)
            }
            for i in 0..<ChartConfig.count {
                let y = top + rowH * CGFloat(i + 1)
                if i % 2 == 1 {
                    UIColor(white: 0.97, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 40, y: y, width: 1000, height: rowH))
                }
                let err = measured[i] - trueEV[i]
                let errColor: UIColor = abs(err) <= 0.2 ? UIColor(red: 0.1, green: 0.55, blue: 0.2, alpha: 1)
                                                         : UIColor(red: 0.85, green: 0.4, blue: 0.0, alpha: 1)
                text(labels[i], x: cols[0].1 + 8, y: y + 18, size: 28, color: ink, width: cols[0].2 - 8)
                text(String(format: "%+.2f", trueEV[i]), x: cols[1].1 + 8, y: y + 18, size: 28, color: ink, width: cols[1].2 - 8)
                text(String(format: "%+.2f", measured[i]), x: cols[2].1 + 8, y: y + 18, size: 28, color: ink, width: cols[2].2 - 8)
                text(String(format: "%+.2f", err), x: cols[3].1 + 8, y: y + 18, size: 28, bold: true, color: errColor, width: cols[3].2 - 8)
                let clipColor: UIColor = r.stats.clipped[i] > 0.02 ? .red : ink
                text(String(format: "%.1f%%", r.stats.clipped[i] * 100), x: cols[4].1 + 8, y: y + 18, size: 28, color: clipColor, width: cols[4].2 - 8)
            }
            UIColor(white: 0.7, alpha: 1).setStroke()
            let border = UIBezierPath(rect: CGRect(x: 40, y: top, width: 1000, height: rowH * 7))
            border.lineWidth = 1.5
            border.stroke()
        }
    }
}

// MARK: - 相机与记录

final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    @Published var isRunning = false
    @Published var live = FrameStats.zero()
    @Published var exposureText = "—"
    @Published var infoText = ""
    @Published var message = ""
    @Published var isRecording = false
    @Published var records: [Record] = []
    @Published var exportURL: URL?
    @Published var wbLocked = false
    @Published var ladders: [LadderRun] = []
    @Published var ladderRunning = false
    @Published var ladderProgress = ""
    @Published var ladderExportURL: URL?

    private struct LadderState {
        var lighting: String
        var baseSeconds: Double
        var baseISO: Float
        var evs: [Int]
        var index: Int
        var steps: [LadderStep]
        var wbWasLocked: Bool
    }

    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "chartmeter.frames")
    private let ciContext = CIContext()
    private var device: AVCaptureDevice?
    private var configured = false
    private var rois: [CGRect] = []          // 只在 queue 上读写
    private var accum: Accum?                // 只在 queue 上读写
    private var pendingLighting = ""         // 只在 queue 上读写
    private var pendingSaveToPhotos = true   // 只在 queue 上读写
    private var ladder: LadderState?         // 只在 queue 上读写
    private var ladderAccum: Accum?          // 只在 queue 上读写
    private var frameCounter = 0
    private let framesPerRecord = 30         // 约 1 秒
    private let ladderFrames = 20            // 阶梯每一档采样约 0.7 秒
    private let ladderEVs = [-3, -2, -1, 0, 1, 2]
    private var nextRecordID = 1             // 只在主线程读写
    private var nextLadderID = 1             // 只在主线程读写

    override init() {
        super.init()
        loadRecords()                        // 启动时读回上次保存的记录
        loadLadders()
    }

    // MARK: 保存位置（Documents 文件夹，在“文件”App 里可见）

    private static var storeDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var recordsURL: URL {
        CameraModel.storeDirectory.appendingPathComponent("records.json")
    }
    private var csvURL: URL {
        CameraModel.storeDirectory.appendingPathComponent("chartmeter_\(DeviceInfo.identifier).csv")
    }
    private var cardsURL: URL {
        CameraModel.storeDirectory.appendingPathComponent("cards", isDirectory: true)
    }
    private var laddersURL: URL {
        CameraModel.storeDirectory.appendingPathComponent("ladders.json")
    }
    private var ladderCSVURL: URL {
        CameraModel.storeDirectory.appendingPathComponent("chartmeter_ladder_\(DeviceInfo.identifier).csv")
    }

    private func loadRecords() {
        guard let data = try? Data(contentsOf: recordsURL),
              let saved = try? JSONDecoder().decode([Record].self, from: data) else { return }
        records = saved
        nextRecordID = (saved.map { $0.id }.max() ?? 0) + 1
        writeCSV()
    }

    private func saveRecords() {
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: recordsURL, options: .atomic)
        } catch {
            message = NSLocalizedString("msg.saveFailed", comment: "")
        }
    }

    private func loadLadders() {
        guard let data = try? Data(contentsOf: laddersURL),
              let saved = try? JSONDecoder().decode([LadderRun].self, from: data) else { return }
        ladders = saved
        nextLadderID = (saved.map { $0.id }.max() ?? 0) + 1
        writeLadderCSV()
    }

    private func saveLadders() {
        do {
            let data = try JSONEncoder().encode(ladders)
            try data.write(to: laddersURL, options: .atomic)
        } catch {
            message = NSLocalizedString("msg.saveFailed", comment: "")
        }
    }

    // MARK: 启停

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            queue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.queue.async { self.configureAndRun() }
                } else {
                    DispatchQueue.main.async {
                        self.message = NSLocalizedString("msg.cameraDenied", comment: "")
                    }
                }
            }
        default:
            message = NSLocalizedString("msg.cameraDenied", comment: "")
        }
    }

    func stop() {
        queue.async {
            self.ladderFail(showMessage: false)
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.isRunning = false }
        }
    }

    func setROIs(_ newROIs: [CGRect]) {
        queue.async { self.rois = newROIs }
    }

    private func configureAndRun() {
        if configured {
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async { self.isRunning = true }
            return
        }

        // 只用 1x 主摄，避免系统在多个镜头之间自动切换
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: dev) else {
            DispatchQueue.main.async {
                self.message = NSLocalizedString("msg.noCamera", comment: "")
            }
            return
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        }
        if session.canAddInput(input) { session.addInput(input) }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        do {
            try dev.lockForConfiguration()
            // 关闭视频 HDR
            if dev.activeFormat.isVideoHDRSupported {
                dev.automaticallyAdjustsVideoHDREnabled = false
                dev.isVideoHDREnabled = false
            }
            // 关闭弱光增强
            if dev.isLowLightBoostSupported {
                dev.automaticallyEnablesLowLightBoostWhenAvailable = false
            }
            // 连续自动曝光，不锁定，曝光补偿为 0
            if dev.isExposureModeSupported(.continuousAutoExposure) {
                dev.exposureMode = .continuousAutoExposure
            }
            dev.setExposureTargetBias(0, completionHandler: nil)
            if dev.isFocusModeSupported(.continuousAutoFocus) {
                dev.focusMode = .continuousAutoFocus
            }
            dev.unlockForConfiguration()
        } catch {
            DispatchQueue.main.async {
                self.message = String(format: NSLocalizedString("msg.configFailed", comment: ""),
                                      error.localizedDescription)
            }
        }

        device = dev
        configured = true
        session.startRunning()

        let cap = captureInfo()
        let info = "\(cap.modelName) · iOS \(cap.ios) · v\(cap.appVersion) · HDR \(cap.videoHDR)"
        DispatchQueue.main.async {
            self.infoText = info
            self.isRunning = true
        }
    }

    // MARK: 白平衡

    private func clampGains(_ g: AVCaptureDevice.WhiteBalanceGains,
                            _ d: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains {
        let m = d.maxWhiteBalanceGain
        return AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1.0), m),
                                                 greenGain: min(max(g.greenGain, 1.0), m),
                                                 blueGain: min(max(g.blueGain, 1.0), m))
    }

    /// 锁定或恢复自动白平衡
    func setWhiteBalanceLocked(_ locked: Bool) {
        wbLocked = locked
        queue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                if locked {
                    if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                        d.setWhiteBalanceModeLocked(with: self.clampGains(d.deviceWhiteBalanceGains, d),
                                                    completionHandler: nil)
                    }
                } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                d.unlockForConfiguration()
            } catch {
                DispatchQueue.main.async {
                    self.message = String(format: NSLocalizedString("msg.configFailed", comment: ""),
                                          error.localizedDescription)
                }
            }
        }
    }

    private func whiteBalanceSnapshot() -> (mode: String, temp: Double, tint: Double, r: Double, g: Double, b: Double)? {
        guard let d = device else { return nil }
        let gains = clampGains(d.deviceWhiteBalanceGains, d)
        let tt = d.temperatureAndTintValues(for: gains)
        let mode = d.whiteBalanceMode == .locked ? "locked" : "auto"
        return (mode, Double(tt.temperature), Double(tt.tint),
                Double(gains.redGain), Double(gains.greenGain), Double(gains.blueGain))
    }

    // MARK: 灰阶卡记录

    func record(lighting: String, saveToPhotos: Bool) {
        guard !isRecording, !ladderRunning, isRunning else { return }
        isRecording = true
        let label = lighting.replacingOccurrences(of: ",", with: " ")
        queue.async {
            self.pendingLighting = label
            self.pendingSaveToPhotos = saveToPhotos
            self.accum = Accum()
        }
    }

    func clearRecords() {
        records = []
        exportURL = nil
        try? FileManager.default.removeItem(at: recordsURL)
        try? FileManager.default.removeItem(at: csvURL)
        try? FileManager.default.removeItem(at: cardsURL)
    }

    func clearLadders() {
        ladders = []
        ladderExportURL = nil
        try? FileManager.default.removeItem(at: laddersURL)
        try? FileManager.default.removeItem(at: ladderCSVURL)
    }

    // MARK: 曝光阶梯测试

    /// 对着均匀灰面，自动把快门每次改变 1 EV，检查亮度是否按预期成倍变化
    func startLadder(lighting: String) {
        guard isRunning, !isRecording, !ladderRunning else { return }
        ladderRunning = true
        ladderProgress = ""
        let label = lighting.replacingOccurrences(of: ",", with: " ")
        queue.async { self.ladderBegin(lighting: label) }
    }

    private func ladderBegin(lighting: String) {
        guard let dev = device, dev.isExposureModeSupported(.custom) else {
            DispatchQueue.main.async {
                self.message = NSLocalizedString("msg.ladderUnsupported", comment: "")
                self.ladderRunning = false
            }
            return
        }
        let wasLocked = dev.whiteBalanceMode == .locked
        if !wasLocked {
            // 锁定白平衡，避免亮度变化引起白平衡漂移
            do {
                try dev.lockForConfiguration()
                if dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                    dev.setWhiteBalanceModeLocked(with: clampGains(dev.deviceWhiteBalanceGains, dev),
                                                  completionHandler: nil)
                }
                dev.unlockForConfiguration()
            } catch {
                ladderFail(showMessage: true)
                return
            }
        }
        ladder = LadderState(lighting: lighting,
                             baseSeconds: CMTimeGetSeconds(dev.exposureDuration),
                             baseISO: dev.iso,
                             evs: ladderEVs,
                             index: 0,
                             steps: [],
                             wbWasLocked: wasLocked)
        ladderApplyStep()
    }

    private func ladderApplyStep() {
        guard let dev = device, var st = ladder else { return }
        if st.index >= st.evs.count {
            ladderFinish()
            return
        }

        let k = st.evs[st.index]
        let secs = st.baseSeconds * pow(2.0, Double(k))
        let minD = CMTimeGetSeconds(dev.activeFormat.minExposureDuration)
        let maxD = CMTimeGetSeconds(dev.activeFormat.maxExposureDuration)
        let progress = String(format: NSLocalizedString("ladder.progress", comment: ""),
                              st.index + 1, st.evs.count)
        DispatchQueue.main.async { self.ladderProgress = progress }

        // 超出相机允许的快门范围，这一档跳过
        if secs < minD || secs > maxD {
            st.steps.append(LadderStep(stepEV: k, requestedSeconds: secs, actualSeconds: 0,
                                       iso: st.baseISO, stats: nil, skipped: true))
            st.index += 1
            ladder = st
            ladderApplyStep()
            return
        }

        let iso = min(max(st.baseISO, dev.activeFormat.minISO), dev.activeFormat.maxISO)
        do {
            try dev.lockForConfiguration()
            dev.setExposureModeCustom(duration: CMTimeMakeWithSeconds(secs, preferredTimescale: 1_000_000_000),
                                      iso: iso) { _ in
                // 等曝光稳定后再开始采样
                self.queue.asyncAfter(deadline: .now() + 0.8) {
                    guard self.ladder != nil else { return }
                    self.ladderAccum = Accum()
                }
            }
            dev.unlockForConfiguration()
        } catch {
            ladderFail(showMessage: true)
        }
    }

    private func ladderFinishStep() {
        guard let dev = device, var st = ladder, let acc = ladderAccum else { return }
        ladderAccum = nil
        let k = st.evs[st.index]
        st.steps.append(LadderStep(stepEV: k,
                                   requestedSeconds: st.baseSeconds * pow(2.0, Double(k)),
                                   actualSeconds: CMTimeGetSeconds(dev.exposureDuration),
                                   iso: dev.iso,
                                   stats: acc.averaged(),
                                   skipped: false))
        st.index += 1
        ladder = st
        ladderApplyStep()
    }

    private func ladderRestoreCamera(wbWasLocked: Bool) {
        guard let dev = device else { return }
        do {
            try dev.lockForConfiguration()
            if dev.isExposureModeSupported(.continuousAutoExposure) {
                dev.exposureMode = .continuousAutoExposure
            }
            dev.setExposureTargetBias(0, completionHandler: nil)
            if !wbWasLocked && dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                dev.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            dev.unlockForConfiguration()
        } catch {
            // 恢复失败也不影响已保存的数据
        }
    }

    private func ladderFinish() {
        guard let st = ladder else { return }
        ladder = nil
        ladderAccum = nil
        let cap = captureInfo()           // 在恢复白平衡之前读取
        ladderRestoreCamera(wbWasLocked: st.wbWasLocked)
        DispatchQueue.main.async {
            let run = LadderRun(id: self.nextLadderID,
                                timestamp: Date(),
                                lighting: st.lighting,
                                baseSeconds: st.baseSeconds,
                                baseISO: st.baseISO,
                                steps: st.steps,
                                capture: cap)
            self.nextLadderID += 1
            self.ladders.append(run)
            self.saveLadders()
            self.writeLadderCSV()
            self.ladderRunning = false
            self.ladderProgress = ""
        }
    }

    /// 出错或中断时，恢复相机并结束阶梯测试
    private func ladderFail(showMessage: Bool) {
        let wasLocked = ladder?.wbWasLocked ?? true
        let wasActive = ladder != nil
        ladder = nil
        ladderAccum = nil
        if wasActive { ladderRestoreCamera(wbWasLocked: wasLocked) }
        DispatchQueue.main.async {
            self.ladderRunning = false
            self.ladderProgress = ""
            if showMessage {
                self.message = NSLocalizedString("msg.ladderFailed", comment: "")
            }
        }
    }

    // MARK: 视频帧回调（在 queue 上）

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard rois.count == ChartConfig.count,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer),
              let stats = FrameAnalyzer.analyze(pb, rois: rois) else { return }

        frameCounter += 1
        if frameCounter % 6 == 0 {
            let text = exposureDescription()
            DispatchQueue.main.async {
                self.live = stats
                self.exposureText = text
            }
        }

        // 曝光阶梯：当前这一档的采样
        if ladderAccum != nil {
            ladderAccum!.add(stats)
            if ladderAccum!.n >= ladderFrames {
                ladderFinishStep()
            }
        }

        // 灰阶卡记录
        if accum != nil {
            accum!.add(stats)
            if accum!.n >= framesPerRecord {
                let avg = accum!.averaged()
                let lighting = pendingLighting
                let toPhotos = pendingSaveToPhotos
                let roiSnapshot = rois
                accum = nil

                // 留下当前这一帧，用于记录卡图片
                let ci = CIImage(cvPixelBuffer: pb)
                let frameImage = ciContext.createCGImage(ci, from: ci.extent)

                let iso = device?.iso ?? 0
                let secs = device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0
                let ap = device?.lensAperture ?? 0
                let capture = captureInfo()

                DispatchQueue.main.async {
                    let rec = Record(id: self.nextRecordID,
                                     timestamp: Date(),
                                     lighting: lighting,
                                     iso: iso,
                                     exposureSeconds: secs,
                                     aperture: ap,
                                     stats: avg,
                                     capture: capture)
                    self.nextRecordID += 1
                    self.records.append(rec)
                    self.isRecording = false
                    self.saveRecords()
                    self.writeCSV()
                    self.saveCard(for: rec, frame: frameImage, rois: roiSnapshot, toPhotos: toPhotos)
                }
            }
        }
    }

    private func exposureDescription() -> String {
        guard let d = device else { return "—" }
        let secs = CMTimeGetSeconds(d.exposureDuration)
        var wb = ""
        if let w = whiteBalanceSnapshot() {
            wb = String(format: "   WB %@ %.0fK", w.mode, w.temp)
        }
        return String(format: "ISO %.0f   %@ s   f/%.2f%@", d.iso, shutterText(secs), d.lensAperture, wb)
    }

    /// 读取当前的机型、系统、摄像头、HDR 和白平衡状态
    private func captureInfo() -> CaptureInfo {
        var cam = "?", hdr = "n/a", space = "?", size = "?"
        if let d = device {
            cam = d.localizedName.replacingOccurrences(of: ",", with: " ")
            hdr = d.activeFormat.isVideoHDRSupported ? (d.isVideoHDREnabled ? "on" : "off") : "unsupported"
            switch d.activeColorSpace {
            case .sRGB: space = "sRGB"
            case .P3_D65: space = "P3_D65"
            default: space = "other(\(d.activeColorSpace.rawValue))"
            }
            let dim = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
            size = "\(dim.width)x\(dim.height)"
        }
        var info = CaptureInfo(modelID: DeviceInfo.identifier,
                               modelName: DeviceInfo.modelName,
                               ios: DeviceInfo.iosVersion,
                               appVersion: DeviceInfo.appVersion,
                               camera: cam,
                               videoHDR: hdr,
                               colorSpace: space,
                               videoSize: size)
        if let w = whiteBalanceSnapshot() {
            info.wbMode = w.mode
            info.wbTempK = w.temp
            info.wbTint = w.tint
            info.gainR = w.r
            info.gainG = w.g
            info.gainB = w.b
        }
        return info
    }

    // MARK: 记录卡：保存到“文件”和相册

    private func saveCard(for rec: Record, frame: CGImage?, rois: [CGRect], toPhotos: Bool) {
        let card = CardRenderer.render(record: rec, frame: frame, rois: rois)

        // 1) “文件” App：Documents/cards/record_001.jpg
        if let data = card.jpegData(compressionQuality: 0.9) {
            do {
                try FileManager.default.createDirectory(at: cardsURL, withIntermediateDirectories: true)
                let name = String(format: "record_%03d.jpg", rec.id)
                try data.write(to: cardsURL.appendingPathComponent(name), options: .atomic)
            } catch {
                message = NSLocalizedString("msg.saveFailed", comment: "")
            }
        }

        // 2) 相册（最近项目）
        if toPhotos {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    DispatchQueue.main.async {
                        self.message = NSLocalizedString("msg.photosDenied", comment: "")
                    }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: card)
                }, completionHandler: { success, _ in
                    if !success {
                        DispatchQueue.main.async {
                            self.message = NSLocalizedString("msg.photosFailed", comment: "")
                        }
                    }
                })
            }
        }
    }

    // MARK: CSV

    static func deviceIdentifier() -> String { DeviceInfo.identifier }

    private func fmt(_ v: Double?, _ f: String) -> String {
        guard let v = v else { return "" }
        return String(format: f, v)
    }

    private func writeCSV() {
        let iso8601 = ISO8601DateFormatter()
        let trueEV = ChartConfig.trueDeltaEV

        var lines = ["record_id,timestamp,device,model_name,ios,app_version,camera,video_hdr,color_space,video_size,wb_mode,wb_temp_K,wb_tint,gain_r,gain_g,gain_b,lighting,iso,exposure_s,aperture,patch,true_dEV,measured_dEV,error_EV,Y_linear,R_enc,G_enc,B_enc,clipped_frac,Y_green_linear,measured_dEV_G,error_EV_G"]

        for r in records {
            let measured = deltaEV(from: r.stats.linY)
            // 只用绿色通道的亮度：用来判断白平衡变化有没有影响
            let linG = r.stats.encG.map { FrameAnalyzer.decode($0) }
            let measuredG = deltaEV(from: linG)
            let cap = r.capture
            for i in 0..<ChartConfig.count {
                let cols: [String] = [
                    "\(r.id)",
                    iso8601.string(from: r.timestamp),
                    cap?.modelID ?? DeviceInfo.identifier,
                    cap?.modelName ?? DeviceInfo.modelName,
                    cap?.ios ?? DeviceInfo.iosVersion,
                    cap?.appVersion ?? "",
                    cap?.camera ?? "",
                    cap?.videoHDR ?? "",
                    cap?.colorSpace ?? "",
                    cap?.videoSize ?? "",
                    cap?.wbMode ?? "",
                    fmt(cap?.wbTempK, "%.0f"),
                    fmt(cap?.wbTint, "%.1f"),
                    fmt(cap?.gainR, "%.4f"),
                    fmt(cap?.gainG, "%.4f"),
                    fmt(cap?.gainB, "%.4f"),
                    r.lighting,
                    String(format: "%.0f", r.iso),
                    String(format: "%.6f", r.exposureSeconds),
                    String(format: "%.2f", r.aperture),
                    ChartConfig.ids[i],
                    String(format: "%.3f", trueEV[i]),
                    String(format: "%.3f", measured[i]),
                    String(format: "%.3f", measured[i] - trueEV[i]),
                    String(format: "%.6f", r.stats.linY[i]),
                    String(format: "%.4f", r.stats.encR[i]),
                    String(format: "%.4f", r.stats.encG[i]),
                    String(format: "%.4f", r.stats.encB[i]),
                    String(format: "%.4f", r.stats.clipped[i]),
                    String(format: "%.6f", linG[i]),
                    String(format: "%.3f", measuredG[i]),
                    String(format: "%.3f", measuredG[i] - trueEV[i])
                ]
                lines.append(cols.joined(separator: ","))
            }
        }

        // 开头加 BOM，Excel 才能正确显示中文
        let text = "\u{FEFF}" + lines.joined(separator: "\n")
        do {
            try text.write(to: csvURL, atomically: true, encoding: .utf8)
            exportURL = csvURL
        } catch {
            message = NSLocalizedString("msg.exportFailed", comment: "")
        }
    }

    private func writeLadderCSV() {
        let iso8601 = ISO8601DateFormatter()

        var lines = ["ladder_id,timestamp,device,model_name,ios,app_version,camera,video_hdr,wb_mode,wb_temp_K,lighting,base_iso,base_exposure_s,step_EV,requested_s,actual_s,iso,box,Y_linear,measured_dEV,expected_dEV,error_EV,clipped_frac,valid"]

        for run in ladders {
            let cap = run.capture
            let base = LadderMath.baseStats(run)
            let head: [String] = [
                "\(run.id)",
                iso8601.string(from: run.timestamp),
                cap?.modelID ?? DeviceInfo.identifier,
                cap?.modelName ?? DeviceInfo.modelName,
                cap?.ios ?? DeviceInfo.iosVersion,
                cap?.appVersion ?? "",
                cap?.camera ?? "",
                cap?.videoHDR ?? "",
                cap?.wbMode ?? "",
                fmt(cap?.wbTempK, "%.0f"),
                run.lighting,
                String(format: "%.0f", run.baseISO),
                String(format: "%.6f", run.baseSeconds)
            ]
            for st in run.steps {
                guard !st.skipped, let s = st.stats, let b = base else {
                    let row = head + ["\(st.stepEV)", String(format: "%.6f", st.requestedSeconds),
                                      "", "", "-", "", "", "", "", "skipped"]
                    lines.append(row.joined(separator: ","))
                    continue
                }
                for i in 0..<ChartConfig.count {
                    let raw = (s.linY[i] > 1e-9 && b.linY[i] > 1e-9) ? log2(s.linY[i] / b.linY[i]) : 0
                    let valid = LadderMath.boxMeasured(st, base: b, box: i) != nil
                    let row = head + [
                        "\(st.stepEV)",
                        String(format: "%.6f", st.requestedSeconds),
                        String(format: "%.6f", st.actualSeconds),
                        String(format: "%.0f", st.iso),
                        "pos\(i + 1)",
                        String(format: "%.6f", s.linY[i]),
                        String(format: "%.3f", raw),
                        "\(st.stepEV)",
                        String(format: "%.3f", raw - Double(st.stepEV)),
                        String(format: "%.4f", s.clipped[i]),
                        valid ? "yes" : "no"
                    ]
                    lines.append(row.joined(separator: ","))
                }
            }
        }

        let text = "\u{FEFF}" + lines.joined(separator: "\n")
        do {
            try text.write(to: ladderCSVURL, atomically: true, encoding: .utf8)
            ladderExportURL = ladderCSVURL
        } catch {
            message = NSLocalizedString("msg.exportFailed", comment: "")
        }
    }
}
