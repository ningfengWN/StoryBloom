import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import CoreVideo
import AudioToolbox
import AVKit
import Vision
import CoreImage
import ImageIO
import Security
import CryptoKit

struct Scene: Identifiable, Codable, Sendable {
    var id = UUID()
    var image: Data
    var name: String
    var english = ""
    var chinese = ""
    var duration: Double = 5
    var motion: Motion = .zoomIn
    var sparkle = false
    var voiceOverride: String? = nil
    var fade: Bool? = nil
    var effect: String? = nil
    var sway: Bool? = nil
    var animation: LocalAnimation? = nil
    var videoData: Data? = nil
    var videoDuration: Double? = nil
    var engineName: String? = nil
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
    @State private var renderTask: Task<Void, Never>?
    @State private var previewURL: URL?
    @State private var showPreview = false
    @State private var showAnimation = false
    @State private var showRIFE = false
    @State private var showProduction = false
    @State private var productionID = UUID()
    @State private var showRecovery = false
    @State private var draftList:[BloomDraftSummary] = []
    @State private var editorReady = false
    @State private var editorSaveTask:Task<Void,Never>?
    @State private var editorSaveState = ""
    @State private var page: BloomPage = .create
    @State private var quickMode = true
    @AppStorage("storybloom.recentProjects") private var recentProjects = "[]"
    @State private var synthesizer = AVSpeechSynthesizer()
    var index: Int? { scenes.firstIndex { $0.id == selection } }
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                switch page {
                case .works: worksPane
                case .create: creationPane
                case .assets: BloomAssetsPane()
                case .settings: BloomSettingsPane()
                case .editor: editorPane
                }
                Divider()
                HStack {
                    if exporting {
                        ProgressView(value: progress).frame(width: 150)
                        Button("取消") { renderTask?.cancel(); status = "正在取消…" }
                    }
                    Text(status).font(.caption).textSelection(.enabled)
                    Spacer()
                    Text(editorSaveState).font(.caption).foregroundStyle(.secondary)
                }.padding(10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { restoreEditor(); refreshDrafts() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in persistEditor() }
        .onDisappear { editorSaveTask?.cancel(); persistEditor() }
        .onChange(of: editorFingerprint) { _ in scheduleEditorSave() }
        .onChange(of: page) { _ in refreshDrafts() }
        .onChange(of: selection) { _ in playing = false }
        .sheet(isPresented:$showRecovery,onDismiss:refreshDrafts) {
            BloomRecoveryPane { recovered in
                scenes.append(contentsOf:recovered); selection=recovered.first?.id
                persistEditor(); page = .editor; showRecovery=false
            }
        }
        .sheet(isPresented: $showProduction,onDismiss:refreshDrafts) {
            ProductionWorkbench(draftID:productionID) { generated in
                let existing=Set(scenes.map{$0.id})
                scenes.append(contentsOf: generated.filter{!existing.contains($0.id)})
                selection = generated.first?.id ?? selection
                persistEditor()
                status = "已导入 \(generated.count) 个制作完成的分镜"
                page = .editor
                showProduction = false
            }
        }
        .sheet(isPresented: $showRIFE) {
            RIFEWorkbench(quick: quickMode) { result in
                var shot = Scene(image: result.poster, name: result.name, duration: result.duration, motion: .still)
                shot.videoData = result.video; shot.videoDuration = result.duration
                scenes.append(shot); selection = shot.id
                status = "已加入动画：\(result.name)"
                page = .editor
                showRIFE = false
            }
        }
        .sheet(isPresented: $showAnimation) {
            if let i = index {
                AnimationWorkbench(scene: scenes[i]) { animation, duration in
                    guard let j = scenes.firstIndex(where: { $0.id == animation.sceneID }) else { return }
                    scenes[j].animation = animation; scenes[j].duration = duration
                    scenes[j].motion = .still; scenes[j].sway = false; scenes[j].fade = false
                    showAnimation = false
                }
            }
        }
        .sheet(isPresented: $showPreview, onDismiss: {
            previewPlayer?.pause(); previewPlayer = nil
            if let url = previewURL { try? FileManager.default.removeItem(at: url) }
            previewURL = nil
        }) {
            VStack {
                if let player = previewPlayer { VideoPlayer(player: player).frame(minWidth: 360, minHeight: 540) }
                Button("关闭预览") { showPreview = false }
            }.padding()
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("StoryBloom", systemImage: "book.closed.fill").font(.title2.bold()).foregroundStyle(.pink)
            Text("绘本动画工坊").font(.caption).foregroundStyle(.secondary)
            Divider()
            ForEach(BloomPage.allCases) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(page == item ? Color.pink.opacity(0.18) : Color.clear)
                        .cornerRadius(8)
                }.buttonStyle(.plain).disabled(exporting)
            }
            Spacer()
            Text("本地动画 · AI 绘本").font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(width: 175)
    }
    private var creationPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("开始创作").font(.largeTitle.bold())
            Text("选择一种创作方式，技术参数在设置中统一管理。").foregroundStyle(.secondary)
            BloomLaunchCard(title: "制作一段动画", subtitle: "描述动作 → 自动生成关键帧 → 插帧成片", icon: "sparkles") {
                quickMode = true; showRIFE = true
            }
            BloomLaunchCard(title: "制作完整绘本", subtitle: "输入故事 → 确认双语分镜 → 批量制作 → 导出", icon: "book.open") {
                productionID=UUID(); showProduction = true
            }
            DisclosureGroup("其他创作方式") {
                Button("导入已有关键帧 / 宫格") { quickMode = false; showRIFE = true }
                Button("导入静态绘本图片") { addImages(); if !scenes.isEmpty { page = .editor } }
                Button("打开免费示例") { loadDemo(); if !scenes.isEmpty { page = .editor } }
            }
            Spacer()
        }.padding(32).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var worksPane: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("我的作品").font(.largeTitle.bold()); Spacer()
                Button("打开项目", action: openProject)
                Button("开始创作") { page = .create }.buttonStyle(.borderedProminent)
            }
            if !scenes.isEmpty {
                BloomLaunchCard(title: "当前作品", subtitle: "\(scenes.count) 个分镜 · 继续编辑", icon: "film") { page = .editor }
                Button("保存当前作品", action: saveProject)
            }
            draftsPane
            Text("最近保存或打开的项目").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(recentPaths, id: \.self) { path in
                        Button {
                            loadProjectURL(URL(fileURLWithPath: path))
                        } label: {
                            Label(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, systemImage: "doc.richtext")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.bordered)
                    }
                    if recentPaths.isEmpty { Text("暂无历史项目").foregroundStyle(.secondary) }
                }
            }
            Spacer()
        }.padding(28)
    }
    private var draftsPane:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("自动保存的故事").font(.headline)
                Spacer()
                Button("恢复旧动画缓存") { showRecovery=true }
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(draftList) { draft in
                        HStack {
                            VStack(alignment:.leading) {
                                Text(draft.title).font(.headline).lineLimit(1)
                                Text("\(draft.completed)/\(draft.total) 幕 · \(draft.updated.formatted(date:.abbreviated,time:.shortened))").font(.caption)
                                if draft.total>0 { ProgressView(value:Double(draft.completed),total:Double(draft.total)) }
                            }
                            Spacer()
                            Button("继续制作") { productionID=draft.id; showProduction=true }
                            if let path=draft.moviePath {
                                Button("播放成片") { NSWorkspace.shared.open(URL(fileURLWithPath:path)) }.disabled(!FileManager.default.fileExists(atPath:path))
                                Button("文件位置") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) }.disabled(!FileManager.default.fileExists(atPath:path))
                            }
                        }.padding(10).background(Color.secondary.opacity(0.07)).cornerRadius(8)
                    }
                    if draftList.isEmpty { Text("暂无自动保存的故事").foregroundStyle(.secondary) }
                }
            }.frame(maxHeight:220)
        }
    }
    private func refreshDrafts() { draftList=BloomDraftStore.list() }
    private var editorFingerprint: String {
        let data=(try? JSONEncoder().encode(Project(scenes:scenes,voice:voice,speech:speech))) ?? Data()
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    private func restoreEditor() {
        guard !editorReady else { return }
        if let project=try? BloomDraftStore.readEditor() { scenes=project.scenes; voice=project.voice; speech=project.speech; selection=scenes.first?.id }
        editorReady=true
    }
    private func scheduleEditorSave() {
        guard editorReady else { return }
        editorSaveTask?.cancel()
        editorSaveTask=Task {
            do { try await Task.sleep(nanoseconds:750_000_000); persistEditor() } catch {}
        }
    }
    private func persistEditor() {
        guard editorReady else { return }
        do { try BloomDraftStore.writeEditor(Project(scenes:scenes,voice:voice,speech:speech)); editorSaveState="编辑器已自动保存" }
        catch { editorSaveState="编辑器自动保存失败：\(error.localizedDescription)" }
    }
    private var recentPaths: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(recentProjects.utf8))) ?? []
    }
    private func rememberProject(_ url: URL) {
        let paths = Array(([url.path] + recentPaths.filter { $0 != url.path }).prefix(20))
        if let data = try? JSONEncoder().encode(paths), let value = String(data: data, encoding: .utf8) { recentProjects = value }
    }
    private func loadProjectURL(_ url: URL) {
        if !scenes.isEmpty {
            let alert = NSAlert(); alert.messageText = "打开其他作品？"; alert.informativeText = "请先保存当前作品，未保存的修改将丢失。"
            alert.addButton(withTitle: "打开"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: url))
            scenes = project.scenes; voice = project.voice; speech = project.speech
            selection = scenes.first?.id; rememberProject(url); page = .editor; status = "项目已打开"
        } catch { status = error.localizedDescription }
    }
    private var editorPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("视频编辑").font(.title2.bold()); Spacer()
                Button("添加图片", action: addImages).disabled(exporting)
                Button("添加动画") { quickMode = true; showRIFE = true }.disabled(exporting)
                Button("完整预览", action: fullPreview).disabled(scenes.isEmpty || exporting)
                Button("保存作品", action: saveProject).disabled(scenes.isEmpty || exporting)
                Button("导出 MP4", action: export).buttonStyle(.borderedProminent).disabled(scenes.isEmpty || exporting)
                Menu("高级") { Button("旧版局部动画") { showAnimation = true }.disabled(index == nil || exporting) }
            }.padding(12)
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
                        HStack { Button(playing ? "重新预览" : "预览动态") { start = Date(); playing = true }; Button("动作成片预览", action: previewAnimation).disabled(exporting || (scene.animation == nil && scene.videoData == nil)); Button("停止") { playing = false; synthesizer.stopSpeaking(at: .immediate) }; Button("试听英语") { let u = AVSpeechUtterance(string: scene.english); u.voice = AVSpeechSynthesisVoice(language: "en-US"); u.rate = 0.42; synthesizer.stopSpeaking(at: .immediate); synthesizer.speak(u) }.disabled(scene.english.isEmpty) }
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
                            TextField("角色语音（留空使用全局）", text: Binding(get: { scenes[i].voiceOverride ?? "" }, set: { scenes[i].voiceOverride = $0 }))
                            Picker("动态特效", selection: Binding(get: { scenes[i].effect ?? "" }, set: { scenes[i].effect = $0 })) {
                                Text("无").tag(""); Text("泡泡").tag("bubble"); Text("水滴").tag("water"); Text("爱心").tag("heart")
                            }
                            Toggle("淡入淡出", isOn: Binding(get: { scenes[i].fade ?? false }, set: { scenes[i].fade = $0 }))
                            Toggle("整图轻摆", isOn: Binding(get: { scenes[i].sway ?? false }, set: { scenes[i].sway = $0 }))
                            if let a = scenes[i].animation {
                                Text("本地动作：\(a.action.rawValue)").font(.caption)
                                Button("移除本地动作") { scenes[i].animation = nil }
                            }
                        }
                        Divider(); Text("全局导出").font(.headline)
                        Toggle("自动英文配音", isOn: $speech)
                        TextField("系统语音名称", text: $voice).disabled(!speech)
                        Text("1080 × 1920 · 30 FPS · H.264 MP4").font(.caption).foregroundStyle(.secondary)
                        Text("配音使用 macOS 系统语音。若台词超过分镜时长，导出会自动延长该分镜。").font(.caption).foregroundStyle(.secondary)
                    }.padding(20).disabled(exporting)
                }.frame(minWidth: 270, idealWidth: 300, maxWidth: 360)
            }
            Divider()
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(scenes) { scene in
                        Button { selection = scene.id } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(scene.name).lineLimit(1)
                                Text("\(scene.duration, specifier: "%.1f")s").font(.caption)
                            }.frame(width: max(64, min(300, scene.duration * 22)), alignment: .leading).padding(8)
                             .background(selection == scene.id ? Color.pink.opacity(0.3) : Color.secondary.opacity(0.12)).cornerRadius(5)
                        }.buttonStyle(.plain)
                    }
                }.padding(8)
            }.frame(height: 65).disabled(exporting)
        }
    }
    func addImages() { let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = true; if p.runModal() == .OK { for url in p.urls { if let d = try? Data(contentsOf: url), NSImage(data: d) != nil { scenes.append(Scene(image: d, name: url.deletingPathExtension().lastPathComponent)) } }; selection = scenes.last?.id; status = "已导入 \(scenes.count) 个分镜" } }
    func move(_ delta: Int) { guard let i = index, scenes.indices.contains(i+delta) else { return }; scenes.swapAt(i,i+delta) }
    func remove() { guard let i = index else { return }; scenes.remove(at: i); selection = scenes.first?.id }
    func saveProject() { let p = NSSavePanel(); p.nameFieldStringValue = "绘本.storybloom"; if p.runModal() == .OK, let url = p.url { do { try JSONEncoder().encode(Project(scenes: scenes, voice: voice, speech: speech)).write(to: url, options: .atomic); rememberProject(url); status = "项目已保存" } catch { status = error.localizedDescription } } }
    func openProject() { let p = NSOpenPanel(); if p.runModal() == .OK, let url = p.url { loadProjectURL(url) } }
    func loadDemo() {
        if !scenes.isEmpty {
            let alert = NSAlert(); alert.messageText = "用示例替换当前分镜？"; alert.informativeText = "请先保存需要保留的项目。"; alert.addButton(withTitle: "替换"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let rows = [("起床","Good morning!","早上好！","☀️"),("洗手间","Let's brush our teeth!","我们一起刷牙吧！","🪥"),("挤牙膏","Put toothpaste on the toothbrush.","把牙膏挤到牙刷上。","🪥"),("刷牙","Brush, brush, brush!","刷呀刷呀刷！","🫧"),("漱口","Rinse your mouth.","漱漱口。","💧"),("完成","Look! Clean teeth!","看！牙齿真干净！","✨")]
        scenes = rows.enumerated().compactMap { i, row in
            let image = NSImage(size: NSSize(width: 540, height: 960))
            image.lockFocus()
            NSColor(calibratedHue: CGFloat(i) * 0.11, saturation: 0.16, brightness: 1, alpha: 1).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 540, height: 960)).fill()
            let emoji = row.3 as NSString
            emoji.draw(at: NSPoint(x: 155, y: 420), withAttributes: [.font: NSFont.systemFont(ofSize: 210)])
            image.unlockFocus()
            guard let data = image.tiffRepresentation else { return nil }
            var scene = Scene(image: data, name: row.0, english: row.1, chinese: row.2, duration: 5)
            scene.motion = i % 2 == 0 ? .zoomIn : .pan
            scene.fade = true; scene.sparkle = i == 5
            scene.effect = i == 3 ? "bubble" : i == 4 ? "water" : nil
            return scene
        }
        selection = scenes.first?.id; status = "已载入六幕示例（示意图）"
    }
    func previewAnimation() {
        guard let i = index else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        render(to: url, preview: true, only: [scenes[i]], silent: true)
    }
    func fullPreview() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        render(to: url, preview: true)
    }
    func export() {
        let p = NSSavePanel(); p.allowedContentTypes = [.mpeg4Movie]; p.nameFieldStringValue = "StoryBloom.mp4"
        guard p.runModal() == .OK, let url = p.url else { return }
        render(to: url, preview: false)
    }
    func render(to url: URL, preview: Bool, only: [Scene]? = nil, silent: Bool = false) {
        let copy = only ?? scenes, v = voice, speechEnabled = speech && !silent
        exporting = true; playing = false; progress = 0; status = preview ? "正在生成完整预览…" : "正在本地渲染…"
        renderTask = Task.detached {
            do {
                try await Renderer.run(copy, voice: v, speech: speechEnabled, output: url) { value in DispatchQueue.main.async { progress = value } }
                await MainActor.run {
                    exporting = false; progress = 1; renderTask = nil
                    if preview {
                        previewURL = url; let player = AVPlayer(url: url); previewPlayer = player; showPreview = true; player.play(); status = "完整预览已生成"
                    } else { status = "导出完成：\(url.path)"; NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            } catch {
                if preview { try? FileManager.default.removeItem(at: url) }
                await MainActor.run { exporting = false; renderTask = nil; status = error is CancellationError ? "已取消" : "导出失败：\(Renderer.diagnostic(error))"; print(status) }
            }
        }
    }
}

struct RenderError: LocalizedError { let message: String; var errorDescription: String? { message } }
enum Renderer {
    static let width = 1080, height = 1920, fps: Int32 = 30
    static func run(_ scenes: [Scene], voice: String, speech: Bool, output: URL, canvas: String = "9:16", fill: Bool = true, storySubtitles: Bool = true, softTransitions: Bool = false, framing: String? = nil, progress: @escaping (Double)->Void) async throws {
        let width = canvas == "16:9" ? 1920 : 1080
        let height = canvas == "9:16" ? 1920 : 1080
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("StoryBloom-Render-"+UUID().uuidString)
        let seconds = scenes.reduce(0.0) { $0 + $1.duration }
        let clipBytes = scenes.reduce(Int64(0)) { $0 + Int64($1.videoData?.count ?? 0) }
        let estimated = Int64(max(0,seconds)*2_500_000) + clipBytes + 512_000_000
        try BloomDisk.require(estimated,at:fm.temporaryDirectory)
        try BloomDisk.require(Int64(max(0,seconds)*850_000)+64_000_000,at:output.deletingLastPathComponent())
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        var lengths = [Int](), audio = [URL?]()
        for (i, scene) in scenes.enumerated() {
            try Task.checkCancellation()
            var duration = scene.duration; var file: URL? = nil
            if speech && !scene.english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let u = dir.appendingPathComponent("speech-\(i).aiff")
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", (scene.voiceOverride?.isEmpty == false ? scene.voiceOverride! : voice), "-r", "145", "-o", u.path, "--", scene.english]; try p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw RenderError(message: "系统配音失败，请检查语音名称：\(voice)") }
                let asset = AVURLAsset(url: u); let d = try await asset.load(.duration).seconds
                if d.isFinite { duration = max(duration, d + 0.6) }; file = u
            }
            lengths.append(max(1, Int(ceil(duration * Double(fps))))); audio.append(file)
        }
        let temp = dir.appendingPathComponent("silent.mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000]])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height, kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true])
        guard writer.canAdd(input) else { throw RenderError(message: "无法初始化视频编码器") }; writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RenderError(message: "编码启动失败") }; writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw RenderError(message: "无法创建画面缓冲区") }
        let total = lengths.reduce(0,+); var frame = 0
        for (i, scene) in scenes.enumerated() {
            guard let im = NSImage(data: scene.image), let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw RenderError(message: "图片无法读取：\(scene.name)") }
            let animationEngine = scene.animation.map { LocalAnimationEngine(image: cg, animation: $0) }
            let backdrop = (framing ?? (fill ? "背景延展" : "完整保留")) == "背景延展" ? BloomFrameTools.backdrop(cg,width:width,height:height) : nil
            var clip: AVAssetImageGenerator?
            var clipDuration = 0.0
            if let data = scene.videoData {
                let url = dir.appendingPathComponent("clip-\(i).mp4")
                try data.write(to: url)
                let asset = AVURLAsset(url: url)
                clipDuration = try await asset.load(.duration).seconds
                guard clipDuration.isFinite && clipDuration > 0 else { throw RenderError(message: "动画片段时长无效") }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                clip = generator
            }
            for n in 0..<lengths[i] {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData { if writer.status == .failed || writer.status == .cancelled { throw writer.error ?? RenderError(message: "编码中断") }; try await Task.sleep(nanoseconds: 5_000_000) }
                let clipFrame: CGImage?
                if let clip {
                    let t = min(max(0, clipDuration - 1.0/Double(fps)), Double(n)/Double(fps))
                    clipFrame = try clip.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 60000), actualTime: nil)
                } else { clipFrame = nil }
                try autoreleasepool {
                    var pixel: CVPixelBuffer?; guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else { throw RenderError(message: "内存不足") }
                    CVPixelBufferLockBaseAddress(pixel, []); defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
                    guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw RenderError(message: "渲染初始化失败") }
                    let w = CGFloat(width), h = CGFloat(height), p = CGFloat(n)/CGFloat(max(1,lengths[i]-1))
                    c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: 0,y: 0,width:w,height:h)); c.interpolationQuality = .high
                    let zoom: CGFloat = scene.motion == .zoomIn ? 1+0.08*p : scene.motion == .zoomOut ? 1.08-0.08*p : scene.motion == .pan ? 1.12 : 1
                    let animated = clipFrame ?? animationEngine?.frame(seconds: Double(n)/Double(fps)) ?? cg
                    let cover = max(w/CGFloat(animated.width),h/CGFloat(animated.height))
                    let contain = min(w/CGFloat(animated.width),h/CGFloat(animated.height))
                    let mode = framing ?? (fill ? "背景延展" : "完整保留")
                    if mode == "背景延展" {
                        // A static poster-derived edge extension avoids moving the whole background.
                        if let backdrop { c.draw(backdrop,in:CGRect(x:0,y:0,width:w,height:h)) }
                        else { c.setFillColor(CGColor(red:0.95,green:0.92,blue:0.87,alpha:1)); c.fill(CGRect(x:0,y:0,width:w,height:h)) }
                    }
                    let scale = (mode == "裁切铺满" ? cover : contain)*zoom
                    let iw = CGFloat(animated.width)*scale, ih = CGFloat(animated.height)*scale
                    let x = (w-iw)/2 + (scene.motion == .pan ? (p-0.5)*w*0.09 : 0) + (scene.sway == true ? sin(p*2*CGFloat.pi)*w*0.008 : 0)
                    c.draw(animated, in: CGRect(x:x,y:(h-ih)/2,width:iw,height:ih))
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                    if scene.sparkle {
                        let opacity = 0.45 + 0.45*pow(sin(p*18),2)
                        let attrs: [NSAttributedString.Key: Any] = [.font:NSFont.systemFont(ofSize: 78), .foregroundColor:NSColor.systemYellow.withAlphaComponent(opacity)]
                        ("✦     ✧     ✦" as NSString).draw(at: CGPoint(x: w*0.2,y:h*0.85), withAttributes: attrs)
                    }
                    if !scene.english.isEmpty || !scene.chinese.isEmpty {
                        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineBreakMode = .byWordWrapping
                        let subtitleColor = storySubtitles ? NSColor(calibratedRed:0.27,green:0.19,blue:0.22,alpha:1) : NSColor.white
                        let text = NSMutableAttributedString(string: scene.english, attributes: [.font:NSFont.systemFont(ofSize: 56,weight:.semibold),.foregroundColor:subtitleColor,.paragraphStyle:para])
                        if !scene.chinese.isEmpty { text.append(NSAttributedString(string: (scene.english.isEmpty ? "" : "\n") + scene.chinese, attributes: [.font:NSFont.systemFont(ofSize: 44),.foregroundColor:subtitleColor,.paragraphStyle:para])) }
                        let boxWidth = w-100; let bounds = text.boundingRect(with: CGSize(width:boxWidth-50,height:h*0.45),options:[.usesLineFragmentOrigin,.usesFontLeading]); let bh = min(h*0.45,ceil(bounds.height)+48)
                        let cardRect = CGRect(x:50,y:h*0.06,width:boxWidth,height:bh)
                        if storySubtitles {
                            c.setFillColor(CGColor(red:1,green:0.97,blue:0.92,alpha:0.94))
                            c.addPath(CGPath(roundedRect:cardRect,cornerWidth:24,cornerHeight:24,transform:nil)); c.fillPath()
                        } else { c.setFillColor(CGColor(gray:0,alpha:0.68)); c.fill(cardRect) }
                         text.draw(with:CGRect(x:75,y:h*0.06+24,width:boxWidth-50,height:bh-48),options:[.usesLineFragmentOrigin,.usesFontLeading])
                    }
                    if let effect = scene.effect, !effect.isEmpty {
                        for j in 0..<7 {
                            let phase = (p + CGFloat(j)/7).truncatingRemainder(dividingBy: 1)
                            let px = w*(0.10 + CGFloat((j*37)%80)/100)
                            let py = h*(0.15 + 0.68*phase)
                            if effect == "heart" {
                                ("♥" as NSString).draw(at: CGPoint(x:px,y:py), withAttributes: [.font:NSFont.systemFont(ofSize:48), .foregroundColor:NSColor.systemPink.withAlphaComponent(0.65)])
                            } else {
                                c.setStrokeColor(NSColor.systemCyan.withAlphaComponent(0.65).cgColor); c.setLineWidth(4)
                                let size: CGFloat = effect == "water" ? 22 : 50
                                c.strokeEllipse(in: CGRect(x:px,y:py,width:size,height:size))
                            }
                        }
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    if scene.fade == true || softTransitions {
                        let alpha = max(0, 1 - min(p, 1-p)*12) * (softTransitions ? 0.5 : 1)
                        c.setFillColor(CGColor(gray:0,alpha:alpha)); c.fill(CGRect(x:0,y:0,width:w,height:h))
                    }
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
            try Task.checkCancellation()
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


// Local region animation: Vision proposes regions; deterministic Core Image warps
// preserve the original illustration rather than regenerating every frame.
enum LocalAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case brush = "认真刷牙", wave = "挥手打招呼", nod = "轻轻点头", blink = "自然眨眼", talk = "开口说话", breathe = "轻微呼吸"
    var id: String { rawValue }
    var hint: String {
        switch self {
        case .brush: return "圈选拿牙刷的手、牙刷及相邻前臂；原图必须已经有牙刷。"
        case .wave: return "圈选举起的手和前臂。"
        case .nod: return "圈选头部及颈部。"
        case .blink: return "圈选一只眼睛或一对眼睛。"
        case .talk: return "圈选嘴巴及周围区域；这是节奏式口部变形，不是语音同步。"
        case .breathe: return "圈选胸口或身体。"
        }
    }
}
struct MotionRegion: Codable, Identifiable, Sendable {
    var id = UUID()
    // Coordinates normalized to the original image, origin at top left.
    var x: Double = 0.5
    var y: Double = 0.5
    var radius: Double = 0.16
}
struct LocalAnimation: Codable, Sendable {
    var sceneID: UUID
    var action: LocalAction = .brush
    var regions: [MotionRegion] = [MotionRegion()]
    var intensity: Double = 0.45
}
enum LocalVision {
    static func suggest(_ data: Data, action: LocalAction) throws -> [MotionRegion] {
        let handler = VNImageRequestHandler(data: data, options: [:])
        guard let source = NSImage(data: data), let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let w = Double(cg.width), h = Double(cg.height), unit = min(w,h)
        func region(_ x: Double,_ y: Double,_ radius: Double) -> MotionRegion {
            MotionRegion(x: max(0,min(1,x)), y: max(0,min(1,y)), radius: max(0.025,min(0.4,radius)))
        }
        if action == .brush || action == .wave || action == .breathe {
            let request = VNDetectHumanBodyPoseRequest()
            try handler.perform([request])
            let found = (request.results ?? []).compactMap { observation -> MotionRegion? in
                guard let pts = try? observation.recognizedPoints(.all) else { return nil }
                if action == .breathe {
                    guard let l = pts[.leftShoulder], let r = pts[.rightShoulder], l.confidence > 0.3, r.confidence > 0.3 else { return nil }
                    let distance = hypot(Double(l.location.x-r.location.x)*w,Double(l.location.y-r.location.y)*h)/unit
                    return region(Double((l.location.x+r.location.x)/2),Double(1-(l.location.y+r.location.y)/2)+0.06,distance*0.65)
                }
                let wrists = [pts[.leftWrist],pts[.rightWrist]].compactMap { $0 }.filter { $0.confidence > 0.35 }
                guard let wrist = wrists.max(by: { $0.location.y < $1.location.y }) else { return nil }
                return region(Double(wrist.location.x),Double(1-wrist.location.y),0.12)
            }
            return found
        }
        let request = VNDetectFaceLandmarksRequest()
        try handler.perform([request])
        return (request.results ?? []).flatMap { face -> [MotionRegion] in
            let b = face.boundingBox
            if action == .nod {
                return [region(Double(b.midX),Double(1-b.midY),max(Double(b.width)*w,Double(b.height)*h)/unit*0.63)]
            }
            let features: [VNFaceLandmarkRegion2D] = action == .blink
                ? [face.landmarks?.leftEye,face.landmarks?.rightEye].compactMap { $0 }
                : [face.landmarks?.outerLips].compactMap { $0 }
            return features.compactMap { feature in
                let points = feature.normalizedPoints
                guard !points.isEmpty else { return nil }
                let xs = points.map { Double(b.minX + $0.x*b.width) }
                let ys = points.map { Double(1-b.minY-$0.y*b.height) }
                guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
                return region((x0+x1)/2,(y0+y1)/2,max((x1-x0)*w,(y1-y0)*h)/unit*0.9)
            }
        }
    }
}
final class LocalAnimationEngine {
    private let input: CIImage
    private let original: CGImage
    private let animation: LocalAnimation
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let kernel = CIWarpKernel(source: """
        kernel vec2 localMotion(vec2 center, float radius, vec2 shift, float squeeze) {
            vec2 p = destCoord();
            vec2 q = p - center;
            float w = 1.0 - smoothstep(0.0, radius, length(q));
            w = w*w;
            return p - shift*w + vec2(0.0, q.y*squeeze*w);
        }
        """)
    init(image: CGImage, animation: LocalAnimation) {
        original = image; input = CIImage(cgImage: image); self.animation = animation
    }
    func frame(seconds: Double) -> CGImage {
        guard let kernel else { return original }
        var image = input
        let extent = input.extent
        let unit = min(extent.width, extent.height)
        let a = CGFloat(max(0,min(1,animation.intensity)))
        for region in animation.regions {
            let radius = max(8, CGFloat(region.radius)*unit)
            let center = CIVector(x: CGFloat(region.x)*extent.width, y: (1-CGFloat(region.y))*extent.height)
            let t = CGFloat(seconds)
            var dx: CGFloat = 0, dy: CGFloat = 0, squeeze: CGFloat = 0
            switch animation.action {
            case .brush: dx = sin(t*2*CGFloat.pi*2.4)*radius*0.16*a; dy = cos(t*2*CGFloat.pi*2.4)*radius*0.045*a
            case .wave: dx = sin(t*2*CGFloat.pi*1.5)*radius*0.23*a
            case .nod: dy = sin(t*2*CGFloat.pi*0.85)*radius*0.15*a
            case .blink:
                let phase = t.truncatingRemainder(dividingBy: 2.7)
                squeeze = max(0,1-abs(phase-1.1)/0.12)*2.5*a
            case .talk: squeeze = sin(t*2*CGFloat.pi*3)*0.7*a
            case .breathe: dy = sin(t*2*CGFloat.pi*0.6)*radius*0.08*a
            }
            if let next = kernel.apply(extent: extent, roiCallback: { _, rect in rect.insetBy(dx: -radius, dy: -radius) }, image: image.clampedToExtent(), arguments: [center, radius, CIVector(x: dx,y: dy), squeeze]) {
                image = next.cropped(to: extent)
            }
        }
        return context.createCGImage(image, from: extent) ?? original
    }
}
struct AnimationWorkbench: View {
    let scene: Scene
    let apply: (LocalAnimation, Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var config: LocalAnimation
    @State private var duration: Double = 4
    @State private var selected = 0
    @State private var locating = false
    @State private var addMode = false
    @State private var live = false
    @State private var message = "点击自动识别，或在图片上点击需要运动的部位。"
    @State private var busy = false
    @State private var player: AVPlayer?
    @State private var previewFile: URL?
    @State private var task: Task<Void,Never>?
    init(scene: Scene, apply: @escaping (LocalAnimation, Double) -> Void) {
        self.scene = scene; self.apply = apply
        _config = State(initialValue: scene.animation ?? LocalAnimation(sceneID: scene.id, regions: []))
        _duration = State(initialValue: scene.animation == nil ? 4 : scene.duration)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI 动画工作台 · 本地智能 2D").font(.title2.bold())
            Text("选动作 → 点击部位 → 实时试动。自动识别仅作辅助，无需联网。").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                if let player {
                    VideoPlayer(player: player).frame(width: 320,height: 500)
                } else if live, let image = NSImage(data: scene.image), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    LiveMotionPreview(image: cg, config: config, duration: duration).frame(width: 360,height: 500)
                } else if let image = NSImage(data: scene.image) {
                    GeometryReader { geo in
                        let scale = min(geo.size.width/max(1,image.size.width),geo.size.height/max(1,image.size.height))
                        let w = image.size.width*scale, h = image.size.height*scale
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: image).resizable().frame(width:w,height:h)
                            ForEach(Array(config.regions.enumerated()), id: \.element.id) { i, region in
                                Circle().fill(Color.pink.opacity(0.10)).overlay(Circle().stroke(i == selected ? Color.pink : Color.cyan,lineWidth: 2)).overlay(Text(String(i+1)).font(.caption.bold()).foregroundStyle(.white).padding(4).background(Color.black.opacity(0.65)).clipShape(Circle()))
                                    .frame(width: CGFloat(region.radius)*min(w,h)*2,height: CGFloat(region.radius)*min(w,h)*2)
                                    .position(x:CGFloat(region.x)*w,y:CGFloat(region.y)*h)
                                    .allowsHitTesting(false)
                            }
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onEnded { value in
                                let x = Double(max(0,min(1,value.location.x/w)))
                                let y = Double(max(0,min(1,value.location.y/h)))
                                if config.regions.isEmpty || addMode {
                                    guard config.regions.count < 8 else { return }
                                    config.regions.append(MotionRegion(x:x,y:y,radius:recommendedRadius))
                                    selected = config.regions.count-1; addMode = false
                                } else {
                                    if let hit = config.regions.firstIndex(where: { hypot(($0.x-x)*Double(w),($0.y-y)*Double(h)) < $0.radius*Double(min(w,h)) }) { selected = hit }
                                    else if config.regions.indices.contains(selected) {
                                        config.regions[selected].x = x; config.regions[selected].y = y
                                    }
                                }
                                message = "已定位 \(config.regions.count) 个区域，可直接试动。"
                            })
                        }.frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2)
                    }.frame(width:360,height:500)
                }
                VStack(alignment:.leading,spacing:12) {
                    Picker("动作模板",selection:$config.action) { ForEach(LocalAction.allCases) { Text($0.rawValue).tag($0) } }.onChange(of: config.action) { _ in clearPreview(); live = false; config.regions = []; selected = 0; message = "请点击动作对应的部位，或尝试自动定位。" }
                    Text(config.action.hint).font(.caption)
                    Button(locating ? "识别中…" : "尝试自动定位",action:detect).disabled(busy || locating)
                    HStack {
                        Button(addMode ? "请点击图片" : "再添加一处") { live = false; clearPreview(); addMode = true; message = "点击另一处要动的部位。" }.disabled(config.regions.count >= 8)
                        Button("删除区域") { if config.regions.indices.contains(selected) { config.regions.remove(at:selected); selected = 0 } }.disabled(config.regions.isEmpty)
                    }
                    if !config.regions.isEmpty { Picker("编辑区域",selection:$selected) {
                        ForEach(config.regions.indices,id:\.self) { i in Text("区域 \(i+1)").tag(i) }
                    } }
                    if config.regions.indices.contains(selected) {
                        Text("区域大小"); Slider(value:$config.regions[selected].radius,in:0.04...0.4)
                    }
                    Text("动作幅度"); Slider(value:$config.intensity,in:0.1...1)
                    Picker("动画时长",selection:$duration) { ForEach([2.0,4.0,6.0,8.0],id:\.self) { n in Text("\(Int(n)) 秒").tag(n) } }.pickerStyle(.segmented)
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    if busy { ProgressView(); Button("取消生成") { task?.cancel() } }
                    Button(live ? "停止试动 / 返回定位" : "立即试动") { clearPreview(); live.toggle() }.disabled(config.regions.isEmpty || busy)
                    Button(player == nil ? "生成4秒等时长成片预览" : "重新生成",action:generate).disabled(busy || config.regions.isEmpty)
                    if player != nil { Button("返回区域编辑") { clearPreview() } }
                    Spacer()
                }.frame(width:310)
            }
            HStack { Button("关闭") { task?.cancel(); dismiss() }; Spacer(); Button("应用到当前分镜") { apply(config,duration); dismiss() }.buttonStyle(.borderedProminent).disabled(busy || locating || config.regions.isEmpty) }
        }.padding(20).frame(width:750,height:690)
        .onDisappear { task?.cancel(); clearPreview() }
    }
    var recommendedRadius: Double {
        switch config.action {
        case .blink: return 0.045
        case .talk: return 0.07
        case .nod: return 0.20
        case .brush,.wave: return 0.13
        case .breathe: return 0.18
        }
    }
    func detect() {
        clearPreview(); live = false; locating = true
        let data = scene.image, action = config.action
        Task {
            let result = await Task.detached { Result { try LocalVision.suggest(data,action:action) } }.value
            locating = false
            guard config.action == action else { return }
            switch result {
            case .success(let regions):
                if regions.isEmpty { message = "未找到可信部位。直接点击图片即可，不必继续识别。" }
                else { config.regions = Array(regions.prefix(8)); selected = 0; message = "找到 \(config.regions.count) 个候选部位，请确认位置。" }
            case .failure: message = "识别失败，直接点击图片定位即可。"
            }
        }
    }
    func clearPreview() {
        player?.pause(); player = nil
        if let previewFile { try? FileManager.default.removeItem(at:previewFile) }
        previewFile = nil
    }
    func generate() {
        clearPreview(); live = false
        var shot = scene
        shot.animation = config; shot.duration = duration; shot.motion = .still; shot.fade = false; shot.sway = false
        shot.english = ""; shot.chinese = ""; shot.effect = nil; shot.sparkle = false
        let snapshot = shot
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        busy = true; message = "正在本地生成动作片段…"
        task = Task.detached {
            do {
                try await Renderer.run([snapshot],voice:"Samantha",speech:false,output:url) { _ in }
                try Task.checkCancellation()
                await MainActor.run { previewFile = url; let p = AVPlayer(url:url); player = p; p.play(); busy = false; message = "预览已生成，可应用到分镜。" }
            } catch {
                try? FileManager.default.removeItem(at:url)
                await MainActor.run { busy = false; message = error is CancellationError ? "已取消" : Renderer.diagnostic(error) }
            }
        }
    }
}


