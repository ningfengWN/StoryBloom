import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import CoreVideo
import AudioToolbox

struct Scene: Identifiable, Codable, Sendable {
    var id = UUID()
    var image: Data
    var name: String
    var english = ""
    var chinese = ""
    var duration: Double = 5
    var motion: Motion = .zoomIn
    var sparkle = false
}
enum Motion: String, Codable, CaseIterable, Identifiable, Sendable {
    case still = "静止", zoomIn = "缓慢推进", zoomOut = "缓慢拉远", pan = "横向移动"
    var id: String { rawValue }
}
struct Project: Codable { var scenes: [Scene]; var voice: String; var speech: Bool }

final class StoryBloomAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.canBecomeKey && $0.isVisible })?.makeKeyAndOrderFront(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct StoryBloom: App {
    @NSApplicationDelegateAdaptor(StoryBloomAppDelegate.self) private var appDelegate
    var body: some SwiftUI.Scene {
        WindowGroup("StoryBloom 绘本动画工坊") {
            Studio().frame(minWidth: 1000, minHeight: 680)
        }.windowStyle(.titleBar)
    }
}

struct Studio: View {
    @State private var scenes: [Scene] = []
    @State private var selection: UUID?
    @State private var voice = "Samantha"
    @State private var speech = true
    @State private var status = "导入分镜图片，开始创作"
    @State private var exporting = false
    @State private var playing = false
    @State private var progress = 0.0
    @State private var start = Date()
    @State private var previewPlayer: AVPlayer?
    @State private var synthesizer = AVSpeechSynthesizer()
    var index: Int? { scenes.firstIndex { $0.id == selection } }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "book.closed.fill").foregroundStyle(.pink).font(.title)
                VStack(alignment: .leading) { Text("StoryBloom 绘本动画工坊").font(.title2.bold()); Text("儿童英语 · 动态绘本 · 本地制作").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("导入图片", action: addImages).disabled(exporting)
                Button("打开项目", action: openProject).disabled(exporting)
                Button("保存项目", action: saveProject).disabled(scenes.isEmpty || exporting)
                Button("导出 MP4", action: export).buttonStyle(.borderedProminent).tint(.pink).disabled(scenes.isEmpty || exporting)
            }.padding(18)
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("分镜 · \(scenes.count) 个").font(.headline).padding(.horizontal, 12)
                    List(selection: $selection) {
                        ForEach(scenes) { scene in
                            HStack { if let im = NSImage(data: scene.image) { Image(nsImage: im).resizable().scaledToFill().frame(width: 48,height: 65).clipped().cornerRadius(5) }; VStack(alignment: .leading) { Text(scene.name).lineLimit(1); Text("\(scene.duration, specifier: "%.1f") 秒 · \(scene.motion.rawValue)").font(.caption).foregroundStyle(.secondary) } }.tag(scene.id)
                        }
                    }
                    HStack { Button { move(-1) } label: { Image(systemName: "arrow.up") }; Button { move(1) } label: { Image(systemName: "arrow.down") }; Spacer(); Button(role: .destructive) { remove() } label: { Image(systemName: "trash") } }.padding(.horizontal, 12).disabled(index == nil || exporting)
                    Text("总时长 \(scenes.reduce(0) { $0 + $1.duration }, specifier: "%.1f") 秒").font(.caption).padding(12)
                }.frame(minWidth: 210, idealWidth: 245, maxWidth: 320).padding(.vertical, 14)
                VStack(spacing: 12) {
                    Text("分镜预览 · 9:16").font(.headline)
                    if let i = index, let image = NSImage(data: scenes[i].image) {
                        let scene = scenes[i]
                        TimelineView(.animation(paused: !playing)) { ctx in
                            let p = playing ? min(1, max(0, ctx.date.timeIntervalSince(start) / scene.duration)) : 0
                            GeometryReader { geo in
                                let w = geo.size.width, h = geo.size.height
                                ZStack(alignment: .bottom) {
                                    Color.black
                                    Image(nsImage: image).resizable().scaledToFill().frame(width: w, height: h).scaleEffect(scene.motion == .zoomIn ? 1 + 0.08*p : scene.motion == .zoomOut ? 1.08 - 0.08*p : scene.motion == .pan ? 1.12 : 1).offset(x: scene.motion == .pan ? (p-0.5)*w*0.09 : 0).clipped()
                                    if scene.sparkle { Text("✦     ✧     ✦").font(.title).foregroundStyle(.yellow).opacity(0.45 + 0.45*sin(p*18)*sin(p*18)).frame(maxHeight: .infinity, alignment: .top).padding(.top, 24) }
                                    if !scene.english.isEmpty || !scene.chinese.isEmpty { VStack(spacing: 5) { Text(scene.english).font(.system(size: w*0.052, weight: .semibold)); Text(scene.chinese).font(.system(size: w*0.042)) }.multilineTextAlignment(.center).foregroundStyle(.white).padding(10).frame(maxWidth: .infinity).background(.black.opacity(0.65)).padding(.bottom, h*0.06).padding(.horizontal, 10) }
                                }.clipped().cornerRadius(10)
                            }.aspectRatio(9/16.0, contentMode: .fit)
                        }
                        HStack { Button(playing ? "重新预览" : "预览动态") { start = Date(); playing = true }; Button("停止") { playing = false; synthesizer.stopSpeaking(at: .immediate) }; Button("试听英语") { let u = AVSpeechUtterance(string: scene.english); u.voice = AVSpeechSynthesisVoice(language: "en-US"); u.rate = 0.42; synthesizer.stopSpeaking(at: .immediate); synthesizer.speak(u) }.disabled(scene.english.isEmpty) }
                    } else { Spacer(); Image(systemName: "photo.on.rectangle.angled").font(.system(size: 64)).foregroundStyle(.pink.opacity(0.6)); Text("导入第一张绘本图片").foregroundStyle(.secondary); Spacer() }
                }.padding(20).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("分镜设置").font(.headline)
                        if let i = index {
                            TextField("分镜名称", text: $scenes[i].name)
                            Text("英文台词").font(.subheadline.bold()); TextEditor(text: $scenes[i].english).font(.body).frame(height: 90).border(Color.secondary.opacity(0.25))
                            Text("中文字幕").font(.subheadline.bold()); TextEditor(text: $scenes[i].chinese).frame(height: 75).border(Color.secondary.opacity(0.25))
                            Text("时长：\(scenes[i].duration, specifier: "%.1f") 秒"); Slider(value: $scenes[i].duration, in: 2...20, step: 0.5)
                            Picker("镜头效果", selection: $scenes[i].motion) { ForEach(Motion.allCases) { Text($0.rawValue).tag($0) } }
                            Toggle("星光闪烁", isOn: $scenes[i].sparkle)
                        }
                        Divider(); Text("全局导出").font(.headline)
                        Toggle("自动英文配音", isOn: $speech)
                        TextField("系统语音名称", text: $voice).disabled(!speech)
                        Text("1080 × 1920 · 30 FPS · H.264 MP4").font(.caption).foregroundStyle(.secondary)
                        Text("配音使用 macOS 系统语音。若台词超过分镜时长，导出会自动延长该分镜。").font(.caption).foregroundStyle(.secondary)
                    }.padding(20).disabled(exporting)
                }.frame(minWidth: 270, idealWidth: 300, maxWidth: 360)
            }
            Divider(); HStack { if exporting { ProgressView(value: progress).frame(width: 180) }; Text(status).font(.caption); Spacer() }.padding(12)
        }.onChange(of: selection) { _ in playing = false }
    }
    func addImages() { let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = true; if p.runModal() == .OK { for url in p.urls { if let d = try? Data(contentsOf: url), NSImage(data: d) != nil { scenes.append(Scene(image: d, name: url.deletingPathExtension().lastPathComponent)) } }; selection = scenes.last?.id; status = "已导入 \(scenes.count) 个分镜" } }
    func move(_ delta: Int) { guard let i = index, scenes.indices.contains(i+delta) else { return }; scenes.swapAt(i,i+delta) }
    func remove() { guard let i = index else { return }; scenes.remove(at: i); selection = scenes.first?.id }
    func saveProject() { let p = NSSavePanel(); p.nameFieldStringValue = "绘本.storybloom"; if p.runModal() == .OK, let url = p.url { do { try JSONEncoder().encode(Project(scenes: scenes, voice: voice, speech: speech)).write(to: url, options: .atomic); status = "项目已保存" } catch { status = error.localizedDescription } } }
    func openProject() { let p = NSOpenPanel(); if p.runModal() == .OK, let url = p.url { do { let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: url)); scenes = project.scenes; voice = project.voice; speech = project.speech; selection = scenes.first?.id; status = "项目已打开" } catch { status = error.localizedDescription } } }
    func export() { let p = NSSavePanel(); p.allowedContentTypes = [.mpeg4Movie]; p.nameFieldStringValue = "StoryBloom.mp4"; guard p.runModal() == .OK, let url = p.url else { return }; let copy = scenes, v = voice, s = speech; exporting = true; progress = 0; status = "正在本地渲染…"; Task.detached { do { try await Renderer.run(copy, voice: v, speech: s, output: url) { value in DispatchQueue.main.async { progress = value } }; await MainActor.run { exporting = false; progress = 1; status = "导出完成：\(url.path)"; NSWorkspace.shared.activateFileViewerSelecting([url]) } } catch { await MainActor.run { exporting = false; status = "导出失败：\(Renderer.diagnostic(error))"; print(status) } } } }
}

