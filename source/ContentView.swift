import SwiftUI
import AVFoundation

// MARK: - 采样框布局（预览和采样共用同一个公式）

enum BoxLayout {
    /// size 是预览区域的大小，pitch 是相邻两个框中心距离占屏幕宽度的比例
    static func rects(in size: CGSize, pitch: CGFloat) -> [CGRect] {
        let n = ChartConfig.count
        let step = size.width * pitch
        let side = step * 0.45
        let startX = size.width / 2 - step * CGFloat(n - 1) / 2
        let centerY = size.height * 0.35
        return (0..<n).map { i in
            CGRect(x: startX + step * CGFloat(i) - side / 2,
                   y: centerY - side / 2,
                   width: side,
                   height: side)
        }
    }
}

// MARK: - 相机预览

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    var pitch: CGFloat = 0.15
    var onROIs: (([CGRect]) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        updateROIs()
    }

    /// 把屏幕上的方框换算成视频帧里的归一化区域
    func updateROIs() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let rects = BoxLayout.rects(in: bounds.size, pitch: pitch)
        let rois = rects.map { previewLayer.metadataOutputRectConverted(fromLayerRect: $0) }
        onROIs?(rois)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let pitch: CGFloat
    let isRunning: Bool
    let model: CameraModel

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.pitch = pitch
        uiView.onROIs = { rois in model.setROIs(rois) }
        uiView.updateROIs()
        // 相机刚启动时连接还没建立，稍后再算一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { uiView.updateROIs() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { uiView.updateROIs() }
    }
}

// MARK: - 主界面

struct ContentView: View {
    @StateObject private var model = CameraModel()
    @State private var pitch: CGFloat = 0.15
    @State private var lighting = ""
    @State private var mode = 0                     // 0 = 灰阶卡，1 = 曝光阶梯
    @State private var confirmClear = false
    @State private var confirmClearLadders = false
    @AppStorage("saveToPhotos") private var saveToPhotos = true