// Low resolution live preview, using the same warp engine as the final render.
struct LiveMotionPreview: View {
    let image: CGImage
    let config: LocalAnimation
    let duration: Double
    @State private var frame: CGImage?
    var body: some View {
        Group {
            if let frame { Image(decorative: frame,scale:1).resizable().scaledToFit() }
            else { Image(decorative:image,scale:1).resizable().scaledToFit() }
        }.task(id: previewKey) {
            let source = CIImage(cgImage:image)
            let scale = min(1,480/max(source.extent.width,source.extent.height))
            let small = source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            let ctx = CIContext()
            guard let reduced = ctx.createCGImage(small,from:small.extent) else { return }
            let engine = LocalAnimationEngine(image:reduced,animation:config)
            let start = Date()
            while !Task.isCancelled {
                frame = engine.frame(seconds:Date().timeIntervalSince(start).truncatingRemainder(dividingBy:max(0.1,duration)))
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { break }
            }
        }
    }
    var previewKey: String {
        String(describing:config.action) + String(describing:config.intensity) + String(describing:config.regions) + String(duration)
    }
}


// MARK: - RIFE keyframe studio
enum RIFEQuality: String, CaseIterable, Identifiable, Sendable {
    case original = "原始画质", hd = "高清（长边1080）", full = "超清（长边1920）"
    var id: String { rawValue }
    var edge: Int? { self == .hd ? 1080 : self == .full ? 1920 : nil }
}
struct RIFEClipResult: Sendable {
    let video: Data
    let poster: Data
    let name: String
    let duration: Double
}
enum RIFEGrid: String, CaseIterable, Identifiable {
    case six = "6宫格（3列2行）", nine = "9宫格（3列3行）", twelve = "12宫格（4列3行）", portraitSix = "6宫格（2列3行）"
    var id: String { rawValue }
    var columns: Int { self == .twelve ? 4 : self == .portraitSix ? 2 : 3 }
    var rows: Int { self == .six ? 2 : 3 }
}
enum RIFEStudioEngine {
    static func png(_ image: CGImage) -> Data {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
    }
    static func split(_ data: Data, grid: RIFEGrid, trim: Int = 3) throws -> [Data] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw RenderError(message: "无法读取宫格图片") }
        let w = image.width/grid.columns, h = image.height/grid.rows
        guard w > 64, h > 64 else { throw RenderError(message: "关键帧尺寸过小，请导入原始高清宫格图") }
        let cut = max(0,min(trim,min(w,h)/8))
        let cw = (w-cut*2)/2*2, ch = (h-cut*2)/2*2
        var output: [Data] = []
        for row in 0..<grid.rows {
            for col in 0..<grid.columns {
                guard let tile = image.cropping(to: CGRect(x: col*w+cut,y: row*h+cut,width: cw,height: ch)) else { throw RenderError(message: "拆分失败") }
                let bytes = png(tile)
                guard !bytes.isEmpty else { throw RenderError(message: "PNG 编码失败") }
                output.append(bytes)
            }
        }
        return output
    }
    static func locateFFmpeg() -> String {
        ["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg","/usr/bin/ffmpeg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? ""
    }
    static func command(_ binary: String, args: [String], cwd: URL, log: URL) async throws {
        let fm = FileManager.default
        _ = fm.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.standardOutput = handle; p.standardError = handle
        try p.run()
        do {
            while p.isRunning { try await Task.sleep(nanoseconds: 200_000_000) }
        } catch {
            if p.isRunning { p.terminate() }
            throw error
        }
        guard p.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw RenderError(message: "\(URL(fileURLWithPath: binary).lastPathComponent) 失败：\(String(detail.suffix(4000)))")
        }
    }
    static func run(frames: [Data], rife: String, model: String, ffmpeg: String, duration: Double, fps: Int, loop: Bool, name: String, quality: RIFEQuality = .hd, enhance: Bool = false, report: @escaping @Sendable (String) async -> Void) async throws -> RIFEClipResult {
        let fm = FileManager.default
        guard frames.count >= 2 else { throw RenderError(message: "至少需要两张完整关键帧") }
        guard fm.isExecutableFile(atPath: rife), fm.isExecutableFile(atPath: ffmpeg) else { throw RenderError(message: "请选择可执行的 RIFE 与 FFmpeg") }
        let cwd = URL(fileURLWithPath: rife).deletingLastPathComponent()
        let modelURL = cwd.appendingPathComponent(model)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: modelURL.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw RenderError(message: "找不到模型目录：\(modelURL.path)") }
        let root = fm.temporaryDirectory.appendingPathComponent("StoryBloom-RIFE-"+UUID().uuidString)
        let input = root.appendingPathComponent("keyframes"), output = root.appendingPathComponent("output")
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let all = loop ? frames + [frames[0]] : frames
        for (i,data) in all.enumerated() {
            try Task.checkCancellation()
            try data.write(to: input.appendingPathComponent(String(format:"%04d.png",i)))
        }
        let count = Int((duration*Double(fps)).rounded())
        let largest = frames.map { Int64($0.count) }.max() ?? 0
        let estimated = largest * Int64(max(1,count)) * 2 + 512_000_000
        try BloomDisk.require(estimated,at:fm.temporaryDirectory)
        await report("正在运行 RIFE，目标 \(count) 帧…")
        try await command(rife,args:["-i",input.path,"-o",output.path,"-m",modelURL.path,"-n",String(count),"-f","%08d.png"],cwd:cwd,log:root.appendingPathComponent("rife.log"))
        let actual = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys:nil).filter { $0.pathExtension.lowercased() == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard actual.count == count else { throw RenderError(message:"RIFE 输出 \(actual.count) 帧，预期 \(count) 帧。请检查是否使用支持 -n 的 v4 模型。") }
        // Rename to contiguous sequence independent of RIFE's numbering convention.
        let sequence = root.appendingPathComponent("sequence")
        try fm.createDirectory(at: sequence, withIntermediateDirectories:true)
        for (i,url) in actual.enumerated() { try fm.moveItem(at:url,to:sequence.appendingPathComponent(String(format:"%08d.png",i))) }
        await report("插帧完成，正在高清编码 MP4…")
        var filters: [String] = []
        if let edge = quality.edge, let src = CGImageSourceCreateWithData(frames[0] as CFData,nil), let cg = CGImageSourceCreateImageAtIndex(src,0,nil) {
            let scale = Double(edge)/Double(max(cg.width,cg.height))
            let tw = max(2,Int((Double(cg.width)*scale/2).rounded())*2)
            let th = max(2,Int((Double(cg.height)*scale/2).rounded())*2)
            filters.append("scale=\(tw):\(th):flags=lanczos")
        }
        if enhance { filters.append("unsharp=5:5:0.25:5:5:0.0") }
        filters.append("pad=ceil(iw/2)*2:ceil(ih/2)*2")
        filters.append("setsar=1")
        let movie = root.appendingPathComponent("animation.mp4")
        try await command(ffmpeg,args:["-y","-framerate",String(fps),"-start_number","0","-i",sequence.appendingPathComponent("%08d.png").path,"-vf",filters.joined(separator:","),"-c:v","libx264","-preset","slow","-crf","15","-pix_fmt","yuv420p","-movflags","+faststart",movie.path],cwd:cwd,log:root.appendingPathComponent("ffmpeg.log"))
        let data = try Data(contentsOf:movie)
        guard !data.isEmpty else { throw RenderError(message:"输出视频为空") }
        return RIFEClipResult(video:data,poster:frames[0],name:name,duration:Double(count)/Double(fps))
    }
}
struct RIFEWorkbench: View {
    var quick = false
    let apply: (RIFEClipResult)->Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rife.binary") private var rife = ""
    @AppStorage("rife.model") private var model = "rife-v4.6"
    @AppStorage("rife.ffmpeg") private var ffmpeg = ""
    @State private var source: Data?
    @State private var frames: [Data] = []
    @State private var grid: RIFEGrid = .six
    @State private var name = "绘本动作"
    @State private var duration = 4.0
    @AppStorage("storybloom.defaultFPS") private var fps = 30
    @State private var quality: RIFEQuality = .hd
    @State private var enhance = false
    @State private var showPrompt = false
    @State private var showCloudImages = false
    @State private var trim = 3.0
    @State private var loop = false
    @State private var busy = false
    @State private var message = "导入多宫格原图，或直接导入完整关键帧。"
    @State private var result: RIFEClipResult?
    @State private var player: AVPlayer?
    @State private var movieURL: URL?
    @State private var task: Task<Void,Never>?
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(quick ? "制作一段动画" : "关键帧高级编辑").font(.title2.bold())
            Text("本地神经网络插帧，不需要圈选人物或调整动作区域。").foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Button("AI 生成关键帧") { showCloudImages = true }
                        Menu("导入 / 高级") {
                            Button("提示词") { showPrompt = true }
                            Button("导入宫格图",action:importGrid)
                            Button("导入独立关键帧",action:importFrames)
                        }
                    }.disabled(busy)
                    if let player {
                        VideoPlayer(player:player).frame(width:420,height:340)
                    } else {
                        ScrollView {
                            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:8) {
                                ForEach(frames.indices,id:\.self) { i in
                                    VStack {
                                        if let image = NSImage(data:frames[i]) { Image(nsImage:image).resizable().scaledToFit().frame(height:105) }
                                        Text("第 \(i+1) 帧").font(.caption)
                                        HStack {
                                            Button("←") { frames.swapAt(i,i-1); clearResult() }.disabled(i==0 || busy)
                                            Button("→") { frames.swapAt(i,i+1); clearResult() }.disabled(i+1>=frames.count || busy)
                                        }.buttonStyle(.borderless)
                                    }
                                }
                            }
                        }.frame(width:420,height:340)
                    }
                    Text("完整关键帧：\(frames.count) 张").font(.caption)
                    if result != nil { Button("返回关键帧") { clearResult() } }
                }
                VStack(alignment:.leading,spacing:12) {
                    Group {
                        TextField("动画名称",text:$name)
                        DisclosureGroup("关键帧高级设置") {
                        Picker("宫格排列",selection:$grid) { ForEach(RIFEGrid.allCases) { Text($0.rawValue).tag($0) } }.onChange(of:grid) { _ in resplit() }
                        if source != nil {
                            Text("边缘裁切：\(Int(trim)) px")
                            Slider(value:$trim,in:0...15,step:1).onChange(of:trim) { _ in resplit() }
                        }
                        }
                        Picker("时长",selection:$duration) { ForEach([2.0,4.0,6.0,8.0,12.0,20.0],id:\.self) { Text("\(Int($0))秒").tag($0) } }
                        Picker("帧率",selection:$fps) { ForEach([24,30,60],id:\.self) { Text("\($0) FPS").tag($0) } }.pickerStyle(.segmented)
                        Toggle("首尾循环（补回第一帧）",isOn:$loop)
                        Picker("输出清晰度",selection:$quality) { ForEach(RIFEQuality.allCases) { Text($0.rawValue).tag($0) } }
                        Toggle("轻度锐化（可选）",isOn:$enhance)
                        Text("推荐 9 张以上高清关键帧、4 秒、30 或 60 FPS。放大不能恢复原图细节。").font(.caption).foregroundStyle(.secondary)
                        DisclosureGroup("本地引擎（全局设置）") {
                        HStack { TextField("RIFE 程序",text:$rife); Button("选择") { chooseRIFE() } }
                        TextField("模型文件夹名",text:$model)
                        HStack { TextField("FFmpeg 程序",text:$ffmpeg); Button("选择") { if let url = pickFile() { ffmpeg = url.path } } }
                        Button("自动查找 FFmpeg") { ffmpeg = RIFEStudioEngine.locateFFmpeg() }
                        }
                    }.disabled(busy)
                    Text(message).font(.caption).textSelection(.enabled)
                    if busy { ProgressView(); Button("取消") { task?.cancel() } }
                    Button("一键智能插帧",action:generate).buttonStyle(.borderedProminent).disabled(busy || frames.count<2 || rife.isEmpty || ffmpeg.isEmpty)
                    if let result {
                        Button("保存动画 MP4") { let p = NSSavePanel(); p.allowedContentTypes = [.mpeg4Movie]; p.nameFieldStringValue = result.name+".mp4"; if p.runModal() == .OK, let url = p.url { do { try result.video.write(to:url,options:.atomic); message="视频已保存" } catch { message=error.localizedDescription } } }
                    }
                }.frame(width:340)
            }
            HStack {
                Button("关闭") { task?.cancel(); dismiss() }
                Spacer()
                Button("添加到绘本分镜") { if let result { apply(result); dismiss() } }.buttonStyle(.borderedProminent).disabled(result == nil || busy)
            }
        }.padding(20).frame(width:900,height:740)
        .onAppear { if ffmpeg.isEmpty { ffmpeg = RIFEStudioEngine.locateFFmpeg() } }
        .onDisappear { task?.cancel(); clearResult() }
        .onChange(of:duration) { _ in clearResult() }
        .onChange(of:fps) { _ in clearResult() }
        .onChange(of:loop) { _ in clearResult() }
        .onChange(of:quality) { _ in clearResult() }
        .onChange(of:enhance) { _ in clearResult() }
        .sheet(isPresented:$showPrompt) { KeyframePromptView(grid:grid) }
        .sheet(isPresented:$showCloudImages) {
            CloudKeyframeView(layout:grid) { images, chosenLayout, independent in
                clearResult()
                if independent {
                    source = nil
                    frames = images
                    message = "已导入高清独立关键帧：\(images.count) 张"
                } else if let data = images.first {
                    grid = chosenLayout
                    source = data
                    resplit()
                }
                showCloudImages = false
                if quick && frames.count >= 2 && !rife.isEmpty && !ffmpeg.isEmpty { generate() }
            }
        }
    }
    func pickFile() -> URL? {
        let p = NSOpenPanel(); p.canChooseFiles=true; p.canChooseDirectories=false
        return p.runModal() == .OK ? p.url : nil
    }
    func chooseRIFE() {
        if let url = pickFile() { rife=url.path }
    }
    func importGrid() {
        let p = NSOpenPanel(); p.allowedContentTypes=[.image]
        if p.runModal() == .OK, let url=p.url {
            do { source=try Data(contentsOf:url); name=url.deletingPathExtension().lastPathComponent; resplit() } catch { message=error.localizedDescription }
        }
    }
    func resplit() {
        guard let source else { return }
        clearResult()
        do { frames=try RIFEStudioEngine.split(source,grid:grid,trim:Int(trim)); message="请确认每格都是完整人物，不是单张图的碎片。" }
        catch { frames=[]; message=error.localizedDescription }
    }
    func importFrames() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.image]; p.allowsMultipleSelection=true
        guard p.runModal() == .OK else { return }
        do {
            let urls=p.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var images:[CGImage]=[]
            for url in urls {
                guard let src=CGImageSourceCreateWithURL(url as CFURL,nil), let cg=CGImageSourceCreateImageAtIndex(src,0,nil) else { throw RenderError(message:"无法读取 \(url.lastPathComponent)") }
                images.append(cg)
            }
            guard let first=images.first, images.allSatisfy({$0.width==first.width && $0.height==first.height}) else { throw RenderError(message:"所有独立关键帧必须尺寸一致") }
            clearResult(); source=nil; frames=images.map { RIFEStudioEngine.png($0) }; message="已按文件名排序，可调整顺序。"
        } catch { message=error.localizedDescription }
    }
    func clearResult() {
        player?.pause(); player=nil; result=nil
        if let movieURL { try? FileManager.default.removeItem(at:movieURL) }; movieURL=nil
    }
    func generate() {
        clearResult(); busy=true
        let f=frames, r=rife, m=model, ff=ffmpeg, d=duration, rate=fps, repeatClip=loop, title=name, q=quality, sharpen=enhance
        task=Task.detached {
            do {
                let clip=try await RIFEStudioEngine.run(frames:f,rife:r,model:m,ffmpeg:ff,duration:d,fps:rate,loop:repeatClip,name:title,quality:q,enhance:sharpen) { stage in
                    await MainActor.run { message=stage }
                }
                try Task.checkCancellation()
                let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
                try clip.video.write(to:url)
                await MainActor.run { result=clip; movieURL=url; player=AVPlayer(url:url); player?.play(); busy=false; message="动画生成完成，可保存或添加到分镜。" }
            } catch {
                await MainActor.run { busy=false; message=error is CancellationError ? "已取消" : error.localizedDescription }
            }
        }
    }
}