struct RenderError: LocalizedError { let message: String; var errorDescription: String? { message } }
enum Renderer {
    static let width = 1080, height = 1920, fps: Int32 = 30
    static func run(_ scenes: [Scene], voice: String, speech: Bool, output: URL, progress: @escaping (Double)->Void) async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        var lengths = [Int](), audio = [URL?]()
        for (i, scene) in scenes.enumerated() {
            var duration = scene.duration; var file: URL? = nil
            if speech && !scene.english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let u = dir.appendingPathComponent("speech-\(i).aiff")
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", voice, "-r", "145", "-o", u.path, "--", scene.english]; try p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw RenderError(message: "系统配音失败，请检查语音名称：\(voice)") }
                let asset = AVURLAsset(url: u); let d = try await asset.load(.duration).seconds
                if d.isFinite { duration = max(duration, d + 0.6) }; file = u
            }
            lengths.append(max(1, Int(ceil(duration * Double(fps))))); audio.append(file)
        }
        let temp = dir.appendingPathComponent("silent.mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000]])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height, kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true])
        guard writer.canAdd(input) else { throw RenderError(message: "无法初始化视频编码器") }; writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RenderError(message: "编码启动失败") }; writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw RenderError(message: "无法创建画面缓冲区") }
        let total = lengths.reduce(0,+); var frame = 0
        for (i, scene) in scenes.enumerated() {
            guard let im = NSImage(data: scene.image), let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw RenderError(message: "图片无法读取：\(scene.name)") }
            for n in 0..<lengths[i] {
                while !input.isReadyForMoreMediaData { if writer.status == .failed || writer.status == .cancelled { throw writer.error ?? RenderError(message: "编码中断") }; try await Task.sleep(nanoseconds: 5_000_000) }
                try autoreleasepool {
                    var pixel: CVPixelBuffer?; guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else { throw RenderError(message: "内存不足") }
                    CVPixelBufferLockBaseAddress(pixel, []); defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
                    guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw RenderError(message: "渲染初始化失败") }
                    let w = CGFloat(width), h = CGFloat(height), p = CGFloat(n)/CGFloat(max(1,lengths[i]-1))
                    c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: 0,y: 0,width:w,height:h)); c.interpolationQuality = .high
                    let zoom: CGFloat = scene.motion == .zoomIn ? 1+0.08*p : scene.motion == .zoomOut ? 1.08-0.08*p : scene.motion == .pan ? 1.12 : 1
                    let scale = max(w/CGFloat(cg.width),h/CGFloat(cg.height))*zoom
                    let iw = CGFloat(cg.width)*scale, ih = CGFloat(cg.height)*scale
                    let x = (w-iw)/2 + (scene.motion == .pan ? (p-0.5)*w*0.09 : 0)
                    c.draw(cg, in: CGRect(x:x,y:(h-ih)/2,width:iw,height:ih))
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                    if scene.sparkle {
                        let opacity = 0.45 + 0.45*pow(sin(p*18),2)
                        let attrs: [NSAttributedString.Key: Any] = [.font:NSFont.systemFont(ofSize: 78), .foregroundColor:NSColor.systemYellow.withAlphaComponent(opacity)]
                        ("✦     ✧     ✦" as NSString).draw(at: CGPoint(x: w*0.2,y:h*0.85), withAttributes: attrs)
                    }
                    if !scene.english.isEmpty || !scene.chinese.isEmpty {
                        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineBreakMode = .byWordWrapping
                        let text = NSMutableAttributedString(string: scene.english, attributes: [.font:NSFont.systemFont(ofSize: 56,weight:.semibold),.foregroundColor:NSColor.white,.paragraphStyle:para])
                        if !scene.chinese.isEmpty { text.append(NSAttributedString(string: (scene.english.isEmpty ? "" : "\n") + scene.chinese, attributes: [.font:NSFont.systemFont(ofSize: 44),.foregroundColor:NSColor.white,.paragraphStyle:para])) }
                        let boxWidth = w-100; let bounds = text.boundingRect(with: CGSize(width:boxWidth-50,height:h*0.45),options:[.usesLineFragmentOrigin,.usesFontLeading]); let bh = min(h*0.45,ceil(bounds.height)+48)
                        c.setFillColor(CGColor(gray:0,alpha:0.68)); c.fill(CGRect(x:50,y:h*0.06,width:boxWidth,height:bh)); text.draw(with:CGRect(x:75,y:h*0.06+24,width:boxWidth-50,height:bh-48),options:[.usesLineFragmentOrigin,.usesFontLeading])
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    guard adaptor.append(pixel, withPresentationTime: CMTime(value:Int64(frame),timescale:fps)) else { throw writer.error ?? RenderError(message: "写入视频帧失败") }
                }
                frame += 1; if frame % 15 == 0 { progress(0.85*Double(frame)/Double(total)) }
            }
        }
        writer.endSession(atSourceTime: CMTime(value:Int64(total),timescale:fps)); input.markAsFinished(); await writer.finishWriting(); guard writer.status == .completed else { throw writer.error ?? RenderError(message: "视频编码失败") }
        let final: URL
        if audio.allSatisfy({ $0 == nil }) {
            final = temp
        } else {
            final = dir.appendingPathComponent("final.mp4")
            progress(0.9)
            try await mux(video: temp, audio: audio, lengths: lengths, output: final)
        }
        do {
            if fm.fileExists(atPath: output.path) {
                _ = try fm.replaceItemAt(output, withItemAt: final)
            } else {
                try fm.copyItem(at: final, to: output)
            }
        } catch {
            throw RenderError(message: "保存视频失败：\(diagnostic(error))")
        }
        progress(1)
    }

    static func diagnostic(_ error: Error) -> String {
        let e = error as NSError
        var result = "\(e.domain) (\(e.code)): \(e.localizedDescription)"
        if let reason = e.localizedFailureReason { result += " / \(reason)" }
        if let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError {
            result += " / underlying: \(underlying.domain) (\(underlying.code)): \(underlying.localizedDescription)"
        }
        return result
    }

    // Preserve the already encoded H.264 stream; encode narration explicitly as AAC.
    static func mux(video: URL, audio: [URL?], lengths: [Int], output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        guard let vt = try await videoAsset.loadTracks(withMediaType: .video).first,
              let format = try await vt.load(.formatDescriptions).first else {
            throw RenderError(message: "合成阶段：找不到 H.264 视频轨道")
        }
        let composition = AVMutableComposition()
        guard let at = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RenderError(message: "合成阶段：无法创建配音轨道")
        }
        var offset = 0
        var inserted = false
        for (i, url) in audio.enumerated() {
            if let url {
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                    throw RenderError(message: "第 \(i+1) 个分镜没有有效配音轨道")
                }
                let range = try await track.load(.timeRange)
                let limit = CMTime(value: Int64(lengths[i]), timescale: fps)
                let duration = CMTimeMinimum(range.duration, limit)
                guard duration.isNumeric, CMTimeCompare(duration, .zero) > 0 else {
                    throw RenderError(message: "第 \(i+1) 个分镜配音时长无效")
                }
                try at.insertTimeRange(CMTimeRange(start: range.start, duration: duration), of: track, at: CMTime(value: Int64(offset), timescale: fps))
                inserted = true
            }
            offset += lengths[i]
        }
        guard inserted else { throw RenderError(message: "没有可合成的配音") }
        let vr = try AVAssetReader(asset: videoAsset)
        let vo = AVAssetReaderTrackOutput(track: vt, outputSettings: nil)
        vo.alwaysCopiesSampleData = false
        guard vr.canAdd(vo) else { throw RenderError(message: "无法读取视频轨道") }
        vr.add(vo)
        let ar = try AVAssetReader(asset: composition)
        let ao = AVAssetReaderAudioMixOutput(audioTracks: [at], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard ar.canAdd(ao) else { throw RenderError(message: "无法读取配音轨道") }
        ar.add(ao)
        let w = try AVAssetWriter(outputURL: output, fileType: .mp4)
        w.shouldOptimizeForNetworkUse = true
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000
        ])
        guard w.canAdd(vi), w.canAdd(ai) else { throw RenderError(message: "无法建立 MP4 音视频输出轨道") }
        w.add(vi); w.add(ai)
        guard vr.startReading() else { throw RenderError(message: "视频读取启动失败：\(vr.error.map { diagnostic($0) } ?? "unknown")") }
        guard ar.startReading() else { vr.cancelReading(); throw RenderError(message: "音频读取启动失败：\(ar.error.map { diagnostic($0) } ?? "unknown")") }
        guard w.startWriting() else { vr.cancelReading(); ar.cancelReading(); throw RenderError(message: "MP4 合成启动失败：\(w.error.map { diagnostic($0) } ?? "unknown")") }
        w.startSession(atSourceTime: .zero)
        var vd = false, ad = false
        var lastProgress = Date()
        defer {
            if vr.status == .reading { vr.cancelReading() }
            if ar.status == .reading { ar.cancelReading() }
            if w.status == .writing { w.cancelWriting() }
        }
        while !vd || !ad {
            if w.status == .failed || w.status == .cancelled {
                throw RenderError(message: "MP4 写入失败：\(w.error.map { diagnostic($0) } ?? "unknown")")
            }
            var advanced = false
            if !vd && vi.isReadyForMoreMediaData {
                if let sample = vo.copyNextSampleBuffer() {
                    guard vi.append(sample) else { throw RenderError(message: "视频封装失败：\(w.error.map { diagnostic($0) } ?? "unknown")") }
                } else {
                    guard vr.status != .failed && vr.status != .cancelled else { throw RenderError(message: "视频读取失败：\(vr.error.map { diagnostic($0) } ?? "unknown")") }
                    vi.markAsFinished(); vd = true
                }
                advanced = true
            }
            if !ad && ai.isReadyForMoreMediaData {
                if let sample = ao.copyNextSampleBuffer() {
                    guard ai.append(sample) else { throw RenderError(message: "AAC 编码失败：\(w.error.map { diagnostic($0) } ?? "unknown")") }
                } else {
                    guard ar.status != .failed && ar.status != .cancelled else { throw RenderError(message: "配音读取失败：\(ar.error.map { diagnostic($0) } ?? "unknown")") }
                    ai.markAsFinished(); ad = true
                }
                advanced = true
            }
            if advanced { lastProgress = Date() }
            else {
                if Date().timeIntervalSince(lastProgress) > 60 { throw RenderError(message: "音视频合成超过 60 秒没有进展") }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        await w.finishWriting()
        guard w.status == .completed else {
            throw RenderError(message: "MP4 封装完成失败：\(w.error.map { diagnostic($0) } ?? "unknown")")
        }
    }
}