    var body: some View {
        ZStack {
            CameraPreview(session: model.session,
                          pitch: pitch,
                          isRunning: model.isRunning,
                          model: model)
                .ignoresSafeArea()

            // 6 个采样框
            GeometryReader { geo in
                let rects = BoxLayout.rects(in: geo.size, pitch: pitch)
                ForEach(0..<rects.count, id: \.self) { i in
                    let r = rects[i]
                    Rectangle()
                        .stroke(model.live.clipped[i] > 0.02 ? Color.red : Color.green, lineWidth: 2)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                    if mode == 0 {
                        Text(ChartConfig.labels[i])
                            .font(.caption2.bold())
                            .foregroundColor(.white)
                            .shadow(radius: 2)
                            .position(x: r.midX, y: r.minY - 10)
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 6) {
                Text(model.exposureText)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(6)
                    .background(Color.black.opacity(0.6))
                    .foregroundColor(.white)
                    .cornerRadius(8)
                if !model.infoText.isEmpty {
                    Text(model.infoText)
                        .font(.system(.caption2, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .padding(5)
                        .background(Color.black.opacity(0.6))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }
                if !model.message.isEmpty {
                    Text(model.message)
                        .font(.footnote)
                        .padding(6)
                        .background(Color.red.opacity(0.8))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }
                Spacer()
                panel
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: 下方面板

    private var panel: some View {
        VStack(spacing: 8) {
            Picker("", selection: $mode) {
                Text("mode.chart").tag(0)
                Text("mode.ladder").tag(1)
            }
            .pickerStyle(.segmented)
            .environment(\.colorScheme, .dark)

            if mode == 0 {
                chartSection
            } else {
                ladderSection
            }

            TextField("field.lighting", text: $lighting)
                .textFieldStyle(.roundedBorder)
                .foregroundColor(.black)

            HStack {
                Text("label.pitch").font(.caption)
                Slider(value: $pitch, in: 0.08...0.20)
            }

            Toggle("toggle.lockWB", isOn: Binding(get: { model.wbLocked },
                                                  set: { model.setWhiteBalanceLocked($0) }))
                .font(.caption)
        }
        .padding(12)
        .background(Color.black.opacity(0.65))
        .foregroundColor(.white)
        .cornerRadius(14)
        .padding(10)
        .confirmationDialog("confirm.clear.title", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("confirm.clear.yes", role: .destructive) { model.clearRecords() }
            Button("btn.cancel", role: .cancel) { }
        }
        .confirmationDialog("confirm.clearLadders.title", isPresented: $confirmClearLadders, titleVisibility: .visible) {
            Button("confirm.clear.yes", role: .destructive) { model.clearLadders() }
            Button("btn.cancel", role: .cancel) { }
        }
    }

    // MARK: 灰阶卡模式

    private var chartSection: some View {
        let trueEV = ChartConfig.trueDeltaEV
        let measured = deltaEV(from: model.live.linY)
        // 只用绿色通道算一遍，和三通道的结果比较，看白平衡有没有影响
        let linG = model.live.encG.map { FrameAnalyzer.decode($0) }
        let measuredG = deltaEV(from: linG)
        let wbEffect = zip(measured, measuredG).map { abs($0 - $1) }.max() ?? 0

        return VStack(spacing: 8) {
            HStack {
                Text("col.patch").frame(width: 44, alignment: .leading)
                Text("").frame(width: 24)
                Text("col.true").frame(maxWidth: .infinity)
                Text("col.measured").frame(maxWidth: .infinity)
                Text("col.error").frame(maxWidth: .infinity)
            }
            .font(.caption.bold())

            ForEach(0..<ChartConfig.count, id: \.self) { i in
                let err = measured[i] - trueEV[i]
                HStack {
                    Text(ChartConfig.labels[i])
                        .frame(width: 44, alignment: .leading)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(red: model.live.encR[i],
                                    green: model.live.encG[i],
                                    blue: model.live.encB[i]))
                        .frame(width: 24, height: 14)
                    Text(String(format: "%+.2f", trueEV[i]))
                        .frame(maxWidth: .infinity)
                    Text(String(format: "%+.2f", measured[i]))
                        .frame(maxWidth: .infinity)
                    Text(String(format: "%+.2f", err))
                        .frame(maxWidth: .infinity)
                        .foregroundColor(abs(err) <= 0.2 ? Color.green : Color.orange)
                }
                .font(.system(.footnote, design: .monospaced))
            }

            Text(String(format: NSLocalizedString("label.wbEffect", comment: ""), wbEffect))
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("toggle.saveToPhotos", isOn: $saveToPhotos)
                .font(.caption)

            HStack(spacing: 12) {
                Button(model.isRecording ? LocalizedStringKey("btn.recording") : LocalizedStringKey("btn.record")) {
                    model.record(lighting: lighting, saveToPhotos: saveToPhotos)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRecording || model.ladderRunning || !model.isRunning)

                Text("label.recorded \(model.records.count)")
                    .font(.caption)

                Spacer()

                if let url = model.exportURL {
                    ShareLink("btn.export", item: url)
                }

                Button("btn.clear") { confirmClear = true }
                    .disabled(model.records.isEmpty)
            }
        }
    }

    // MARK: 曝光阶梯模式

    private var ladderSection: some View {
        VStack(spacing: 8) {
            Text("ladder.hint")
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let run = model.ladders.last {
                ladderResult(run)
            }

            HStack(spacing: 12) {
                Button(model.ladderRunning ? LocalizedStringKey("btn.ladderRunning") : LocalizedStringKey("btn.ladder")) {
                    model.startLadder(lighting: lighting)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.ladderRunning || model.isRecording || !model.isRunning)

                if model.ladderRunning {
                    Text(model.ladderProgress).font(.caption)
                } else {
                    Text("label.ladders \(model.ladders.count)").font(.caption)
                }

                Spacer()

                if let url = model.ladderExportURL {
                    ShareLink("btn.exportLadder", item: url)
                }

                Button("btn.clear") { confirmClearLadders = true }
                    .disabled(model.ladders.isEmpty)
            }
        }
    }

    private func statusText(_ s: LadderStatus) -> String {
        switch s {
        case .ok: return ""
        case .clipped: return NSLocalizedString("ladder.status.clipped", comment: "")
        case .dark: return NSLocalizedString("ladder.status.dark", comment: "")
        case .skipped: return NSLocalizedString("ladder.status.skipped", comment: "")
        }
    }

    @ViewBuilder
    private func ladderResult(_ run: LadderRun) -> some View {
        let rows = LadderMath.rows(run)
        let errs: [Double] = rows.compactMap { r in
            guard let m = r.measured else { return nil }
            return abs(m - Double(r.stepEV))
        }
        VStack(spacing: 3) {
            HStack {
                Text("ladder.col.step").frame(width: 46, alignment: .leading)
                Text("ladder.col.shutter").frame(maxWidth: .infinity)
                Text("col.measured").frame(maxWidth: .infinity)
                Text("col.error").frame(maxWidth: .infinity)
            }
            .font(.caption.bold())

            ForEach(rows) { r in
                HStack {
                    Text(String(format: "%+d", r.stepEV)).frame(width: 46, alignment: .leading)
                    Text(shutterText(r.seconds)).frame(maxWidth: .infinity)
                    if let m = r.measured {
                        let e = m - Double(r.stepEV)
                        Text(String(format: "%+.2f", m)).frame(maxWidth: .infinity)
                        Text(String(format: "%+.2f", e))
                            .frame(maxWidth: .infinity)
                            .foregroundColor(abs(e) <= 0.1 ? Color.green : Color.orange)
                    } else {
                        Text(statusText(r.status))
                            .frame(maxWidth: .infinity)
                            .foregroundColor(.gray)
                        Text("").frame(maxWidth: .infinity)
                    }
                }
                .font(.system(.footnote, design: .monospaced))
            }

            if let u = LadderMath.uniformity(run) {
                Text(String(format: NSLocalizedString("ladder.uniformity", comment: ""), u))
                    .font(.caption2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let m = errs.max() {
                Text(String(format: NSLocalizedString("ladder.maxerr", comment: ""), m))
                    .font(.caption2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