// MARK: - Consistent AI keyframe prompt generator
struct KeyframePromptView: View {
    let grid: RIFEGrid
    @Environment(\.dismiss) private var dismiss
    @AppStorage("storybloom.character") private var character = "A little girl in pink pajamas, twin braids and flower hair clips, and a little boy with short hair in blue pajamas."
    @AppStorage("storybloom.style") private var style = "High-detail watercolor children's picture book illustration, visible paper texture, soft pastel colors."
    @State private var action = "认真刷牙"
    @State private var custom = ""
    @State private var copied = false
    var actions: [String] { ["认真刷牙","挥手","眨眼微笑","吃饭","洗手","走路","自定义"] }
    var motion: String {
        switch action {
        case "认真刷牙": return "The child holds the toothbrush throughout. Move it slowly from left teeth to center to right teeth, then return. Keep the same grip; use small incremental changes."
        case "挥手": return "The child waves gently from side to side, keeping elbow and body nearly stationary, then returns to the initial pose."
        case "眨眼微笑": return "Eyes open, half closed, closed, half open, open, followed by a subtle smile. Keep the head still."
        case "吃饭": return "Lift a spoon slightly toward the mouth, take a small bite, and lower the spoon gradually."
        case "洗手": return "Hands rub together gently with gradual alternating movement, keeping the sink and water stream consistent."
        case "走路": return "Show consecutive phases of a small walking cycle with consistent foot placement and natural alternating limbs."
        default: return custom
        }
    }
    var prompt: String {
        """
        Generate ONE high-resolution contact sheet of \(grid.columns) columns by \(grid.rows) rows, exactly \(grid.columns*grid.rows) complete sequential keyframes, ordered left to right, top to bottom.
        All cells have identical dimensions. Each cell is a complete image of the same scene, NOT a crop of a large illustration. No grid lines, labels, captions, gutters or margins.
        Characters: \(character)
        Style: \(style)
        Motion: \(motion)
        Keep the camera absolutely fixed. Preserve character identity, clothing, proportions, background, light and watercolor texture across every frame. Keep props and limbs visible and consistent. Change poses gradually between neighboring frames; avoid sudden jumps and large viewpoint changes. Use the highest available resolution. For a repeated action, finish close to the initial pose. No text.
        """
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("AI 高清关键帧提示词").font(.title2.bold())
            Text("固定角色描述会自动保存。将提示词复制到图像生成工具，生成完整宫格后导入。").font(.caption)
            Text("固定角色").font(.headline)
            TextEditor(text:$character).frame(height:65).border(Color.secondary.opacity(0.25))
            Text("画风").font(.headline)
            TextField("绘本风格",text:$style)
            Picker("动作",selection:$action) { ForEach(actions,id:\.self) { Text($0).tag($0) } }
            if action == "自定义" { TextEditor(text:$custom).frame(height:65).border(Color.secondary.opacity(0.25)) }
            Text("当前布局：\(grid.rawValue)").font(.caption)
            ScrollView { Text(prompt).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(10) }.frame(height:200).background(Color.secondary.opacity(0.08))
            HStack {
                Button("关闭") { dismiss() }; Spacer()
                Button(copied ? "已复制" : "复制完整提示词") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt,forType:.string); copied=true }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:680,height:590)
    }
}


// MARK: - Cloud keyframe generation
// Credentials are session-only and never serialized into project files or UserDefaults.
enum CloudKeyframeAPI {
    struct Response: Decodable {
        struct Item: Decodable { let b64_json: String }
        let data: [Item]
    }
    static func generate(key: String, model: String, prompt: String, layout: RIFEGrid, highResolution: Bool, reference: Data?, outputFormat: String, compression: Int, singleFrame: Bool = false, additionalReferences: [Data] = [], canvas: String? = nil) async throws -> (Data, Int, Int) {
        guard !key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw RenderError(message:"请填写自己的 OpenAI API Key") }
        let size: String
        if singleFrame {
            size = canvas == "9:16" ? "1024x1536" : canvas == "16:9" ? "1536x1024" : "1024x1024"
        } else if highResolution {
            // 768 pixels per square cell, subject to model-specific size limits.
            size = "\(layout.columns*768)x\(layout.rows*768)"
        } else {
            size = canvas == "9:16" ? "1024x1536" : canvas == "16:9" ? "1536x1024" : canvas == "1:1" ? "1024x1024" : layout == .portraitSix ? "1024x1536" : layout == .nine ? "1024x1024" : "1536x1024"
        }
        let references = (reference.map { [$0] } ?? []) + additionalReferences
        let endpoint = references.isEmpty ? "generations" : "edits"
        var request = URLRequest(url: URL(string:"https://api.openai.com/v1/images/"+endpoint)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer "+key.trimmingCharacters(in:.whitespacesAndNewlines),forHTTPHeaderField:"Authorization")
        let fields = ["model":model,"prompt":prompt,"size":size,"quality":"high","output_format":outputFormat,"output_compression":String(max(0,min(100,compression))),"n":"1"]
        if !references.isEmpty {
            let boundary = "StoryBloom-"+UUID().uuidString
            request.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
            var body = Data()
            for (k,v) in fields {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8))
            }
            for (index, image) in references.enumerated() {
                let field = references.count == 1 ? "image" : "image[]"
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"reference-\(index+1).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
                body.append(image)
                body.append(Data("\r\n".utf8))
            }
            body.append(Data("--\(boundary)--\r\n".utf8))
            request.httpBody = body
        } else {
            var json: [String:Any] = fields
            json["n"] = 1; json["output_compression"] = max(0,min(100,compression))
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject:json)
        }
        let upload = request.httpBody?.count ?? 0
        let (data,response) = try await URLSession.shared.data(for:request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let obj = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
            let msg = (obj?["error"] as? [String:Any])?["message"] as? String ?? "图像服务请求失败"
            throw RenderError(message:msg)
        }
        let parsed = try JSONDecoder().decode(Response.self,from:data)
        guard let encoded = parsed.data.first?.b64_json, let image = Data(base64Encoded:encoded), NSImage(data:image) != nil else { throw RenderError(message:"服务未返回有效图片") }
        return (image,upload,data.count)
    }
}

// MARK: - Motion planning and quality checks
enum MotionBeatPlanner {
    static func beats(action: String, count: Int, partner: String, loop: Bool) -> [String] {
        let a = action.lowercased()
        let phases: [String]
        if a.contains("刷牙") || a.contains("brush") || a.contains("tooth") {
            phases = ["toothbrush touching the same small area of front teeth, elbow steady",
                      "same hand moves brush a few millimeters sideways",
                      "same grip and orientation, brush at end of short stroke",
                      "same wrist gently reverses direction",
                      "brush returns through midpoint, no change of arm",
                      "same brush returns to original contact point",
                      "repeat a tiny stroke with the same hand",
                      "ease back to initial contact pose"]
        } else if a.contains("挥手") || a.contains("wave") {
            phases = ["raised hand centered, elbow steady","wrist tilts slightly outward","hand reaches outer position","wrist moves back toward center","hand tilts inward","hand reaches inner position","return toward center","relaxed raised hand"]
        } else if a.contains("走") || a.contains("walk") {
            phases = ["left foot forward contact","weight transfers forward","right foot passes standing leg","right foot swings forward","right foot contact","weight transfers forward","left foot passes standing leg","left foot swings forward"]
        } else if a.contains("眨眼") || a.contains("blink") {
            phases = ["eyes open, relaxed smile","eyelids begin lowering","eyes half closed","eyes closed briefly","eyelids rise halfway","eyes reopen","relaxed smile","eyes open"]
        } else {
            phases = ["establish starting pose for the requested action","begin a small purposeful motion","continue the same motion gradually","approach the midpoint of the action","reach the main action pose","continue with a small controlled motion","ease out of the motion","settle into a natural pose"]
        }
        let secondary = ["relaxed starting pose","small gaze change","natural blink","slight head movement","subtle reaction","gentle return","relaxed expression","settle naturally"]
        let n = max(2,count)
        return (0..<n).map { i in
            let index = Int((Double(i)*Double(phases.count-1)/Double(n-1)).rounded())
            let primary = loop && i == n-1 ? phases[0] : phases[index]
            let other = loop && i == n-1 ? secondary[0] : secondary[index]
            return "Main character: \(primary)." + (partner.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "" : " Second character: \(partner); \(other).")
        }
    }
}
enum FrameQualityCheck {
    static func inspect(_ frames:[Data], loop:Bool) -> [String] {
        guard frames.count >= 2 else { return ["至少需要两张有效关键帧。"] }
        var issues:[String] = []
        var features:[[Double]] = []
        var firstSize:CGSize?
        for (i,data) in frames.enumerated() {
            guard let src=CGImageSourceCreateWithData(data as CFData,nil), let cg=CGImageSourceCreateImageAtIndex(src,0,nil) else { issues.append("第 \(i+1) 帧无法解码"); continue }
            let size=CGSize(width:cg.width,height:cg.height)
            if let firstSize, size != firstSize { issues.append("第 \(i+1) 帧尺寸与首帧不一致") }
            else if firstSize == nil { firstSize=size }
            if min(cg.width,cg.height)<480 { issues.append("第 \(i+1) 帧短边不足480像素，放大不能恢复细节") }
            var pixels=[UInt8](repeating:0,count:32*32*4)
            let ok=pixels.withUnsafeMutableBytes { raw -> Bool in
                guard let context=CGContext(data:raw.baseAddress,width:32,height:32,bitsPerComponent:8,bytesPerRow:128,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(cg,in:CGRect(x:0,y:0,width:32,height:32)); return true
            }
            if ok { features.append(stride(from:0,to:pixels.count,by:4).map { (Double(pixels[$0])+Double(pixels[$0+1])+Double(pixels[$0+2]))/765 }) }
        }
        func distance(_ a:[Double],_ b:[Double])->Double { zip(a,b).reduce(0) { $0+abs($1.0-$1.1) }/Double(max(1,a.count)) }
        if features.count == frames.count {
            for i in 1..<features.count {
                let d=distance(features[i-1],features[i])
                if d>0.16 { issues.append("第 \(i) → \(i+1) 帧整体亮度/构图差异较大，可能产生跳变") }
                if d<0.003 { issues.append("第 \(i) → \(i+1) 帧变化很小，动作可能不明显") }
            }
            if loop && distance(features[0],features[features.count-1])>0.10 { issues.append("首尾画面差异较大，循环可能不自然") }
        }
        return issues
    }
}
struct CloudKeyframeView: View {
    @Environment(\.dismiss) private var dismiss
    @State var layout: RIFEGrid
    let apply: ([Data],RIFEGrid,Bool)->Void
    @AppStorage("storybloom.character") private var character = "A little girl in pink pajamas, twin braids and flower hair clips, and a little boy with short hair in blue pajamas."
    @AppStorage("storybloom.style") private var style = "Detailed watercolor children's picture book, visible paper texture, soft pastel colors."
    @AppStorage("storybloom.imageModel") private var model = "gpt-image-2"
    @AppStorage("storybloom.imageFormat") private var outputFormat = "webp"
    @AppStorage("storybloom.imageCompression") private var compression = 80
    @State private var key = StoryKeychain.read()
    @State private var action = "女孩认真刷牙，牙刷左右往复移动"
    @State private var partner = "男孩拿着水杯，轻轻眨眼并点头"
    @AppStorage("storybloom.brushHand") private var hand = "right"
    @AppStorage("storybloom.motionScale") private var motionScale = "small"
    @State private var semanticModel = "gpt-4o-mini"
    @State private var repairLimit = 2
    @State private var highResolution = false
    @State private var independent = false
    @State private var loop = true
    @State private var reference: Data?
    @State private var referenceName = ""
    @State private var result: [Data] = []
    @State private var warnings: [String] = []
    @State private var busy = false
    @State private var message = "选择动作，自动编排连续关键帧。API 独立计费。"
    @State private var bytes = 0
    @State private var completed = 0
    @State private var task: Task<Void,Never>?
    var count: Int { layout.columns*layout.rows }
    var beats: [String] { MotionBeatPlanner.beats(action:action,count:count,partner:partner,loop:loop) }
    var common: String {
        """
        Characters: \(character)
        Style: \(style)
        Main action: \(action)
        \(MotionContinuity.rules(action:action,hand:hand,amplitude:motionScale))
        Secondary character action (if present): \(partner)
        Keep the camera absolutely fixed, preserve identity, clothing, proportions, background, props, lighting and watercolor texture. Change only the intended pose in small increments. No extra limbs, no text, no borders. If a reference is supplied preserve its character design and scene layout.
        """
    }
    var prompt: String {
        """
        Create ONE contact sheet with exactly \(layout.columns) columns and \(layout.rows) rows, in reading order. Every cell must contain the same COMPLETE scene, never a crop of a larger picture. Equal cells without gutters.
        \(common)
        Follow this animation timing sheet:
        \(beats.enumerated().map { "Frame \($0.offset+1): \($0.element)" }.joined(separator:"\n"))
        """
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("AI 动作导演 · 高清关键帧").font(.title2.bold())
            Text("自动编排动作，不需要手动选择人物部位。").font(.caption)
            HStack(alignment:.top,spacing:16) {
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        SecureField("OpenAI API Key",text:$key)
                        HStack {
                            Button("安全保存密钥") { message = StoryKeychain.save(key) ? "已保存至 macOS 钥匙串" : "密钥保存失败" }
                            Button("清除保存的密钥") { StoryKeychain.remove(); key = "" }
                        }
                        TextField("图像模型",text:$model)
                        Text("固定角色").font(.headline)
                        TextEditor(text:$character).frame(height:65).border(Color.secondary.opacity(0.25))
                        TextField("画风",text:$style)
                        Text("主要动作").font(.headline)
                        TextEditor(text:$action).frame(height:58).border(Color.secondary.opacity(0.25))
                        Picker("持刷手（刷牙专用）",selection:$hand) { Text("右手").tag("right"); Text("左手").tag("left") }
                        Picker("动作幅度",selection:$motionScale) { Text("微小").tag("tiny"); Text("小幅").tag("small"); Text("适中").tag("medium") }
                        Text("第二角色动作（可留空）").font(.headline)
                        TextEditor(text:$partner).frame(height:54).border(Color.secondary.opacity(0.25))
                        Picker("关键帧数量",selection:$layout) { ForEach(RIFEGrid.allCases) { Text($0.rawValue).tag($0) } }
                        Toggle("首尾姿势一致",isOn:$loop)
                        Picker("生成方式",selection:$independent) {
                            Text("省流宫格（1次请求）").tag(false)
                            Text("高清独立帧（逐张请求）").tag(true)
                        }
                        if !independent { Toggle("高清宫格（需模型支持）",isOn:$highResolution) }
                        Text(independent ? "本次最多 \(count) 次付费请求。每帧1024×1024，以上一帧作为参考，费用和流量较高。" : "本次1次付费请求，适合先试动作。").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("导入角色参考图",action:chooseReference)
                            if reference != nil { Button("移除") { reference=nil; referenceName=""; invalidate() }; Text(referenceName).lineLimit(1).font(.caption) }
                        }
                        if reference != nil { Button("保存参考图到本地角色库") { saveReference() } }
                        Button("从角色库载入参考图") { loadReference() }
                        Text("服务端压缩").font(.headline)
                        Picker("格式",selection:$outputFormat) { Text("WebP").tag("webp"); Text("JPEG").tag("jpeg") }.pickerStyle(.segmented)
                        Picker("质量",selection:$compression) { Text("60 省流").tag(60); Text("80 均衡").tag(80); Text("90 高清").tag(90); Text("100").tag(100) }
                    }.disabled(busy)
                }.frame(width:350,height:510)
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        if result.isEmpty {
                            Text("自动动作编排").font(.headline)
                            ForEach(beats.indices,id:\.self) { i in Text("\(i+1). \(beats[i])").font(.caption).padding(.vertical,2) }
                        } else {
                            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:5) {
                                ForEach(result.indices,id:\.self) { i in
                                    VStack {
                                        if let im=NSImage(data:result[i]) { Image(nsImage:im).resizable().scaledToFit().frame(height:110) }
                                        if independent {
                                            Text("第 \(i+1) 帧").font(.caption)
                                            Button("重绘") { redraw(i) }.disabled(busy || result.count != count || (loop && i == count-1))
                                        }
                                    }
                                }
                            }
                            Text("基础质量检查").font(.headline)
                            HStack {
                                TextField("视觉审查模型",text:$semanticModel)
                                Button("AI 检查动作连续性",action: semanticReview).disabled(busy || result.isEmpty || key.isEmpty)
                            }
                            Text("语义审查使用 Responses 权限，另行计费。").font(.caption).foregroundStyle(.secondary)
                            if independent && result.count == count {
                                Stepper("自动修复最多 \(repairLimit) 帧",value:$repairLimit,in:1...3).disabled(busy)
                                Button("AI 自动审查并修复",action:autoRepair).disabled(busy || key.isEmpty)
                            }
                            if warnings.isEmpty { Text("未发现明显尺寸或整体画面差异异常。仍需观看动作效果。").font(.caption) }
                            ForEach(warnings,id:\.self) { item in Text(item).font(.caption).foregroundStyle(.orange) }
                        }
                        if bytes>0 { Text("成功请求及响应正文累计：\(Double(bytes)/1_000_000,specifier:"%.2f") MB").font(.caption) }
                    }
                }.frame(width:400,height:510)
            }
            Text(message).font(.caption).textSelection(.enabled)
            if busy { ProgressView(value:Double(completed),total:Double(independent ? count : 1)); Button("取消") { task?.cancel() } }
            HStack {
                Button("关闭") { task?.cancel(); dismiss() }; Spacer()
                Button(independent ? "生成高清序列" : "AI 生成宫格",action:generate).buttonStyle(.borderedProminent).disabled(busy || key.isEmpty || action.isEmpty)
                Button("导入智能插帧") { apply(result,layout,independent); dismiss() }.disabled(result.isEmpty || busy || (independent && result.count != count))
            }
        }.padding(20).frame(width:840,height:700)
        .onDisappear { task?.cancel() }
        .onChange(of:layout) { _ in invalidate() }
        .onChange(of:action) { _ in invalidate() }
        .onChange(of:partner) { _ in invalidate() }
        .onChange(of:hand) { _ in invalidate() }
        .onChange(of:motionScale) { _ in invalidate() }
        .onChange(of:independent) { _ in invalidate() }
        .onChange(of:loop) { _ in invalidate() }
        .onChange(of:character) { _ in invalidate() }
        .onChange(of:style) { _ in invalidate() }
        .onChange(of:highResolution) { _ in invalidate() }
        .onChange(of:outputFormat) { _ in invalidate() }
        .onChange(of:compression) { _ in invalidate() }
    }
    func redraw(_ index:Int) {
        guard independent, result.indices.contains(index), result.count == count else { return }
        let alert=NSAlert(); alert.messageText="重新生成第 \(index+1) 帧？"; alert.informativeText="仅发起一次付费图片请求，保留其他帧。"; alert.addButton(withTitle:"重绘"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let snapshot=result, base=common, beat=beats[index], l=layout, k=key, m=model, fmt=outputFormat, q=compression
        let ref=Self.jpeg(snapshot[index == 0 ? 1 : index-1])
        busy=true; message="正在重绘单帧…"
        task=Task {
            defer { busy=false }
            do {
                let (data,u,d)=try await CloudKeyframeAPI.generate(key:k,model:m,prompt:"\(base)\nGenerate one complete square illustration. Match reference exactly except for this small pose change: \(beat)",layout:l,highResolution:false,reference:ref,outputFormat:fmt,compression:q,singleFrame:true)
                try Task.checkCancellation()
                guard let src=CGImageSourceCreateWithData(data as CFData,nil),let cg=CGImageSourceCreateImageAtIndex(src,0,nil),let prior=CGImageSourceCreateWithData(snapshot[index] as CFData,nil),let old=CGImageSourceCreateImageAtIndex(prior,0,nil),cg.width==old.width,cg.height==old.height else { throw RenderError(message:"重绘尺寸不一致，已保留原帧") }
                let png=RIFEStudioEngine.png(cg)
                guard !png.isEmpty else { throw RenderError(message:"重绘图片无法编码") }
                result[index]=png
                if loop && index==0 { result[result.count-1]=png }
                bytes += u+d
                warnings=FrameQualityCheck.inspect(result,loop:loop)
                message="单帧重绘完成"
            } catch { message=Task.isCancelled ? "已取消" : error.localizedDescription }
        }
    }
    func semanticReview() {
        let alert=NSAlert(); alert.messageText="使用 AI 检查关键帧？"; alert.informativeText="将发送关键帧缩略图至 Responses API，产生一次额外请求。"; alert.addButton(withTitle:"检查"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let snapshot=result, l=layout, separate=independent, k=key,m=semanticModel, rules=common
        busy=true; message="正在检查动作连续性…"
        task=Task {
            defer { busy=false }
            do {
                let frames=separate ? snapshot : try RIFEStudioEngine.split(snapshot[0],grid:l)
                let review=try await StoryTextAPI.request(key:k,model:m,prompt:"Review ordered animation frames for apparent hand switching, mirroring, prop discontinuity, abrupt poses and identity changes. \(rules). Return JSON with a warnings array of Chinese strings naming 1-based frame numbers. Do not invent problems.",images:frames)
                try Task.checkCancellation()
                let decoded=try JSONDecoder().decode(SemanticWarnings.self,from:review)
                warnings=FrameQualityCheck.inspect(frames,loop:loop)+decoded.warnings
                message="AI 检查完成；结果为辅助判断。"
            } catch { message=Task.isCancelled ? "已取消" : error.localizedDescription }
        }
    }
    func autoRepair() {
        guard independent, result.count == count else { return }
        let limit=repairLimit, k=key, sm=semanticModel, im=imageModelName, l=layout, fmt=outputFormat,q=compression, base=common, plan=beats, cyclic=loop
        let alert=NSAlert(); alert.messageText="自动审查和修复关键帧？"
        alert.informativeText="最多两次 Responses 审查，以及 \(limit) 次付费图像重绘。仅修复高置信度的问题帧，失败时保留原帧。"
        alert.addButton(withTitle:"确认"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let original=result
        busy=true; message="正在寻找换手、镜像及异常关键帧…"
        task=Task {
            defer { busy=false }
            do {
                let instructions="Inspect this ordered sequence. \(base). Identify ONLY clear errors in intermediate poses: hand switching, mirroring, prop changes, impossible limbs, identity drift or discontinuity. Return JSON {\"findings\":[{\"frame\":4,\"reason\":\"中文原因\",\"instruction\":\"English correction\",\"confidence\":0.9}]}. Frame is 1-based; confidence 0 to 1. Return an empty findings array if uncertain. Do not flag normal intended movement."
                let review=try await StoryTextAPI.request(key:k,model:sm,prompt:instructions,images:original)
                try Task.checkCancellation()
                let findings=try JSONDecoder().decode(FrameRepairReview.self,from:review).findings
                var seen=Set<Int>()
                let candidates=Array(findings.sorted{$0.confidence>$1.confidence}.filter { item in
                    item.confidence>=0.8 && item.frame>=2 && item.frame<=original.count-(cyclic ? 1:0) && seen.insert(item.frame).inserted
                }.prefix(limit))
                if candidates.isEmpty { warnings=FrameQualityCheck.inspect(result,loop:cyclic); message="没有发现需要自动重绘的高置信度异常中间帧。"; return }
                var attempts=0
                var notes:[String]=[]
                for item in candidates {
                    try Task.checkCancellation()
                    let i=item.frame-1
                    let before=result[i]
                    guard let ref=Self.jpeg(result[i-1]) else { notes.append("第 \(item.frame) 帧参考图不可用"); continue }
                    let correction="\(base)\nSingle square animation keyframe. Pose: \(plan[i]). Fix: \(item.instruction). Preserve the preceding reference composition, characters, handedness and props. Make only the intended small pose adjustment."
                    message="自动修复第 \(item.frame) 帧：\(item.reason)"
                    attempts+=1
                    do {
                        let (data,u,d)=try await CloudKeyframeAPI.generate(key:k,model:im,prompt:correction,layout:l,highResolution:false,reference:ref,outputFormat:fmt,compression:q,singleFrame:true)
                        bytes += u+d; try Task.checkCancellation()
                        guard let src=CGImageSourceCreateWithData(data as CFData,nil),let cg=CGImageSourceCreateImageAtIndex(src,0,nil),let prev=CGImageSourceCreateWithData(before as CFData,nil),let old=CGImageSourceCreateImageAtIndex(prev,0,nil),cg.width==old.width,cg.height==old.height else { throw RenderError(message:"重绘尺寸不一致") }
                        let png=RIFEStudioEngine.png(cg)
                        guard !png.isEmpty else { throw RenderError(message:"无法转换图片") }
                        result[i]=png
                        notes.append("第 \(item.frame) 帧已重绘，待复核")
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        notes.append("第 \(item.frame) 帧保留原图：\(error.localizedDescription)")
                    }
                }
                if attempts>0 {
                    message="正在复核修复结果…"
                    do {
                        let final=try await StoryTextAPI.request(key:k,model:sm,prompt:instructions,images:result)
                        try Task.checkCancellation()
                        let finalFindings=try JSONDecoder().decode(FrameRepairReview.self,from:final).findings
                        let bad=Set(finalFindings.filter{$0.confidence>=0.8}.map{$0.frame})
                        for item in candidates where bad.contains(item.frame) { result[item.frame-1]=original[item.frame-1]; notes.append("第 \(item.frame) 帧复核仍异常，已恢复原帧") }
                        notes += finalFindings.map { "复核第 \($0.frame) 帧：\($0.reason)" }
                    } catch {
                        result=original
                        if Task.isCancelled { throw CancellationError() }
                        notes.append("复核失败，保守恢复原序列：\(error.localizedDescription)")
                    }
                }
                warnings=FrameQualityCheck.inspect(result,loop:cyclic)+notes
                message="自动修复结束，尝试 \(attempts) 次图像重绘。请预览确认。"
            } catch {
                result=original
                message=Task.isCancelled ? "已取消，恢复原序列" : error.localizedDescription
            }
        }
    }
    var imageModelName:String { model }
    func invalidate() { if !busy { result=[]; warnings=[] } }
    func chooseReference() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.image]
        guard p.runModal() == .OK, let url=p.url, let data=try? Data(contentsOf:url), let jpeg=Self.jpeg(data) else { return }
        reference=jpeg; referenceName=url.lastPathComponent; invalidate()
    }
    static func jpeg(_ data:Data)->Data? {
        guard let src=CGImageSourceCreateWithData(data as CFData,nil), let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1024,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.85])
    }
    func library() throws -> URL {
        let dir=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("StoryBloom/Characters",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }
    func saveReference() {
        guard let reference else { return }
        do {
            let p=NSSavePanel(); p.directoryURL=try library(); p.allowedContentTypes=[.jpeg]; p.nameFieldStringValue="角色参考.jpg"
            if p.runModal() == .OK, let url=p.url { try reference.write(to:url,options:.atomic); message="角色参考已保存到本地" }
        } catch { message=error.localizedDescription }
    }
    func loadReference() {
        do {
            let p=NSOpenPanel(); p.directoryURL=try library(); p.allowedContentTypes=[.image]
            if p.runModal() == .OK, let url=p.url, let jpeg=Self.jpeg(try Data(contentsOf:url)) { reference=jpeg; referenceName=url.lastPathComponent; invalidate() }
        } catch { message=error.localizedDescription }
    }
    func generate() {
        let k=key,m=model,p=prompt,l=layout,h=highResolution,ref=reference,format=outputFormat,q=compression
        let separate=independent, plan=beats, base=common, cyclic=loop
        if separate {
            let alert=NSAlert(); alert.messageText="生成 \(plan.count) 张高清独立关键帧？"; alert.informativeText="将逐张发送付费图像请求，实际费用由 API 平台决定。"; alert.addButton(withTitle:"开始"); alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        busy=true; result=[]; warnings=[]; bytes=0; completed=0
        task=Task {
            do {
                if separate {
                    var previous=ref
                    var first:Data?
                    for (i,beat) in plan.enumerated() {
                        try Task.checkCancellation()
                        if cyclic && i == plan.count-1, let first {
                            result.append(first); completed=i+1; break
                        }
                        message="正在生成高清关键帧 \(i+1)/\(plan.count)…"
                        let prompt = "\(base)\nGenerate ONE complete square illustration, not a contact sheet. This is frame \(i+1) of \(plan.count). Pose: \(beat) Preserve the reference image composition closely. Change only the pose."
                        let (image,u,d)=try await CloudKeyframeAPI.generate(key:k,model:m,prompt:prompt,layout:l,highResolution:false,reference:previous,outputFormat:format,compression:q,singleFrame:true)
                        try Task.checkCancellation()
                        guard let src=CGImageSourceCreateWithData(image as CFData,nil), let cg=CGImageSourceCreateImageAtIndex(src,0,nil) else { throw RenderError(message:"无法解码关键帧") }
                        let png=RIFEStudioEngine.png(cg)
                        guard !png.isEmpty else { throw RenderError(message:"关键帧转换失败") }
                        if first == nil { first=png }
                        result.append(png); bytes += u+d; completed=i+1
                        previous=Self.jpeg(image) ?? previous
                    }
                    warnings=FrameQualityCheck.inspect(result,loop:cyclic)
                } else {
                    message="正在生成动作宫格…"
                    let (image,u,d)=try await CloudKeyframeAPI.generate(key:k,model:m,prompt:p,layout:l,highResolution:h,reference:ref,outputFormat:format,compression:q)
                    try Task.checkCancellation()
                    let split=try RIFEStudioEngine.split(image,grid:l)
                    warnings=FrameQualityCheck.inspect(split,loop:cyclic)
                    result=[image]; bytes=u+d; completed=1
                }
                message="生成完成，请检查关键帧后导入。"
            } catch { message=Task.isCancelled ? "已取消；已提交请求仍可能计费" : error.localizedDescription }
            busy=false
        }
    }
}


// MARK: - v1 production workflow
enum MotionContinuity {
    static func rules(action:String,hand:String,amplitude:String)->String {
        let base="No mirroring, camera cuts, identity drift, changes of grip or hand swaps. Keep background and idle limbs fixed. Motion amplitude: \(amplitude); all changes gradual."
        let lower=action.lowercased()
        if lower.contains("brush") || lower.contains("tooth") || action.contains("刷牙") {
            return base+" The active child uses the anatomical \(hand) hand in EVERY frame, including the start. Never transfer the toothbrush, never change the brush handle or its grip. Keep elbow anchored, brush the same small patch of teeth with tiny wrist strokes. Do not cross the face or switch sides."
        }
        return base
    }
}
enum StoryKeychain {
    static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.storybloom.editor.openai",kSecAttrAccount as String:"api-key"] }
    static func read()->String {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var item:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess,let data=item as? Data else { return "" }
        return String(data:data,encoding:.utf8) ?? ""
    }
    static func save(_ value:String)->Bool {
        let value=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.hasPrefix("sk-") else { return false }
        let data=Data(value.utf8), attrs=[kSecValueData as String:data]
        let result=SecItemUpdate(query as CFDictionary,attrs as CFDictionary)
        if result==errSecSuccess { return true }
        guard result==errSecItemNotFound else { return false }
        var q=query; q[kSecValueData as String]=data
        return SecItemAdd(q as CFDictionary,nil)==errSecSuccess
    }
    static func remove() { SecItemDelete(query as CFDictionary) }
}
struct SemanticWarnings: Decodable { let warnings:[String] }
struct FrameRepairReview: Decodable {
    struct Finding: Decodable { let frame:Int; let reason:String; let instruction:String; let confidence:Double }
    let findings:[Finding]
}
enum StoryTextAPI {
    static func request(key:String,model:String,prompt:String,images:[Data]=[]) async throws ->Data {
        guard key.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("sk-") else { throw RenderError(message:"请输入有效 API Key") }
        var content:[[String:Any]]=[["type":"input_text","text":prompt+"\nReturn a valid JSON object only."]]
        for image in images.prefix(12) {
            guard let src=CGImageSourceCreateWithData(image as CFData,nil),let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:512,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary),let jpg=NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.8]) else { continue }
            content.append(["type":"input_image","image_url":"data:image/jpeg;base64,"+jpg.base64EncodedString(),"detail":"low"])
        }
        var req=URLRequest(url:URL(string:"https://api.openai.com/v1/responses")!)
        req.httpMethod="POST"; req.timeoutInterval=180
        req.setValue("Bearer "+key.trimmingCharacters(in:.whitespacesAndNewlines),forHTTPHeaderField:"Authorization")
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody=try JSONSerialization.data(withJSONObject:["model":model,"input":[["role":"user","content":content]],"text":["format":["type":"json_object"]],"store":false])
        let (data,response)=try await URLSession.shared.data(for:req)
        let root=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        guard let http=response as? HTTPURLResponse else { throw RenderError(message:"未收到有效 HTTP 响应") }
        guard (200..<300).contains(http.statusCode) else {
            let detail=(root?["error"] as? [String:Any])?["message"] as? String ?? "请检查网络、权限及额度"
            let hint: String
            switch http.statusCode {
            case 401: hint="API Key 无效或已过期"
            case 403: hint="请确认密钥具有 Responses Request 权限"
            case 429: hint="请检查 API 余额或请求频率"
            default: hint="Responses 请求失败"
            }
            throw RenderError(message:"HTTP \(http.statusCode) · \(hint)：\(detail)")
        }
        guard root?["status"] as? String == "completed",let outputs=root?["output"] as? [[String:Any]] else { throw RenderError(message:"模型没有完成输出") }
        let text=outputs.flatMap { ($0["content"] as? [[String:Any]]) ?? [] }.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw RenderError(message:"模型未返回有效 JSON") }
        return Data(text.utf8)
    }
}
struct ProductionShot: Codable,Identifiable,Sendable {
    var id=UUID()
    var title:String
    var visual:String
    var action:String
    var english:String
    var chinese:String
    var seconds:Double
    var engine:String? = nil
    var actorID:String? = nil
    var backgroundName:String? = nil
    enum CodingKeys:String,CodingKey { case id,title,visual,action,english,chinese,seconds,engine,actorID,backgroundName }
    init(from decoder:Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        id=try c.decodeIfPresent(UUID.self,forKey:.id) ?? UUID()
        title=try c.decode(String.self,forKey:.title)
        visual=try c.decode(String.self,forKey:.visual)
        action=try c.decode(String.self,forKey:.action)
        english=try c.decode(String.self,forKey:.english)
        chinese=try c.decode(String.self,forKey:.chinese)
        seconds=try c.decode(Double.self,forKey:.seconds)
        engine=try c.decodeIfPresent(String.self,forKey:.engine)
        actorID=try c.decodeIfPresent(String.self,forKey:.actorID)
        backgroundName=try c.decodeIfPresent(String.self,forKey:.backgroundName)
    }
}
struct ProductionPlan: Codable,Sendable { var shots:[ProductionShot]; var cast:[BloomCastMember]? = nil }
struct CachedStoryClip: Codable,Sendable { let video:Data; let poster:Data; let duration:Double }
enum ProductionCache {
    static func key(_ description:String,reference:Data?)->String {
        var data=Data(description.utf8)
        if let reference { data.append(reference) }
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    static func directory() throws ->URL {
        let folder=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("StoryBloom/AnimationCache",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder
    }
    static func read(_ key:String)->CachedStoryClip? {
        guard let dir=try? directory(),let data=try? Data(contentsOf:dir.appendingPathComponent(key+".json")) else { return nil }
        return try? JSONDecoder().decode(CachedStoryClip.self,from:data)
    }
    static func write(_ clip:CachedStoryClip,key:String) throws {
        let data=try JSONEncoder().encode(clip)
        try data.write(to:directory().appendingPathComponent(key+".json"),options:.atomic)
    }
}
struct ProductionWorkbench: View {
    let draftID:UUID
    let apply:([Scene])->Void
    @State private var title="未命名绘本"
    @State private var loaded=false
    @State private var saveState="尚未保存"
    @State private var lastMoviePath:String?
    @State private var saveTask:Task<Void,Never>?
    @State private var storageBlocked=false
    @State private var preset:BloomProductionQuality = .storybook
    @State private var canvas="9:16"
    @State private var fillCanvas=true
    @State private var softTransitions=false
    @State private var framingMode="背景延展"
    @State private var stabilizeFrames=true
    @State private var hybridEnabled=true
    @State private var singlePreview=false
    @State private var tempPreviewURL:URL?
    @State private var remakeID:UUID?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("storybloom.character") private var character="A little girl in pink pajamas, twin braids and flower hair clips, and a little boy with short hair in blue pajamas."
    @AppStorage("storybloom.style") private var style="Detailed watercolor children's picture book, soft pastel colors."
    @AppStorage("storybloom.imageModel") private var imageModel="gpt-image-2"
    @AppStorage("storybloom.imageFormat") private var format="webp"
    @AppStorage("storybloom.imageCompression") private var compression=80
    @AppStorage("storybloom.brushHand") private var hand="right"
    @AppStorage("rife.binary") private var rife=""
    @AppStorage("rife.model") private var rifeModel="rife-v4.6"
    @AppStorage("rife.ffmpeg") private var ffmpeg=""
    @State private var key=StoryKeychain.read()
    @State private var textModel="gpt-4o-mini"
    @State private var story="姐姐和弟弟早上起床，来到洗手间，用牙刷刷牙，漱口，开心地展示干净的牙齿。"
    @State private var desired=6
    @State private var maxRequests=6
    @State private var perRequestCost=""
    @State private var trafficBudget=100.0
    @State private var plan:[ProductionShot]=[]
    @State private var generated:[UUID:Scene]=[:]
    @State private var reference:Data?
    @State private var referenceName=""
    @State private var cast:[BloomCastMember]=[]
    @State private var showCastPicker=false
    @State private var castLibrary:[BloomCastMember]=[]
    @State private var busy=false
    @State private var stage = 0
    @State private var startedAt = Date()
    @State private var showPlanConfirmation = false
    @State private var showProduceConfirmation = false
    @State private var activeShot: UUID?
    @State private var message="先规划分镜，再确认预算并生成。"
    @State private var calls=0
    @State private var bytes=0
    @State private var task:Task<Void,Never>?
    @State private var showMovie=false
    @State private var movieURL:URL?
    @State private var previewProgress=0.0
    @State private var player:AVPlayer?
    var ordered:[Scene] { plan.compactMap { generated[$0.id] } }
    private var engineReady: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath:rife) && fm.isExecutableFile(atPath:ffmpeg) && fm.fileExists(atPath:URL(fileURLWithPath:rife).deletingLastPathComponent().appendingPathComponent(rifeModel).path)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("AI 故事工厂").font(.largeTitle.bold())
            HStack { TextField("绘本名称",text:$title).font(.title3); Spacer(); Text(saveState).font(.caption).foregroundStyle(storageBlocked ? Color.orange : Color.secondary) }.disabled(busy)
            steps
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    switch stage {
                    case 0: storyPane
                    case 1: reviewPane
                    default: productionPane
                    }
                }.padding(4).frame(maxWidth:.infinity,alignment:.leading)
            }
            statusPane
            Divider()
            footer
        }.padding(24).frame(minWidth:840,idealWidth:900,minHeight:660,idealHeight:730)
        .onAppear { if ffmpeg.isEmpty { ffmpeg=RIFEStudioEngine.locateFFmpeg() }; restoreDraft() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in _ = checkpoint() }
        .onDisappear { task?.cancel(); saveTask?.cancel(); _ = checkpoint(); cleanMovie() }
        .onChange(of: draftFingerprint) { _ in scheduleCheckpoint() }
        .sheet(isPresented:$showCastPicker) {
            BloomCastPicker(initial:cast) { selected in
                cast=selected; plan=[]; generated=[:]; stage=0; lastMoviePath=nil
                _ = checkpoint()
                message="已选择 \(selected.count) 个固定角色，请重新规划分镜"
                showCastPicker=false
            }
        }
        .confirmationDialog("生成双语分镜？",isPresented:$showPlanConfirmation,titleVisibility:.visible) {
            Button("确认并规划",action:makePlan)
            Button("取消",role:.cancel) { message="已取消分镜规划" }
        } message: { Text("将调用一次 Responses API，可能产生费用。") }
        .confirmationDialog("开始制作动画？",isPresented:$showProduceConfirmation,titleVisibility:.visible) {
            Button("确认制作",action:produce)
            Button("取消",role:.cancel) { message="已取消制作" }
        } message: { Text("本轮最多 \(maxRequests) 次图片请求，缓存命中无需重复出图。") }
        .sheet(isPresented:$showMovie,onDismiss:cleanMovie) {
            VStack(spacing:12) {
                if let player { VideoPlayer(player:player).frame(width:400,height:560) }
                if let movieURL {
                    Text(movieURL.path).font(.caption).textSelection(.enabled).lineLimit(2)
                    HStack {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([movieURL]) }
                        Button("另存为 MP4") { saveMovieCopy(movieURL) }.buttonStyle(.borderedProminent)
                        Button("关闭") { showMovie=false }
                    }
                }
            }.padding()
        }
    }
    private var steps: some View {
        HStack(spacing:10) {
            ForEach(0..<3) { index in
                Button {
                    stage=index
                } label: {
                    HStack {
                        Image(systemName:stage>index ? "checkmark.circle.fill" : "\(index+1).circle.fill")
                        Text(["输入故事","确认分镜","制作动画"][index]).font(.headline)
                        Spacer()
                    }.padding(12).background(stage==index ? Color.pink.opacity(0.16) : Color.secondary.opacity(0.07)).cornerRadius(10)
                }.buttonStyle(.plain).disabled(busy || (index>0 && plan.isEmpty))
            }
        }
    }
    private var storyPane: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("1. 你想讲一个什么故事？").font(.title2.bold())
            TextEditor(text:$story).font(.body).frame(height:140).padding(8).background(Color.secondary.opacity(0.06)).cornerRadius(10)
            Stepper("计划分镜：\(desired) 幕",value:$desired,in:2...60)
            Text("AI 将自动生成每幕画面、动作、英文短句和中文翻译。").font(.caption).foregroundStyle(.secondary)
            GroupBox("角色和画风") {
                VStack(alignment:.leading,spacing:10) {
                    if cast.isEmpty { TextField("角色描述",text:$character) }
                    castPane
                    TextField("画风",text:$style)
                    HStack {
                        if let reference,let image=NSImage(data:reference) { Image(nsImage:image).resizable().scaledToFit().frame(width:72,height:72) }
                        Button("临时场景参考图",action:pickReference)
                        Text(referenceName.isEmpty ? "可选" : referenceName).font(.caption)
                    }
                }.padding(8)
            }
            DisclosureGroup("AI 服务设置") {
                VStack(alignment:.leading,spacing:8) {
                    SecureField("OpenAI API Key",text:$key)
                    Button("保存密钥") { message=StoryKeychain.save(key) ? "已安全保存" : "密钥保存失败" }
                    TextField("故事规划模型",text:$textModel)
                    TextField("图片模型",text:$imageModel)
                }.padding(8)
            }
            if key.isEmpty { Label("尚未设置 API Key，请展开 AI 服务设置。",systemImage:"exclamationmark.circle").foregroundStyle(.orange) }
            Button("导入已有分镜计划",action:importPlan)
        }.disabled(busy)
    }
    private var castPane: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("本集固定角色").font(.headline)
                Spacer()
                Button("从素材库选择") { showCastPicker=true }
            }
            if cast.isEmpty { Text("未选择固定角色；可使用文字描述临时生成。").font(.caption).foregroundStyle(.secondary) }
            else {
                ScrollView(.horizontal) {
                    HStack(spacing:10) {
                        ForEach(cast) { member in
                            VStack {
                                if let image=NSImage(data:member.image) { Image(nsImage:image).resizable().scaledToFit().frame(width:80,height:80) }
                                Text(member.name).font(.caption)
                                Text(member.category).font(.caption2).foregroundStyle(.secondary)
                            }.padding(6).background(Color.pink.opacity(0.08)).cornerRadius(8)
                        }
                    }
                }
                Text("角色名称与参考图会用于故事规划和每幕绘图。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var castDescription:String {
        cast.isEmpty ? character : cast.enumerated().map { "Reference \($0.offset+1): \($0.element.name), \($0.element.category), \($0.element.notes)" }.joined(separator:"; ")
    }
    private var reviewPane: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("2. 确认故事分镜").font(.title2.bold())
                Spacer()
                Text("\(plan.count) 幕 · \(Int(plan.reduce(0.0){$0+$1.seconds})) 秒").foregroundStyle(.secondary)
            }
            Text("可以直接修改台词、画面和动作。确认后开始制作，不需要调整技术参数。").font(.caption).foregroundStyle(.secondary)
            ForEach(plan.indices,id:\.self) { i in
                ProductionEditableRow(number:i+1,shot:$plan[i],locked:generated[plan[i].id] != nil || busy,cast:cast)
            }
            Button("保存分镜计划",action:savePlan).disabled(busy)
        }
    }
    private var productionPane: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("3. 自动制作动画").font(.title2.bold())
            ProgressView(value:Double(generated.count),total:Double(max(1,plan.count)))
            Text("已完成 \(generated.count) / \(plan.count) 幕")
            if !engineReady {
                Label("本地引擎未配置完成。请展开下面的设置检查。",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            hybridPane
            qualityPane
            GroupBox("本轮制作预算") {
                VStack(alignment:.leading,spacing:8) {
                    Stepper("最多图片请求：\(maxRequests) 次",value:$maxRequests,in:1...720)
                    TextField("每次图片预估费用（美元，可选）",text:$perRequestCost)
                    if let cost=Double(perRequestCost),cost.isFinite,cost>=0 { Text("图片预算约 $\(cost*Double(maxRequests),specifier:"%.2f")").font(.caption) }
                    Text("流量预算：\(Int(trafficBudget)) MB（软限制）")
                    Slider(value:$trafficBudget,in:10...1000,step:10)
                }.padding(8).disabled(busy)
            }
            DisclosureGroup("本地引擎与高级设置") {
                VStack(alignment:.leading,spacing:8) {
                    TextField("RIFE 程序",text:$rife)
                    TextField("RIFE 模型",text:$rifeModel)
                    TextField("FFmpeg",text:$ffmpeg)
                    Button("自动查找 FFmpeg") { ffmpeg=RIFEStudioEngine.locateFFmpeg() }
                    Picker("刷牙用手",selection:$hand) { Text("右手").tag("right"); Text("左手").tag("left") }
                }.padding(8).disabled(busy)
            }
            ForEach(Array(plan.enumerated()),id:\.element.id) { entry in
                HStack(alignment:.top) {
                    VStack(alignment:.leading) {
                        ProductionShotRow(number:entry.offset+1,shot:entry.element,scene:generated[entry.element.id])
                        if let scene=generated[entry.element.id] {
                            let notes=BloomDraftStore.readQualityNotes(entry.element.id,draftID:draftID)
                            if !notes.isEmpty {
                                DisclosureGroup("质量检查 · \(notes.count) 项提示") {
                                    ForEach(Array(notes.enumerated()),id:\.offset) { note in Text(note.element).font(.caption).foregroundStyle(.orange) }
                                }
                            }
                            HStack {
                                Button("预览本幕") { previewShot(scene) }
                                Button("本地稳像") { optimizeShot(scene,shotID:entry.element.id) }
                                Button("重新制作本幕") { confirmRemake(entry.element.id) }
                            }.disabled(busy)
                        }
                    }
                    if activeShot == entry.element.id && busy { ProgressView().controlSize(.small) }
                }
            }
            Text("本轮图片请求 \(calls)/\(maxRequests) · 已统计正文 \(Double(bytes)/1_000_000,specifier:"%.2f") MB").font(.caption)
        }
    }
    private var hybridPane:some View {
        GroupBox("动画引擎") {
            VStack(alignment:.leading,spacing:8) {
                Toggle("自动混合制作（优先复用本地角色）",isOn:$hybridEnabled)
                Text("已绑定角色、已选背景及单人标准动作可走本地骨骼引擎；复杂分镜保留 AI＋RIFE。不会调用收费视频 API。").font(.caption).foregroundStyle(.secondary)
                Text("预计本地制作 \(plan.filter{localRecipe($0) != nil}.count)/\(plan.count) 幕").font(.caption)
            }.padding(8).disabled(busy)
        }
    }
    private func localRecipe(_ shot:ProductionShot)->BloomRigRecipe? {
        guard hybridEnabled || shot.engine == "本地骨骼" else { return nil }
        guard shot.engine != "AI＋RIFE",let action=BloomRigAction.detect(shot.action) else { return nil }
        // Never silently substitute a one-actor scene for a multi-actor scene.
        guard let actor=shot.actorID,cast.contains(where:{$0.id==actor}),
              let background=shot.backgroundName,let rig=try? BloomRigStore.read(actor),
              let backdrop=try? BloomRigStore.readBackground(background) else { return nil }
        guard rig.supports(action) else { return nil }
        return BloomRigRecipe(rig:rig,background:backdrop,action:action)
    }
    private var qualityPane:some View {
        GroupBox("制作质量") {
            VStack(alignment:.leading,spacing:10) {
                ForEach(BloomProductionQuality.allCases) { item in
                    Button {
                        preset=item
                        maxRequests=max(1,min(720,estimatedRequests))
                    } label: {
                        HStack {
                            Image(systemName:preset == item ? "checkmark.circle.fill" : "circle").foregroundStyle(.pink)
                            VStack(alignment:.leading,spacing:3) {
                                Text(item.rawValue).font(.headline)
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.padding(10).background(preset == item ? Color.pink.opacity(0.13) : Color.secondary.opacity(0.06)).cornerRadius(8)
                    }.buttonStyle(.plain)
                }
                Text("未完成分镜最多预计 \(estimatedRequests) 次图片请求；复用已保存素材时更少。").font(.caption)
                if preset != .quick { Text("另外每幕尝试一次 AI 视觉审查，另行计费；异常仅提示，不自动重绘。").font(.caption).foregroundStyle(.secondary) }
                Picker("成片比例",selection:$canvas) { Text("9:16 竖屏").tag("9:16"); Text("16:9 横屏").tag("16:9"); Text("1:1 方形").tag("1:1") }
                Picker("画面填充",selection:$framingMode) {
                    Text("背景延展（保留人物）").tag("背景延展")
                    Text("裁切铺满").tag("裁切铺满")
                    Text("完整保留（可能黑边）").tag("完整保留")
                }
                Toggle("本地关键帧稳像",isOn:$stabilizeFrames)
                Text("稳像只修正可信的小幅整体平移，不改变人物设计。").font(.caption).foregroundStyle(.secondary)
                Toggle("柔和淡入淡出",isOn:$softTransitions)
                Text("成片比例、铺满和转场可直接作用于旧动画，无需再次出图。").font(.caption).foregroundStyle(.secondary)
            }.padding(8).disabled(busy)
        }
    }
    private var estimatedRequests:Int {
        let pending=plan.filter{generated[$0.id] == nil}
        return pending.reduce(0) { $0+(localRecipe($1) == nil ? preset.requests(for:$1.action) : 0) }
    }
    private var statusPane: some View {
        HStack(alignment:.top,spacing:10) {
            if busy { ProgressView().controlSize(.small) }
            VStack(alignment:.leading,spacing:5) {
                Text(message).font(.callout).textSelection(.enabled)
                if busy {
                    if previewProgress > 0 { ProgressView(value:previewProgress) }
                    TimelineView(.periodic(from:.now,by:1)) { context in
                        Text("已运行 \(max(0,Int(context.date.timeIntervalSince(startedAt)))) 秒").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if busy { Button("取消当前任务") { task?.cancel(); message="正在取消…" } }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(Color.secondary.opacity(0.08)).cornerRadius(10)
    }
    private var footer: some View {
        HStack {
            Button("保存并关闭") { task?.cancel(); if checkpoint() { dismiss() } }
            if storageBlocked { Button("重试保存") { _ = checkpoint() } }
            if stage>0 { Button("上一步") { stage-=1 }.disabled(busy) }
            Spacer()
            if stage==0 {
                Button("AI 规划分镜") { showPlanConfirmation=true }.buttonStyle(.borderedProminent).disabled(busy || key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || story.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            } else if stage==1 {
                Button("确认分镜，下一步") { stage=2 }.buttonStyle(.borderedProminent).disabled(busy || plan.isEmpty)
            } else {
                Button("开始制作 / 继续") { showProduceConfirmation=true }.buttonStyle(.borderedProminent).disabled(busy || plan.isEmpty || ordered.count==plan.count )
                Button("生成并保存成片",action:preview).disabled(busy || ordered.isEmpty)
                Button("导入已完成分镜") { if checkpoint() { apply(ordered); dismiss() } }.disabled(busy || ordered.isEmpty)
            }
        }
    }

    private var draftSnapshot:BloomDraft {
        BloomDraft(id:draftID,title:title,story:story,desired:desired,stage:stage,plan:plan,cast:cast,reference:reference,referenceName:referenceName,character:character,style:style,hand:hand,imageModel:imageModel,textModel:textModel,format:format,compression:compression,maxRequests:maxRequests,trafficBudget:trafficBudget,completedIDs:Array(generated.keys).sorted{$0.uuidString<$1.uuidString},moviePath:lastMoviePath,updated:Date(timeIntervalSince1970:0),qualityPreset:preset.rawValue,canvas:canvas,fillCanvas:fillCanvas,softTransitions:softTransitions,framingMode:framingMode,stabilizeFrames:stabilizeFrames,hybridEnabled:hybridEnabled)
    }
    private var draftFingerprint:String {
        let encoder=JSONEncoder(); encoder.outputFormatting=[.sortedKeys]
        let data=(try? encoder.encode(draftSnapshot)) ?? Data()
        return SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private func scheduleCheckpoint() {
        guard loaded else { return }
        saveTask?.cancel()
        saveTask=Task {
            do { try await Task.sleep(nanoseconds:500_000_000); _ = checkpoint() } catch {}
        }
    }
    @discardableResult private func checkpoint()->Bool {
        guard loaded else { return false }
        do {
            var draft=draftSnapshot; draft.updated=Date()
            // Save each completed asset separately before publishing its manifest.
            for (id,scene) in generated { try BloomDraftStore.writeSceneIfMissing(scene,shotID:id,draftID:draftID) }
            try BloomDraftStore.write(draft)
            saveState="已自动保存 · "+Date().formatted(date:.omitted,time:.standard)
            storageBlocked=false; return true
        } catch { storageBlocked=true; saveState="自动保存失败：\(error.localizedDescription)"; return false }
    }
    private func restoreDraft() {
        guard !loaded else { return }
        if BloomDraftStore.exists(draftID) {
            do {
                let d=try BloomDraftStore.read(draftID)
                title=d.title; story=d.story; desired=d.desired; plan=d.plan; cast=d.cast
                reference=d.reference; referenceName=d.referenceName; character=d.character; style=d.style; hand=d.hand
                imageModel=d.imageModel; textModel=d.textModel; format=d.format; compression=d.compression
                maxRequests=d.maxRequests; trafficBudget=d.trafficBudget; lastMoviePath=d.moviePath
                preset=BloomProductionQuality(rawValue:d.qualityPreset ?? "") ?? .storybook
                canvas=d.canvas ?? "9:16"; fillCanvas=d.fillCanvas ?? true; softTransitions=d.softTransitions ?? false
                framingMode=d.framingMode ?? (fillCanvas ? "背景延展" : "完整保留"); stabilizeFrames=d.stabilizeFrames ?? true; hybridEnabled=d.hybridEnabled ?? true
                generated=[:]
                for shot in plan {
                    if let scene=try? BloomDraftStore.readScene(shot.id,draftID:draftID) { generated[shot.id]=scene }
                }
                stage=plan.isEmpty ? 0 : max(1,min(2,d.stage))
                message="已恢复 \(generated.count)/\(plan.count) 幕，继续制作不会重复生成已完成分镜"
            } catch { storageBlocked=true; saveState="读取项目失败：\(error.localizedDescription)"; message="原项目未覆盖，请关闭并检查文件"; return }
        }
        loaded=true; _ = checkpoint()
    }
    func pickReference() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.image]
        guard p.runModal() == .OK,let url=p.url,let data=try? Data(contentsOf:url),let src=CGImageSourceCreateWithData(data as CFData,nil),let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1024,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { return }
        reference=NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.85]); referenceName=url.lastPathComponent
    }
    func installPlan(_ data:Data) throws {
        let decoded=try JSONDecoder().decode(ProductionPlan.self,from:data)
        guard (1...60).contains(decoded.shots.count),decoded.shots.allSatisfy({$0.seconds.isFinite && (2...20).contains($0.seconds) && !$0.visual.isEmpty}) else { throw RenderError(message:"分镜数量、内容或时长无效（1–60幕，每幕2–20秒）") }
        if let savedCast=decoded.cast { cast=savedCast }; plan=decoded.shots; generated=[:]; stage=1; maxRequests=min(720,max(1,plan.reduce(0){$0+preset.requests(for:$1.action)}))
        lastMoviePath=nil
        message="已规划 \(plan.count) 幕，请确认后批量生成"
        _ = checkpoint()
    }
    func importPlan() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.json]
        if p.runModal() == .OK,let url=p.url { do { try installPlan(Data(contentsOf:url)) } catch { message=error.localizedDescription } }
    }
    func savePlan() {
        let p=NSSavePanel(); p.allowedContentTypes=[.json]; p.nameFieldStringValue="StoryBloom-分镜计划.json"
        guard p.runModal() == .OK,let url=p.url else { return }
        do { let encoder=JSONEncoder(); encoder.outputFormatting=[.prettyPrinted,.sortedKeys]; try encoder.encode(ProductionPlan(shots:plan,cast:cast)).write(to:url,options:.atomic); message="分镜计划已保存，可重新导入并复用缓存" } catch { message=error.localizedDescription }
    }
    func makePlan() {
        let k=key,m=textModel,storyText=story,n=desired,c=castDescription,castImages=cast.map { $0.image }
        guard !busy, checkpoint() else { return }
        startedAt=Date(); busy=true; message="正在连接 OpenAI，规划双语分镜…"
        task=Task {
            defer { busy=false }
            do {
                let data=try await StoryTextAPI.request(key:k,model:m,prompt:"Create \(n) preschool English learning storyboard scenes from this story: \(storyText). Character continuity: \(c). Use the named reference characters consistently, only include characters relevant to each scene, preserve their visual identities. Return JSON object with shots array; each shot has title, visual, action, english, chinese (all strings), seconds (number between 2 and 20). Simple short natural English dialogue and accurate Chinese. One action per shot, same hand for props, small incremental motion, no camera cuts within shot.",images:castImages)
                try Task.checkCancellation(); try installPlan(data)
            } catch { message=Task.isCancelled ? "已取消" : error.localizedDescription }
        }
    }
    func produce() {
        let limit=maxRequests, budget=trafficBudget*1_000_000
        guard !busy, checkpoint() else { return }
        let pending=plan.filter { shot in remakeID == nil ? generated[shot.id] == nil : shot.id == remakeID }
        let needsCloud=pending.contains{localRecipe($0) == nil}
        if needsCloud && (!engineReady || key.isEmpty) { message="AI＋RIFE 分镜需要 API Key、本地引擎；本地骨骼分镜需完整角色与背景"; remakeID=nil; return }
        guard FileManager.default.isExecutableFile(atPath:ffmpeg) else { message="请配置 FFmpeg"; remakeID=nil; return }
        let snapshot=plan,k=key,m=imageModel,c=castDescription,sty=style,fmt=format,q=compression,ref=reference,rb=rife,rm=rifeModel,ff=ffmpeg,selectedHand=hand
        let selectedPreset=preset, selectedCanvas=canvas, reviewModel=textModel, shouldStabilize=stabilizeFrames
        let fixedRefs=cast.map { $0.image }
        let allRefs=fixedRefs + (ref.map { [$0] } ?? [])
        let combinedRef=allRefs.reduce(into:Data()) { data,image in data.append(Data(SHA256.hash(data:image))) }
        calls=0; bytes=0; startedAt=Date(); busy=true; message="正在准备动画制作…"
        task=Task {
            defer { busy=false; activeShot=nil; remakeID=nil }
            do {
                for shot in snapshot {
                    try Task.checkCancellation()
                    if let remakeID, remakeID != shot.id { continue }
                    if generated[shot.id] != nil && remakeID == nil { continue }
                    activeShot=shot.id
                    if let recipe=localRecipe(shot) {
                        message="\(shot.title) · 本地骨骼动画（无 API 请求）"
                        let result=try await BloomRigRenderer.render(recipe:recipe,canvas:selectedCanvas,seconds:shot.seconds,ffmpeg:ff,report:{ value in await MainActor.run { message=shot.title+" · "+value } })
                        try Task.checkCancellation()
                        var scene=Scene(image:result.poster,name:shot.title,english:shot.english,chinese:shot.chinese,duration:result.duration,motion:.still)
                        scene.videoData=result.video; scene.videoDuration=result.duration; scene.id=shot.id; scene.engineName="本地骨骼"
                        if remakeID != nil { try BloomDraftStore.replaceScene(scene,shotID:shot.id,draftID:draftID) }
                        generated[shot.id]=scene; lastMoviePath=nil
                        guard checkpoint() else { message="本地动画已生成，但保存失败"; return }
                        continue
                    }
                    if shot.engine == "本地骨骼" { throw RenderError(message:"\(shot.title)：缺少匹配的角色骨骼、背景或动作，请返回确认分镜；不会自动付费降级。") }
                    let layout=selectedCanvas == "9:16" && selectedPreset != .premium ? (selectedPreset == .quick ? RIFEGrid.six : .nine) : selectedPreset.grid(for:shot.action)
                    let frameCount=selectedPreset == .premium ? 9 : layout.columns*layout.rows
                    let beats=MotionBeatPlanner.beats(action:shot.action,count:frameCount,partner:"",loop:false)
                    let prompt="Create one \(layout.columns)-column \(layout.rows)-row contact sheet of full sequential images, equal dimensions, no gutters. Compose each image for a \(selectedCanvas) final canvas; keep all characters and important props in the central safe area. Characters: \(c). The numbered reference images show fixed character identities, not the desired scene composition. Keep their species, face, colors, clothing and proportions. Draw only the characters called for in this scene; do not copy the reference background or add the remaining cast. Style: \(sty). Scene: \(shot.visual). Action: \(shot.action). \(MotionContinuity.rules(action:shot.action,hand:selectedHand,amplitude:"small")). Timing: \(beats.joined(separator:"; ")). Fixed camera, lighting, background, consistent props. Each cell a complete scene."
                    let cacheKey=ProductionCache.key("v26|\(shouldStabilize)|\(selectedPreset.rawValue)|\(selectedCanvas)|\(m)|\(fmt)|\(q)|\(rm)|\(shot.seconds)|"+prompt,reference:combinedRef)
                    var clip:CachedStoryClip
                    let workKey = remakeID == nil ? cacheKey : cacheKey+"-"+shot.id.uuidString+"-"+UUID().uuidString
                    if remakeID == nil,let cached=ProductionCache.read(cacheKey) { clip=cached; message="复用素材：\(shot.title)" }
                    else {
                        var frames:[Data]=[]
                        if selectedPreset == .premium {
                            for (index,beat) in beats.enumerated() {
                                try Task.checkCancellation()
                                let frameKey=workKey+"-frame-"+String(index)
                                let image:Data
                                if let saved=try? BloomDraftStore.readSource(frameKey,draftID:draftID) { image=saved }
                                else {
                                    guard calls<limit,Double(bytes)<budget else { message="达到本轮预算，已保存关键帧，下次可继续"; return }
                                    calls+=1; message="\(shot.title) · 高清关键帧 \(index+1)/\(frameCount)"
                                    var refs=allRefs
                                    if let last=frames.last,let jpeg=BloomQualityImage.jpeg(last) { refs.insert(jpeg,at:0) }
                                    let instruction="Create ONE full illustration in the requested \(selectedCanvas) orientation, not a grid. No letterbox, no black borders. Characters: \(c). Style: \(sty). Scene: \(shot.visual). \(MotionContinuity.rules(action:shot.action,hand:selectedHand,amplitude:"small")). Pose \(index+1)/\(frameCount): \(beat). Preserve camera, background, identity and props. If previous pose is provided as the first image, modify only the intended pose. Keep important subjects in central safe area for \(selectedCanvas)."
                                    let (data,u,d)=try await CloudKeyframeAPI.generate(key:k,model:m,prompt:instruction,layout:layout,highResolution:false,reference:refs.first,outputFormat:fmt,compression:q,singleFrame:true,additionalReferences:Array(refs.dropFirst()),canvas:selectedCanvas)
                                    image=data; bytes+=u+d
                                    try BloomDraftStore.writeSource(image,key:frameKey,draftID:draftID)
                                }
                                guard let src=CGImageSourceCreateWithData(image as CFData,nil),let cg=CGImageSourceCreateImageAtIndex(src,0,nil) else { throw RenderError(message:"关键帧解码失败") }
                                let png=RIFEStudioEngine.png(cg)
                                guard !png.isEmpty else { throw RenderError(message:"关键帧编码失败") }
                                frames.append(png)
                            }
                        } else {
                            let image:Data
                            if let saved=try? BloomDraftStore.readSource(workKey,draftID:draftID) { image=saved; message="复用已保存的关键帧：\(shot.title)" }
                            else {
                                guard calls<limit,Double(bytes)<budget else { message="已达到本轮预算，保留已完成分镜，可继续下一轮"; return }
                                calls+=1; message="正在出图：\(shot.title)"
                                let (data,u,d)=try await CloudKeyframeAPI.generate(key:k,model:m,prompt:prompt,layout:layout,highResolution:false,reference:allRefs.first,outputFormat:fmt,compression:q,additionalReferences:Array(allRefs.dropFirst()),canvas:selectedCanvas)
                                image=data; bytes+=u+d
                                try BloomDraftStore.writeSource(image,key:workKey,draftID:draftID)
                            }
                            frames=try RIFEStudioEngine.split(image,grid:layout)
                        }
                        try Task.checkCancellation()
                        if selectedPreset != .quick {
                            message="\(shot.title) · 检查动作连续性"
                            let local=FrameQualityCheck.inspect(frames,loop:false)
                            var notes=local
                            do {
                                let data=try await StoryTextAPI.request(key:k,model:reviewModel,prompt:"Review these ordered frames for hand switching, mirroring, identity changes, background drift and abrupt motion. Return JSON with warnings array of short Chinese strings. Report only observable issues.",images:frames)
                                let review=try JSONDecoder().decode(SemanticWarnings.self,from:data)
                                notes += review.warnings
                            } catch {
                                if Task.isCancelled { throw CancellationError() }
                                notes.append("AI 审查未完成：\(error.localizedDescription)")
                            }
                            try BloomDraftStore.writeQualityNotes(notes,shotID:shot.id,draftID:draftID)
                        }
                        if shouldStabilize {
                            message="\(shot.title) · 本地关键帧对齐"
                            frames=try await Task.detached(priority:.userInitiated) { try BloomFrameTools.align(frames) }.value
                        }
                        let result=try await RIFEStudioEngine.run(frames:frames,rife:rb,model:rm,ffmpeg:ff,duration:shot.seconds,fps:30,loop:false,name:shot.title,quality:.hd,enhance:false) { stage in
                            await MainActor.run { message=shot.title+" · "+stage }
                        }
                        clip=CachedStoryClip(video:result.video,poster:result.poster,duration:result.duration)
                        if remakeID == nil { try? ProductionCache.write(clip,key:cacheKey) }
                    }
                    var scene=Scene(image:clip.poster,name:shot.title,english:shot.english,chinese:shot.chinese,duration:clip.duration,motion:.still)
                    scene.videoData=clip.video; scene.videoDuration=clip.duration
                    scene.id=shot.id; scene.engineName="AI＋RIFE"
                    if remakeID != nil { try BloomDraftStore.replaceScene(scene,shotID:shot.id,draftID:draftID) }
                    generated[shot.id]=scene
                    lastMoviePath=nil
                    guard checkpoint() else { message="分镜已生成，但项目写入失败；请释放空间后重试保存。"; return }
                }
                message=remakeID == nil ? "全部分镜完成，可预览或导入主编辑器。" : "单幕重新制作完成，其他分镜保持不变。"
            } catch { message=Task.isCancelled ? "已取消，保留已完成分镜" : "制作失败，已完成分镜仍保留：\(error.localizedDescription)" }
        }
    }
    func confirmRemake(_ id:UUID) {
        guard !busy,let shot=plan.first(where:{$0.id==id}) else { return }
        let alert=NSAlert(); alert.messageText="重新制作「\(shot.title)」？"
        alert.informativeText="预计最多 \(preset.requests(for:shot.action)) 次图片请求；成功后替换该幕，失败保留原动画。"
        alert.addButton(withTitle:"重新制作"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        remakeID=id; produce()
    }
    func optimizeShot(_ scene:Scene,shotID:UUID) {
        guard !busy,let data=scene.videoData else { return }
        guard FileManager.default.isExecutableFile(atPath:ffmpeg) else { message="请先配置 FFmpeg"; return }
        let binary=ffmpeg
        busy=true; startedAt=Date(); message="正在本地稳像，不调用 AI…"
        task=Task {
            defer { busy=false }
            do {
                let improved=try await BloomFrameTools.stabilizeVideo(data,ffmpeg:binary)
                try Task.checkCancellation()
                var updated=scene; updated.videoData=improved
                try BloomDraftStore.replaceScene(updated,shotID:shotID,draftID:draftID)
                generated[shotID]=updated; lastMoviePath=nil
                _ = checkpoint(); message="本地稳像完成，可预览比较。"
            } catch { message=Task.isCancelled ? "已取消，原动画保留" : "稳像失败，原动画保留：\(error.localizedDescription)" }
        }
    }
    func previewShot(_ scene:Scene) {
        guard !busy,let data=scene.videoData else { return }
        cleanMovie()
        do {
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("StoryBloom-Shot-"+UUID().uuidString+".mp4")
            try data.write(to:url,options:.atomic)
            tempPreviewURL=url; movieURL=url; player=AVPlayer(url:url); showMovie=true; player?.play()
        } catch { message=error.localizedDescription }
    }
    func cleanMovie() {
        player?.pause(); player=nil
        if let tempPreviewURL { try? FileManager.default.removeItem(at:tempPreviewURL) }
        tempPreviewURL=nil; movieURL=nil
    }
    func saveMovieCopy(_ source:URL) {
        let panel=NSSavePanel(); panel.allowedContentTypes=[.mpeg4Movie]; panel.nameFieldStringValue=source.lastPathComponent
        guard panel.runModal() == .OK, let target=panel.url, target != source else { return }
        do {
            let fm=FileManager.default
            if fm.fileExists(atPath:target.path) {
                let staging=target.deletingLastPathComponent().appendingPathComponent(".StoryBloom-"+UUID().uuidString+".mp4")
                defer { try? fm.removeItem(at:staging) }
                try fm.copyItem(at:source,to:staging)
                _ = try fm.replaceItemAt(target,withItemAt:staging)
            } else { try fm.copyItem(at:source,to:target) }
            message="已另存：\(target.path)"
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { message="另存失败：\(Renderer.diagnostic(error))" }
    }
    func preview() {
        guard !busy, !ordered.isEmpty else { return }
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.mpeg4Movie]
        panel.nameFieldStringValue="StoryBloom-"+DateFormatter.localizedString(from:Date(),dateStyle:.short,timeStyle:.short).replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")+".mp4"
        panel.directoryURL=FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask).first
        guard panel.runModal() == .OK,let url=panel.url else { message="已取消保存，分镜仍保留"; return }
        cleanMovie()
        let scenes=ordered, outputCanvas=canvas, shouldFill=fillCanvas, transitions=softTransitions, frameMode=framingMode
        startedAt=Date(); busy=true; previewProgress=0; message="正在合成并保存视频…"
        task=Task.detached {
            do {
                try await Renderer.run(scenes,voice:"Samantha",speech:true,output:url,canvas:outputCanvas,fill:shouldFill,storySubtitles:true,softTransitions:transitions,framing:frameMode) { value in
                    DispatchQueue.main.async { previewProgress=value }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    movieURL=url; player=AVPlayer(url:url); showMovie=true; player?.play()
                    busy=false; previewProgress=0; lastMoviePath=url.path; _ = checkpoint(); message="成片已保存：\(url.path)"
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                await MainActor.run {
                    busy=false; previewProgress=0
                    message=Task.isCancelled ? "已取消，分镜仍保留" : "合成失败，分镜仍保留：\(Renderer.diagnostic(error))"
                }
            }
        }
    }
}


private struct ProductionShotRow: View {
    let number: Int
    let shot: ProductionShot
    let scene: Scene?

    private var bilingualText: String {
        "\(shot.english) / \(shot.chinese)"
    }
    private var durationText: String {
        let seconds = String(format: "%.1f", shot.seconds)
        return "\(seconds)秒 · \(shot.action)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(number). \(shot.title)").font(.headline)
                Spacer()
                Text(scene == nil ? "待生成" : "已完成").font(.caption)
            }
            Text(verbatim: shot.visual).font(.caption)
            Text(verbatim: bilingualText).font(.caption).foregroundColor(.secondary)
            Text(verbatim: durationText).font(.caption)
            if let scene, let image = NSImage(data: scene.image) {
                Image(nsImage: image).resizable().scaledToFit().frame(height: 80)
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(8)
    }
}


// MARK: - Product navigation and shared preferences
enum BloomPage: String, CaseIterable, Identifiable {
    case works = "我的作品", create = "开始创作", assets = "素材库", settings = "设置", editor = "视频编辑"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .works: return "folder"
        case .create: return "sparkles"
        case .assets: return "photo.on.rectangle"
        case .settings: return "gearshape"
        case .editor: return "film"
        }
    }
}
struct BloomLaunchCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.pink).frame(width: 54)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08)).cornerRadius(12)
        }.buttonStyle(.plain)
    }
}
struct BloomSettingsPane: View {
    @AppStorage("rife.binary") private var rife = ""
    @AppStorage("rife.model") private var rifeModel = "rife-v4.6"
    @AppStorage("rife.ffmpeg") private var ffmpeg = ""
    @AppStorage("storybloom.imageModel") private var imageModel = "gpt-image-2"
    @AppStorage("storybloom.imageFormat") private var format = "webp"
    @AppStorage("storybloom.imageCompression") private var compression = 80
    @AppStorage("storybloom.defaultFPS") private var fps = 30
    @State private var key = StoryKeychain.read()
    @State private var message = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("设置").font(.largeTitle.bold())
                GroupBox("AI 服务") {
                    VStack(alignment: .leading, spacing: 10) {
                        SecureField("OpenAI API Key", text: $key)
                        HStack {
                            Button("安全保存") { message = StoryKeychain.save(key) ? "已保存到钥匙串" : "保存失败" }
                            Button("清除密钥") { StoryKeychain.remove(); key = ""; message = "已清除" }
                        }
                        TextField("图像模型", text: $imageModel)
                        Text("图片生成需 Images 权限；故事规划与审查需 Responses 权限。").font(.caption)
                    }.padding(8)
                }
                GroupBox("本地动画引擎") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { TextField("RIFE 程序", text: $rife); Button("选择") { if let path = pick() { rife = path } } }
                        TextField("模型目录名称", text: $rifeModel)
                        HStack { TextField("FFmpeg", text: $ffmpeg); Button("选择") { if let path = pick() { ffmpeg = path } }; Button("自动查找") { ffmpeg = RIFEStudioEngine.locateFFmpeg() } }
                        Button("检查配置") {
                            let fm = FileManager.default
                            let model = URL(fileURLWithPath: rife).deletingLastPathComponent().appendingPathComponent(rifeModel)
                            message = fm.isExecutableFile(atPath: rife) && fm.isExecutableFile(atPath: ffmpeg) && fm.fileExists(atPath: model.path) ? "程序与模型路径检查通过" : "请检查 RIFE、模型及 FFmpeg 路径"
                        }
                    }.padding(8)
                }
                BloomStoragePane()
                GroupBox("默认画质与流量") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("快速动画帧率", selection: $fps) { Text("24 FPS").tag(24); Text("30 FPS").tag(30); Text("60 FPS").tag(60) }
                        Picker("服务端格式", selection: $format) { Text("WebP").tag("webp"); Text("JPEG").tag("jpeg") }
                        Picker("压缩质量", selection: $compression) { Text("60 省流").tag(60); Text("80 均衡").tag(80); Text("90 高清").tag(90); Text("100").tag(100) }
                        Text("完整故事目前以 30 FPS 合成，图片压缩不会降低 AI 请求费用。").font(.caption)
                    }.padding(8)
                }
                Text(message).font(.caption)
            }.padding(28).frame(maxWidth: 760, alignment: .leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func pick() -> String? {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

// MARK: - Persistent named character library
struct BloomCastMember: Codable, Identifiable, Sendable {
    var id:String
    var name:String
    var category:String
    var notes:String
    var image:Data
}
private struct BloomCastMetadata: Codable {
    var name:String
    var category:String
    var notes:String
}
enum BloomCastStore {
    static var folder:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("StoryBloom/Characters",isDirectory:true)
    }
    static func read() -> [BloomCastMember] {
        let urls=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        return urls.sorted{$0.lastPathComponent<$1.lastPathComponent}.compactMap { url in
            guard url.pathExtension != "json",let data=try? Data(contentsOf:url),
                  let src=CGImageSourceCreateWithData(data as CFData,nil),
                  let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1024,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary),
                  let jpeg=NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.85]) else { return nil }
            let raw=url.deletingPathExtension().lastPathComponent
            let name=raw.count>37 && UUID(uuidString:String(raw.prefix(36))) != nil ? String(raw.dropFirst(37)) : raw
            let metaURL=url.appendingPathExtension("json")
            let meta=(try? Data(contentsOf:metaURL)).flatMap { try? JSONDecoder().decode(BloomCastMetadata.self,from:$0) }
            return BloomCastMember(id:url.lastPathComponent,name:meta?.name ?? name,category:meta?.category ?? "人物",notes:meta?.notes ?? "",image:jpeg)
        }
    }
    static func save(_ member:BloomCastMember) throws {
        let meta=BloomCastMetadata(name:member.name,category:member.category,notes:member.notes)
        try JSONEncoder().encode(meta).write(to:folder.appendingPathComponent(member.id).appendingPathExtension("json"),options:.atomic)
    }
}
struct BloomAssetsPane: View {
    @State private var members:[BloomCastMember]=[]
    @State private var message=""
    @State private var filter="全部"
    @State private var showBackgrounds=false
    private var visible:[BloomCastMember] { members.filter { filter=="全部" || $0.category==filter } }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Text("角色素材库").font(.largeTitle.bold()); Spacer(); Button("导入角色",action:add).buttonStyle(.borderedProminent) }
            Text("建立固定人物和小动物档案，连载故事中直接选择使用。").foregroundStyle(.secondary)
            Picker("类别",selection:$filter) { ForEach(["全部","人物","动物","其他"],id:\.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:205))],spacing:12) {
                    ForEach(visible) { member in
                        BloomCastEditor(member:member) { updated in
                            do { try BloomCastStore.save(updated); reload(); message="角色档案已保存" } catch { message=error.localizedDescription }
                        }
                    }
                }
            }
            HStack {
                Button("打开角色文件夹") { try? FileManager.default.createDirectory(at:BloomCastStore.folder,withIntermediateDirectories:true); NSWorkspace.shared.open(BloomCastStore.folder) }
                Button("打开动画缓存") { if let url=try? ProductionCache.directory() { NSWorkspace.shared.open(url) } }
                Button("背景素材") { showBackgrounds=true }
                Button("刷新",action:reload)
            }
            Text(message).font(.caption)
        }.padding(28).onAppear(perform:reload)
        .sheet(isPresented:$showBackgrounds) { BloomBackgroundPane() }
    }
    private func reload() { members=BloomCastStore.read() }
    private func add() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.image]; p.allowsMultipleSelection=true
        guard p.runModal() == .OK else { return }
        do {
            try FileManager.default.createDirectory(at:BloomCastStore.folder,withIntermediateDirectories:true)
            for url in p.urls { try FileManager.default.copyItem(at:url,to:BloomCastStore.folder.appendingPathComponent(UUID().uuidString+"-"+url.lastPathComponent)) }
            reload(); message="已导入角色，请填写名字和类别并保存档案"
        } catch { message=error.localizedDescription }
    }
}
private struct BloomCastEditor: View {
    @State var member:BloomCastMember
    let save:(BloomCastMember)->Void
    @State private var showRig=false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let image=NSImage(data:member.image) { Image(nsImage:image).resizable().scaledToFit().frame(height:140).frame(maxWidth:.infinity) }
            TextField("角色名字",text:$member.name)
            Picker("类别",selection:$member.category) { ForEach(["人物","动物","其他"],id:\.self) { Text($0).tag($0) } }
            TextField("外形、性格或固定服装",text:$member.notes)
            Button("保存档案") { save(member) }.disabled(member.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("本地骨骼与动作") { showRig=true }
        }.padding(12).background(Color.secondary.opacity(0.07)).cornerRadius(12)
        .sheet(isPresented:$showRig) { BloomRigEditor(member:member) }
    }
}
private struct BloomCastPicker: View {
    let initial:[BloomCastMember]
    let apply:([BloomCastMember])->Void
    @Environment(\.dismiss) private var dismiss
    @State private var members:[BloomCastMember]=[]
    @State private var selected:Set<String>=[]
    @State private var filter="全部"
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("选择本集角色").font(.title2.bold())
            Text("最多选择6个固定角色，每个角色保留独立参考图。").foregroundStyle(.secondary)
            Picker("类别",selection:$filter) { ForEach(["全部","人物","动物","其他"],id:\.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:130))],spacing:10) {
                    ForEach(members.filter { filter=="全部" || $0.category==filter }) { member in
                        Button {
                            if selected.contains(member.id) { selected.remove(member.id) }
                            else if selected.count<6 { selected.insert(member.id) }
                        } label: {
                            VStack {
                                if let image=NSImage(data:member.image) { Image(nsImage:image).resizable().scaledToFit().frame(height:100) }
                                Text(member.name)
                                Image(systemName:selected.contains(member.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.pink)
                            }.padding(8).frame(maxWidth:.infinity).background(selected.contains(member.id) ? Color.pink.opacity(0.18) : Color.secondary.opacity(0.08)).cornerRadius(10)
                        }.buttonStyle(.plain)
                    }
                }
                if members.isEmpty { Text("素材库尚无角色，请先在主界面导入图片。").foregroundStyle(.secondary) }
            }
            HStack {
                Button("取消") { dismiss() }; Spacer()
                Text("已选 \(selected.count) 个")
                Button("确认角色") { apply(members.filter { selected.contains($0.id) }); dismiss() }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:660,height:510)
        .onAppear {
            members=BloomCastStore.read()
            for member in initial where !members.contains(where:{$0.id==member.id}) { members.append(member) }
            selected=Set(initial.map{$0.id})
        }
    }
}

private struct ProductionEditableRow: View {
    let number:Int
    @Binding var shot:ProductionShot
    let locked:Bool
    var cast:[BloomCastMember] = []
    @State private var expanded=false
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(String(format:"%02d",number)).font(.title2.bold()).foregroundStyle(.pink).frame(width:42)
                TextField("分镜标题",text:$shot.title).font(.headline)
                Spacer()
                Text("\(shot.seconds,specifier:"%.1f") 秒").foregroundStyle(.secondary)
            }
            TextField("英文台词",text:$shot.english)
            TextField("中文字幕",text:$shot.chinese)
            DisclosureGroup("画面与动作",isExpanded:$expanded) {
                VStack(alignment:.leading,spacing:8) {
                    Text("画面").font(.caption)
                    TextEditor(text:$shot.visual).frame(height:60)
                    Text("动作").font(.caption)
                    TextEditor(text:$shot.action).frame(height:60)
                    Slider(value:$shot.seconds,in:2...20,step:0.5)
                    BloomShotEngineFields(shot:$shot,cast:cast)
                }
            }
            if locked { Text("已完成的分镜暂不修改，请重新规划后再制作。").font(.caption).foregroundStyle(.secondary) }
        }.padding(14).background(Color.secondary.opacity(0.07)).cornerRadius(12).disabled(locked)
    }
}


// MARK: - Local storage diagnostics
enum BloomDisk {
    static func available(at url:URL)->Int64? {
        let values=try? url.resourceValues(forKeys:[.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }
    static func format(_ bytes:Int64)->String {
        ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }
    static func require(_ bytes:Int64,at url:URL) throws {
        if let free=available(at:url),free<bytes {
            throw RenderError(message:"磁盘空间不足：可用 \(format(free))，本次预计至少需要 \(format(bytes))。请释放空间或减少动画时长。位置：\(url.path)")
        }
    }
    static func cacheFiles()->[URL] {
        guard let dir=try? ProductionCache.directory() else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isRegularFileKey,.fileSizeKey],options:[.skipsHiddenFiles])) ?? []).filter { url in
            let name=url.deletingPathExtension().lastPathComponent
            return url.pathExtension=="json" && name.count==64 && name.allSatisfy { $0.isHexDigit } && (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
        }
    }
    static func cacheSize()->Int64 {
        cacheFiles().reduce(Int64(0)) { total,url in total+Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) }
    }
}
private struct BloomStoragePane: View {
    @State private var free:Int64?=nil
    @State private var cached:Int64=0
    @State private var message=""
    var body:some View {
        GroupBox("磁盘空间与动画缓存") {
            VStack(alignment:.leading,spacing:10) {
                Text("本地临时目录可用：\(free.map { BloomDisk.format($0) } ?? "未知")")
                Text("故事动画缓存：\(BloomDisk.format(cached))")
                HStack {
                    Button("刷新",action:refresh)
                    Button("打开缓存文件夹") { if let url=try? ProductionCache.directory() { NSWorkspace.shared.open(url) } }
                    Button("清理动画缓存",role:.destructive,action:clear)
                }
                Text("只清理可重新生成的故事动画缓存，不删除角色素材、已保存项目或成片。清理后再次生成可能产生 API 费用。").font(.caption).foregroundStyle(.secondary)
                Text(message).font(.caption)
            }.padding(8)
        }.onAppear(perform:refresh)
    }
    private func refresh() { free=BloomDisk.available(at:FileManager.default.temporaryDirectory); cached=BloomDisk.cacheSize() }
    private func clear() {
        let alert=NSAlert(); alert.messageText="清理动画缓存？"; alert.informativeText="已保存的作品及角色素材不会删除，但缓存动画需要重新生成。"
        alert.addButton(withTitle:"清理"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var errors=0
        for url in BloomDisk.cacheFiles() { do { try FileManager.default.removeItem(at:url) } catch { errors+=1 } }
        refresh(); message=errors==0 ? "缓存清理完成" : "\(errors) 个缓存文件未能删除"
    }
}


// MARK: - Durable story projects, separate from disposable cache
struct BloomDraft: Codable {
    let id:UUID
    var title:String
    var story:String
    var desired:Int
    var stage:Int
    var plan:[ProductionShot]
    var cast:[BloomCastMember]
    var reference:Data?
    var referenceName:String
    var character:String
    var style:String
    var hand:String
    var imageModel:String
    var textModel:String
    var format:String
    var compression:Int
    var maxRequests:Int
    var trafficBudget:Double
    var completedIDs:[UUID]
    var moviePath:String?
    var updated:Date
    var qualityPreset:String? = nil
    var canvas:String? = nil
    var fillCanvas:Bool? = nil
    var softTransitions:Bool? = nil
    var framingMode:String? = nil
    var stabilizeFrames:Bool? = nil
    var hybridEnabled:Bool? = nil
}
struct BloomDraftSummary:Identifiable {
    let id:UUID
    let title:String
    let completed:Int
    let total:Int
    let moviePath:String?
    let updated:Date
}
enum BloomDraftStore {
    static var root:URL { FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("StoryBloom/Projects",isDirectory:true) }
    static func folder(_ id:UUID)->URL { root.appendingPathComponent(id.uuidString,isDirectory:true) }
    static func prepare(_ id:UUID) throws {
        try FileManager.default.createDirectory(at:folder(id),withIntermediateDirectories:true)
    }
    static func exists(_ id:UUID)->Bool { FileManager.default.fileExists(atPath:folder(id).appendingPathComponent("draft.json").path) }
    static func read(_ id:UUID)throws->BloomDraft {
        try JSONDecoder().decode(BloomDraft.self,from:Data(contentsOf:folder(id).appendingPathComponent("draft.json")))
    }
    static func write(_ draft:BloomDraft)throws {
        try prepare(draft.id)
        try JSONEncoder().encode(draft).write(to:folder(draft.id).appendingPathComponent("draft.json"),options:.atomic)
    }
    static func sceneURL(_ shot:UUID,draftID:UUID)->URL { folder(draftID).appendingPathComponent("scene-"+shot.uuidString+".json") }
    static func writeSceneIfMissing(_ scene:Scene,shotID:UUID,draftID:UUID)throws {
        try prepare(draftID)
        let url=sceneURL(shotID,draftID:draftID)
        if FileManager.default.fileExists(atPath:url.path) { return }
        try JSONEncoder().encode(scene).write(to:url,options:.atomic)
    }
    static func replaceScene(_ scene:Scene,shotID:UUID,draftID:UUID)throws {
        try prepare(draftID)
        try JSONEncoder().encode(scene).write(to:sceneURL(shotID,draftID:draftID),options:.atomic)
    }
    static func writeQualityNotes(_ notes:[String],shotID:UUID,draftID:UUID)throws {
        try prepare(draftID)
        try JSONEncoder().encode(notes).write(to:folder(draftID).appendingPathComponent("quality-"+shotID.uuidString+".json"),options:.atomic)
    }
    static func readQualityNotes(_ shotID:UUID,draftID:UUID)->[String] {
        guard let data=try? Data(contentsOf:folder(draftID).appendingPathComponent("quality-"+shotID.uuidString+".json")) else { return [] }
        return (try? JSONDecoder().decode([String].self,from:data)) ?? []
    }
    static func readScene(_ shot:UUID,draftID:UUID)throws->Scene {
        try JSONDecoder().decode(Scene.self,from:Data(contentsOf:sceneURL(shot,draftID:draftID)))
    }
    static func sourceURL(_ key:String,draftID:UUID)->URL { folder(draftID).appendingPathComponent("source-"+key+".image") }
    static func writeSource(_ data:Data,key:String,draftID:UUID)throws {
        try prepare(draftID); try data.write(to:sourceURL(key,draftID:draftID),options:.atomic)
    }
    static func readSource(_ key:String,draftID:UUID)throws->Data { try Data(contentsOf:sourceURL(key,draftID:draftID)) }
    static func list()->[BloomDraftSummary] {
        let urls=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return urls.compactMap { url -> BloomDraftSummary? in
            guard let id=UUID(uuidString:url.lastPathComponent),let draft=try? read(id) else { return nil }
            let count=draft.plan.filter{FileManager.default.fileExists(atPath:sceneURL($0.id,draftID:id).path)}.count
            return BloomDraftSummary(id:id,title:draft.title,completed:count,total:draft.plan.count,moviePath:draft.moviePath,updated:draft.updated)
        }.sorted{$0.updated>$1.updated}
    }
    static func writeEditor(_ project:Project)throws {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        try JSONEncoder().encode(project).write(to:root.appendingPathComponent("editor-autosave.storybloom"),options:.atomic)
    }
    static func readEditor()throws->Project {
        try JSONDecoder().decode(Project.self,from:Data(contentsOf:root.appendingPathComponent("editor-autosave.storybloom")))
    }
}
private struct BloomRecoveryPane:View {
    let apply:([Scene])->Void
    @Environment(\.dismiss) private var dismiss
    @State private var urls:[URL]=[]
    @State private var selected:Set<URL>=[]
    @State private var message=""
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("恢复历史动画").font(.title2.bold())
            Text("旧缓存只包含动画、封面和时长，可能无法恢复原故事、字幕和顺序。恢复不调用 AI。").foregroundStyle(.secondary)
            List(urls,id:\.self) { url in
                HStack {
                    Toggle("",isOn:Binding(get:{selected.contains(url)},set:{ if $0 { selected.insert(url) } else { selected.remove(url) } })).labelsHidden()
                    VStack(alignment:.leading) {
                        Text(url.deletingPathExtension().lastPathComponent.prefix(12)+"…")
                        Text((try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate)?.formatted() ?? "未知时间").font(.caption)
                    }
                    Spacer()
                    Button("另存 MP4") { saveClip(url) }
                }
            }
            Text(message).font(.caption).textSelection(.enabled)
            HStack {
                Button("关闭") { dismiss() }; Spacer()
                Button("全选") { selected=Set(urls) }
                Button("恢复到视频编辑器") { recover() }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
            }
        }.padding(20).frame(width:700,height:520)
        .onAppear {
            urls=BloomDisk.cacheFiles().sorted {
                let a=(try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b=(try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a<b
            }
        }
    }
    private func decode(_ url:URL)throws->CachedStoryClip {
        let clip=try JSONDecoder().decode(CachedStoryClip.self,from:Data(contentsOf:url))
        guard !clip.video.isEmpty,clip.duration.isFinite,clip.duration>0 else { throw RenderError(message:"缓存视频无效") }
        return clip
    }
    private func saveClip(_ url:URL) {
        do {
            let clip=try decode(url)
            let panel=NSSavePanel(); panel.allowedContentTypes=[.mpeg4Movie]; panel.nameFieldStringValue="Recovered-"+String(url.lastPathComponent.prefix(12))+".mp4"
            guard panel.runModal() == .OK,let target=panel.url else { return }
            try clip.video.write(to:target,options:.atomic)
            NSWorkspace.shared.activateFileViewerSelecting([target]); message="已保存："+target.path
        } catch { message=error.localizedDescription }
    }
    private func recover() {
        do {
            let recovered=try urls.filter{selected.contains($0)}.enumerated().map { index,url -> Scene in
                let clip=try decode(url)
                var scene=Scene(image:clip.poster,name:"恢复动画 \(index+1)",duration:clip.duration,motion:.still)
                scene.videoData=clip.video; scene.videoDuration=clip.duration; return scene
            }
            apply(recovered)
        } catch { message="恢复失败："+error.localizedDescription }
    }
}


// MARK: - Story production quality presets
enum BloomProductionQuality:String,CaseIterable,Identifiable {
    case quick="快速预览", storybook="精美绘本", premium="精品动画"
    var id:String { rawValue }
    var detail:String {
        switch self {
        case .quick: return "6格关键帧 · 每幕1次出图 · 低成本试剧情"
        case .storybook: return "6–12格自适应关键帧 · 每幕1次出图 · 动作连续性审查"
        case .premium: return "9张独立高清关键帧 · 每幕最多9次出图 · 动作连续性审查"
        }
    }
    func grid(for action:String)->RIFEGrid {
        guard self != .quick else { return .six }
        let a=action.lowercased()
        if ["跑","跳","走","run","jump","walk","dance","转身"].contains(where:{a.contains($0)}) { return .twelve }
        if ["刷牙","挥手","吃","brush","wave","eat","wash","洗"].contains(where:{a.contains($0)}) { return .nine }
        return .six
    }
    func requests(for action:String)->Int { self == .premium ? 9 : 1 }
}
enum BloomQualityImage {
    static func jpeg(_ data:Data)->Data? {
        guard let src=CGImageSourceCreateWithData(data as CFData,nil),
              let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1024,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.85])
    }
}


// MARK: - v2.6 conservative local camera stabilization
enum BloomFrameTools {
    static func decode(_ data:Data)->CGImage? {
        guard let src=CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src,0,nil)
    }
    // Match luminance in the outside strips rather than the moving central subject.
    static func signature(_ image:CGImage)->[Double]? {
        let side=96
        var raw=[UInt8](repeating:0,count:side*side)
        let ok=raw.withUnsafeMutableBytes { bytes -> Bool in
            guard let c=CGContext(data:bytes.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
            return true
        }
        return ok ? raw.map { Double($0)/255 } : nil
    }
    static func offset(reference:[Double],moving:[Double])->CGPoint {
        let side=96
        func score(_ dx:Int,_ dy:Int)->Double {
            var sum=0.0, count=0
            for y in stride(from:8,to:88,by:2) {
                for x in stride(from:8,to:88,by:2) where x<24 || x>72 || y<22 || y>74 {
                    let i=y*side+x, j=(y+dy)*side+x+dx
                    let rg=reference[i+1]-reference[i-1]
                    let mg=moving[j+1]-moving[j-1]
                    let rv=reference[i+side]-reference[i-side]
                    let mv=moving[j+side]-moving[j-side]
                    sum += abs(rg-mg)+abs(rv-mv)
                    count += 1
                }
            }
            return sum/Double(max(1,count))
        }
        let base=score(0,0)
        guard base>0.008 else { return .zero }
        var best=base, bx=0,by=0
        for dy in -4...4 {
            for dx in -4...4 {
                let value=score(dx,dy)
                if value<best { best=value; bx=dx; by=dy }
            }
        }
        guard best<base*0.75,abs(bx)<4,abs(by)<4 else { return .zero }
        return CGPoint(x:CGFloat(bx)/96,y:CGFloat(by)/96)
    }
    static func align(_ frames:[Data]) throws ->[Data] {
        guard let first=frames.first.flatMap(decode),let reference=signature(first) else { return frames }
        let images=frames.compactMap(decode)
        guard images.count==frames.count,images.allSatisfy({$0.width==first.width && $0.height==first.height}) else { return frames }
        let shifts=images.map { image in signature(image).map { offset(reference:reference,moving:$0) } ?? .zero }
        let maxX=shifts.map{abs($0.x)}.max() ?? 0
        let maxY=shifts.map{abs($0.y)}.max() ?? 0
        guard max(maxX,maxY)>0 else { return frames }
        // Use one constant crop for the entire shot, avoiding per-frame zoom.
        let w=CGFloat(first.width),h=CGFloat(first.height)
        let zoom=1+2*max(maxX,maxY)+0.025
        return try images.enumerated().map { index,image in
            try Task.checkCancellation()
            guard let c=CGContext(data:nil,width:first.width,height:first.height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return frames[index] }
            c.interpolationQuality = .high
            let dx=shifts[index].x*w*zoom,dy=shifts[index].y*h*zoom
            // Bitmap sample rows run top to bottom; CGContext y runs bottom to top.
            c.draw(image,in:CGRect(x:(w-w*zoom)/2-dx,y:(h-h*zoom)/2+dy,width:w*zoom,height:h*zoom))
            guard let out=c.makeImage() else { return frames[index] }
            let data=RIFEStudioEngine.png(out)
            return data.isEmpty ? frames[index] : data
        }
    }
    static func backdrop(_ image:CGImage,width:Int,height:Int)->CGImage? {
        let width=CGFloat(width),height=CGFloat(height)
        // Stable color extension from the first frame, not a second moving image.
        let ci=CIImage(cgImage:image)
        let context=CIContext(options:[.cacheIntermediates:false])
        let scale=max(width/CGFloat(image.width),height/CGFloat(image.height))
        let scaled=ci.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        let extent=scaled.extent
        let crop=CGRect(x:extent.midX-width/2,y:extent.midY-height/2,width:width,height:height)
        let blurred=scaled.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:45]).cropped(to:crop)
        return context.createCGImage(blurred,from:crop)
    }
    static func stabilizeVideo(_ data:Data,ffmpeg:String) async throws ->Data {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("StoryBloom-Stabilize-"+UUID().uuidString)
        try BloomDisk.require(Int64(data.count)*4+256_000_000,at:fm.temporaryDirectory)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let input=root.appendingPathComponent("input.mp4"),output=root.appendingPathComponent("output.mp4")
        try data.write(to:input)
        // FFmpeg's built-in deshake filter requires no additional downloaded model.
        try await RIFEStudioEngine.command(ffmpeg,args:["-y","-i",input.path,"-vf","deshake=rx=16:ry=16:edge=mirror","-c:v","libx264","-crf","16","-preset","medium","-pix_fmt","yuv420p","-c:a","copy","-movflags","+faststart",output.path],cwd:root,log:root.appendingPathComponent("deshake.log"))
        try Task.checkCancellation()
        let result=try Data(contentsOf:output)
        guard !result.isEmpty else { throw RenderError(message:"稳像视频为空") }
        return result
    }
}


// MARK: - v3 local reusable layered characters
enum BloomRigAction:String,CaseIterable,Identifiable,Codable,Sendable {
    case idle="呼吸", wave="挥手", nod="点头", brush="刷牙", walk="走路", jump="跳跃"
    var id:String { rawValue }
    static func detect(_ text:String)->Self? {
        let t=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        // Exact template names or explicit selection only; never guess complex story actions.
        return allCases.first { $0.rawValue==t } ?? ["idle":.idle,"wave":.wave,"nod":.nod,"brush":.brush,"walk":.walk,"jump":.jump][t]
    }
}
struct BloomRigLayer:Codable,Sendable {
    var image:Data
    var x:Double
    var y:Double
    var width:Double
    var height:Double
    var pivotX:Double
    var pivotY:Double
}
struct BloomRigAsset:Codable,Sendable {
    var actorID:String
    var body:BloomRigLayer
    var head:BloomRigLayer?
    var leftArm:BloomRigLayer?
    var rightArm:BloomRigLayer?
    var leftLeg:BloomRigLayer?
    var rightLeg:BloomRigLayer?
    var revision:UUID=UUID()
    func supports(_ action:BloomRigAction)->Bool {
        switch action {
        case .idle,.jump:return true
        case .wave,.brush:return rightArm != nil
        case .nod:return head != nil
        case .walk:return leftLeg != nil && rightLeg != nil
        }
    }
}
struct BloomRigRecipe:Sendable {
    let rig:BloomRigAsset
    let background:Data
    let action:BloomRigAction
}
enum BloomRigStore {
    static var root:URL { BloomCastStore.folder.deletingLastPathComponent().appendingPathComponent("RigAssets",isDirectory:true) }
    static var backgrounds:URL { root.appendingPathComponent("Backgrounds",isDirectory:true) }
    static func file(_ actor:String)->URL {
        let hash=SHA256.hash(data:Data(actor.utf8)).map { String(format:"%02x",$0) }.joined()
        return root.appendingPathComponent(hash+".json")
    }
    static func read(_ actor:String)throws->BloomRigAsset { try JSONDecoder().decode(BloomRigAsset.self,from:Data(contentsOf:file(actor))) }
    static func write(_ rig:BloomRigAsset)throws {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        try JSONEncoder().encode(rig).write(to:file(rig.actorID),options:.atomic)
    }
    static func names()->[String] {
        ((try? FileManager.default.contentsOfDirectory(at:backgrounds,includingPropertiesForKeys:nil)) ?? []).filter{["png","jpg","jpeg"].contains($0.pathExtension.lowercased())}.map{$0.lastPathComponent}.sorted()
    }
    static func readBackground(_ name:String)throws->Data {
        guard name==URL(fileURLWithPath:name).lastPathComponent,names().contains(name) else { throw RenderError(message:"背景素材不存在") }
        return try Data(contentsOf:backgrounds.appendingPathComponent(name))
    }
}
enum BloomRigRenderer {
    static func render(recipe:BloomRigRecipe,canvas:String,seconds:Double,ffmpeg:String,report:@escaping @Sendable(String) async->Void) async throws->RIFEClipResult {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("StoryBloom-Rig-"+UUID().uuidString,isDirectory:true)
        let width=canvas=="16:9" ? 1280 : 720
        let height=canvas=="9:16" ? 1280 : 720
        let count=max(2,Int(seconds*30))
        let keyData=try JSONEncoder().encode(recipe.rig)
        let key=ProductionCache.key("rig-v3|\(canvas)|\(seconds)|\(recipe.action.rawValue)",reference:keyData+recipe.background)
        if let clip=ProductionCache.read(key) { return RIFEClipResult(video:clip.video,poster:clip.poster,name:recipe.action.rawValue,duration:clip.duration) }
        try BloomDisk.require(Int64(width*height)*Int64(count)*4+128_000_000,at:fm.temporaryDirectory)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        guard let bg=BloomFrameTools.decode(recipe.background),let body=BloomFrameTools.decode(recipe.rig.body.image) else { throw RenderError(message:"背景或身体图层无效") }
        let rig=recipe.rig
        let layers:[(BloomRigLayer,CGImage,String)]=[(rig.leftLeg,"leftLeg"),(rig.rightLeg,"rightLeg"),(Optional(rig.body),"body"),(rig.leftArm,"leftArm"),(rig.rightArm,"rightArm"),(rig.head,"head")].compactMap { item in
            guard let layer=item.0,let image=BloomFrameTools.decode(layer.image) else { return nil }; return (layer,image,item.1)
        }
        guard !layers.isEmpty,body.width>0 else { throw RenderError(message:"图层无法读取") }
        var poster=Data()
        for i in 0..<count {
            try Task.checkCancellation()
            let t=Double(i)/30
            guard let c=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw RenderError(message:"无法创建本地动画画布") }
            let w=CGFloat(width),h=CGFloat(height)
            c.interpolationQuality = .high
            let scale=max(w/CGFloat(bg.width),h/CGFloat(bg.height))
            let bw=CGFloat(bg.width)*scale,bh=CGFloat(bg.height)*scale
            c.draw(bg,in:CGRect(x:(w-bw)/2,y:(h-bh)/2,width:bw,height:bh))
            let unit=min(w,h)*0.72
            let baseX=(w-unit)/2,baseY=(h-unit)/2
            let cycle=sin(t*2*Double.pi)
            var travel=0.0, lift=0.0
            if recipe.action == .walk { travel=0.11*sin(t*0.65); lift=0.009*abs(sin(t*2*Double.pi)) }
            if recipe.action == .jump { lift=0.14*max(0,sin(t*Double.pi)) }
            for (layer,image,name) in layers {
                var angle=0.0
                switch recipe.action {
                case .wave: if name=="rightArm" { angle = 0.24*sin(t*4*Double.pi) }
                case .brush: if name=="rightArm" { angle = 0.055*sin(t*5*Double.pi) }
                case .nod: if name=="head" { angle = 0.065*cycle }
                case .walk:
                    if name=="leftLeg" || name=="rightArm" { angle = 0.24*cycle }
                    if name=="rightLeg" || name=="leftArm" { angle = -0.24*cycle }
                case .idle: if name=="head" { angle = 0.012*cycle }
                case .jump: if name.hasSuffix("Arm") { angle = 0.1*cycle }
                }
                let x=baseX+CGFloat(layer.x+travel)*unit
                let y=baseY+CGFloat(layer.y+lift)*unit
                let lw=CGFloat(layer.width)*unit,lh=CGFloat(layer.height)*unit
                let px=CGFloat(layer.pivotX)*lw,py=CGFloat(layer.pivotY)*lh
                c.saveGState(); c.translateBy(x:x+px,y:y+py); c.rotate(by:CGFloat(angle))
                c.draw(image,in:CGRect(x:-px,y:-py,width:lw,height:lh)); c.restoreGState()
            }
            guard let image=c.makeImage() else { throw RenderError(message:"本地动画渲染失败") }
            let png=RIFEStudioEngine.png(image)
            if i==0 { poster=png }
            try png.write(to:root.appendingPathComponent(String(format:"%06d.png",i)))
            if i%30==0 { await report("骨骼渲染 \(i)/\(count) 帧") }
        }
        let out=root.appendingPathComponent("rig.mp4")
        try await RIFEStudioEngine.command(ffmpeg,args:["-y","-framerate","30","-i",root.appendingPathComponent("%06d.png").path,"-c:v","libx264","-preset","medium","-crf","17","-pix_fmt","yuv420p","-movflags","+faststart",out.path],cwd:root,log:root.appendingPathComponent("rig.log"))
        let video=try Data(contentsOf:out)
        let duration=Double(count)/30
        try? ProductionCache.write(CachedStoryClip(video:video,poster:poster,duration:duration),key:key)
        return RIFEClipResult(video:video,poster:poster,name:recipe.action.rawValue,duration:duration)
    }
}
private struct BloomShotEngineFields:View {
    @Binding var shot:ProductionShot
    let cast:[BloomCastMember]
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Picker("动画引擎",selection:Binding(get:{shot.engine ?? "自动"},set:{shot.engine=$0})) {
                Text("自动").tag("自动"); Text("本地骨骼").tag("本地骨骼"); Text("AI＋RIFE").tag("AI＋RIFE")
            }
            if shot.engine != "AI＋RIFE" {
                Picker("单人动作角色",selection:Binding(get:{shot.actorID ?? ""},set:{shot.actorID=$0.isEmpty ? nil : $0})) {
                    Text("不指定").tag("")
                    ForEach(cast) { member in Text(member.name).tag(member.id) }
                }
                Picker("固定背景",selection:Binding(get:{shot.backgroundName ?? ""},set:{shot.backgroundName=$0.isEmpty ? nil : $0})) {
                    Text("不指定").tag("")
                    ForEach(BloomRigStore.names(),id:\.self) { name in Text(name).tag(name) }
                }
                Menu("使用标准动作") {
                    ForEach(BloomRigAction.allCases) { action in Button(action.rawValue) { shot.action=action.rawValue } }
                }
                Text("仅适用于单人标准动作；多角色互动请选 AI＋RIFE。").font(.caption)
            }
        }
    }
}
private struct BloomBackgroundPane:View {
    @Environment(\.dismiss) private var dismiss
    @State private var names:[String]=[]
    @State private var message=""
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("固定背景素材").font(.title2.bold())
            Text("导入不含人物的场景图，供每集本地骨骼动画复用。").foregroundStyle(.secondary)
            List(names,id:\.self) { name in Text(name) }
            Text(message).font(.caption)
            HStack { Button("关闭") { dismiss() }; Spacer(); Button("导入背景",action:add).buttonStyle(.borderedProminent) }
        }.padding(20).frame(width:520,height:360).onAppear{names=BloomRigStore.names()}
    }
    func add() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.image]; p.allowsMultipleSelection=true
        guard p.runModal() == .OK else { return }
        do {
            try FileManager.default.createDirectory(at:BloomRigStore.backgrounds,withIntermediateDirectories:true)
            for url in p.urls {
                guard let data=try? Data(contentsOf:url),let jpeg=BloomQualityImage.jpeg(data) else { continue }
                let name=url.deletingPathExtension().lastPathComponent+"-"+String(UUID().uuidString.prefix(8))+".jpg"
                try jpeg.write(to:BloomRigStore.backgrounds.appendingPathComponent(name),options:.atomic)
            }
            names=BloomRigStore.names(); message="背景已保存"
        } catch { message=error.localizedDescription }
    }
}
private struct BloomRigEditor:View {
    let member:BloomCastMember
    @Environment(\.dismiss) private var dismiss
    @State private var parts:[String:BloomRigLayer]=[:]
    @State private var selected="body"
    @State private var message="导入透明 PNG 分层；坐标与关节轴可调整。"
    @State private var testing=false
    @State private var action:BloomRigAction = .wave
    @State private var background=""
    @AppStorage("rife.ffmpeg") private var ffmpeg=""
    @State private var player:AVPlayer?
    @State private var temp:URL?
    @State private var task:Task<Void,Never>?
    let slots=["body","head","leftArm","rightArm","leftLeg","rightLeg"]
    let labels=["身体","头部","左臂","右臂（可含牙刷）","左腿","右腿"]
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(member.name+" · 骨骼角色").font(.title2.bold())
            Text("透明部件需分别准备；自动前景抠图仅生成整体角色，不会自动拆出四肢。").font(.caption).foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:15) {
                VStack(alignment:.leading,spacing:8) {
                    Picker("图层",selection:$selected) { ForEach(slots.indices,id:\.self) { i in Text(labels[i]).tag(slots[i]) } }
                    Button("导入透明图层",action:importPart)
                    Button("自动提取整个角色前景",action:extractForeground).disabled(testing)
                    if let layer=parts[selected] {
                        if let im=NSImage(data:layer.image) { Image(nsImage:im).resizable().scaledToFit().frame(height:90) }
                        BloomRigSliders(layer:Binding(get:{parts[selected] ?? layer},set:{parts[selected]=$0}))
                        Button("移除当前图层") { parts.removeValue(forKey:selected) }
                    }
                }.frame(width:300).disabled(testing)
                VStack {
                    if let player { VideoPlayer(player:player).frame(width:310,height:330) }
                    else { BloomRigCanvas(parts:parts).frame(width:310,height:330) }
                    Picker("测试动作",selection:$action) { ForEach(BloomRigAction.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("测试背景",selection:$background) {
                        Text("选择背景").tag("")
                        ForEach(BloomRigStore.names(),id:\.self) { Text($0).tag($0) }
                    }
                    Button("本地动作预览",action:test).disabled(testing || background.isEmpty || parts["body"] == nil)
                }
            }
            Text(message).font(.caption).textSelection(.enabled)
            HStack {
                Button("关闭") { dismiss() }
                Spacer()
                Button("保存角色骨骼",action:save).buttonStyle(.borderedProminent).disabled(testing || parts["body"] == nil)
            }
        }.padding(20).frame(width:680,height:660)
        .onAppear {
            if let rig=try? BloomRigStore.read(member.id) {
                parts["body"]=rig.body; parts["head"]=rig.head; parts["leftArm"]=rig.leftArm; parts["rightArm"]=rig.rightArm; parts["leftLeg"]=rig.leftLeg; parts["rightLeg"]=rig.rightLeg
            }
        }.onDisappear { task?.cancel(); player?.pause(); if let temp { try? FileManager.default.removeItem(at:temp) } }
    }
    func makeRig()throws->BloomRigAsset {
        guard let body=parts["body"] else { throw RenderError(message:"请先导入身体图层") }
        return BloomRigAsset(actorID:member.id,body:body,head:parts["head"],leftArm:parts["leftArm"],rightArm:parts["rightArm"],leftLeg:parts["leftLeg"],rightLeg:parts["rightLeg"])
    }
    func defaultLayer(_ data:Data,slot:String)->BloomRigLayer {
        let image=BloomFrameTools.decode(data)
        let ratio=Double(image?.width ?? 1)/Double(max(1,image?.height ?? 1))
        let height=slot=="body" ? 0.85 : 0.25
        let width=min(1,height*ratio)
        return BloomRigLayer(image:data,x:(1-width)/2,y:(1-height)/2,width:width,height:height,pivotX:0.5,pivotY:0.85)
    }
    func importPart() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.png]
        guard p.runModal() == .OK,let url=p.url else { return }
        do { let data=try Data(contentsOf:url); guard BloomFrameTools.decode(data) != nil else { throw RenderError(message:"图片无效") }; parts[selected]=defaultLayer(data,slot:selected); message="图层已导入，请调整位置及关节轴" } catch { message=error.localizedDescription }
    }
    func extractForeground() {
        guard #available(macOS 14.0,*) else { message="自动前景提取需要 macOS 14 或更新版本"; return }
        do {
            let handler=VNImageRequestHandler(data:member.image,options:[:])
            let request=VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let result=request.results?.first else { throw RenderError(message:"未检测到独立前景") }
            let buffer=try result.generateMaskedImage(ofInstances:result.allInstances,from:handler,croppedToInstancesExtent:true)
            let ci=CIImage(cvPixelBuffer:buffer)
            guard let image=CIContext().createCGImage(ci,from:ci.extent) else { throw RenderError(message:"前景提取失败") }
            let data=RIFEStudioEngine.png(image)
            guard !data.isEmpty else { throw RenderError(message:"前景编码失败") }
            parts["body"]=defaultLayer(data,slot:"body"); selected="body"; message="已提取整体前景；四肢和头部需独立透明素材才能关节运动。"
        } catch { message=error.localizedDescription }
    }
    func save() { do { try BloomRigStore.write(makeRig()); message="角色骨骼已保存，可在故事分镜中复用" } catch { message=error.localizedDescription } }
    func test() {
        do {
            let rig=try makeRig()
            guard rig.supports(action) else { throw RenderError(message:"此动作缺少必要图层") }
            let recipe=BloomRigRecipe(rig:rig,background:try BloomRigStore.readBackground(background),action:action)
            let binary=ffmpeg.isEmpty ? RIFEStudioEngine.locateFFmpeg() : ffmpeg
            guard FileManager.default.isExecutableFile(atPath:binary) else { throw RenderError(message:"请配置 FFmpeg") }
            testing=true
            task=Task {
                defer { testing=false }
                do {
                    let clip=try await BloomRigRenderer.render(recipe:recipe,canvas:"1:1",seconds:3,ffmpeg:binary,report:{ value in await MainActor.run { message=value } })
                    try Task.checkCancellation()
                    player?.pause(); if let temp { try? FileManager.default.removeItem(at:temp) }
                    let url=FileManager.default.temporaryDirectory.appendingPathComponent("RigPreview-"+UUID().uuidString+".mp4")
                    try clip.video.write(to:url); temp=url; player=AVPlayer(url:url); player?.play(); message="本地预览完成"
                } catch { message=error.localizedDescription }
            }
        } catch { message=error.localizedDescription }
    }
}
private struct BloomRigSliders:View {
    @Binding var layer:BloomRigLayer
    var body:some View {
        VStack {
            HStack { Text("横向"); Slider(value:$layer.x,in:-0.5...1.5) }
            HStack { Text("纵向"); Slider(value:$layer.y,in:-0.5...1.5) }
            HStack { Text("宽度"); Slider(value:$layer.width,in:0.05...1.5) }
            HStack { Text("高度"); Slider(value:$layer.height,in:0.05...1.5) }
            HStack { Text("轴 X"); Slider(value:$layer.pivotX,in:0...1) }
            HStack { Text("轴 Y"); Slider(value:$layer.pivotY,in:0...1) }
        }.font(.caption)
    }
}
private struct BloomRigCanvas:View {
    let parts:[String:BloomRigLayer]
    var body:some View {
        GeometryReader { geo in
            let unit=min(geo.size.width,geo.size.height)
            ZStack(alignment:.topLeading) {
                Color.secondary.opacity(0.1)
                ForEach(["leftLeg","rightLeg","body","leftArm","rightArm","head"],id:\.self) { key in
                    if let layer=parts[key],let image=NSImage(data:layer.image) {
                        Image(nsImage:image).resizable().frame(width:CGFloat(layer.width)*unit,height:CGFloat(layer.height)*unit)
                            .position(x:CGFloat(layer.x+layer.width/2)*unit,y:CGFloat(1-layer.y-layer.height/2)*unit)
                    }
                }
            }.clipped()
        }
    }
}
