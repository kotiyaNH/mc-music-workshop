import SwiftUI

@main
struct MIDIPlayerApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var engine = PlayerEngine()
    @StateObject private var soundFonts = SoundFontStore()
    @StateObject private var windows = WindowManager()
    @StateObject private var ui = UIState()
    @StateObject private var memory = PlaybackMemory.shared
    @StateObject private var desktop = DesktopStore.shared
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(engine)
                .environmentObject(soundFonts)
                .environmentObject(windows)
                .environmentObject(ui)
                .environmentObject(memory)
                .environmentObject(desktop)
                // 默认 themeModeV3=system → nil 跟随系统实时切换；
                // 手动选浅/深才固定。旧 key themeModeV2 的 dark
                // 不再读取，不会锁死。
                .preferredColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme)
                // 导航/底栏与状态栏同源：手动深/浅固定、跟随系统
                // 传 nil 实时跟随，切换即时全界面生效。
                .toolbarColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme,
                    for: .navigationBar, .tabBar, .bottomBar)
                .onAppear {
                    engine.soundFontURLProvider = { [weak soundFonts] id in
                        soundFonts?.url(forID: id)
                    }
                    engine.globalSoundFontIDProvider = { [weak soundFonts] in
                        soundFonts?.selectedID
                            ?? SoundFontStore.fallbackID
                    }
                    engine.soundFontNeedsDownloadProvider = {
                        [weak soundFonts] id in
                        soundFonts?.needsDownload(id: id) ?? false
                    }
                    engine.soundFontDownloadHandler = {
                        [weak soundFonts] id in
                        guard let soundFonts,
                              let item = soundFonts.item(forID: id),
                              item.isDownloadable, !item.isDownloaded
                        else { return false }
                        soundFonts.download(item)
                        return true
                    }
                    soundFonts.onDownloadFinished = { [weak engine] id in
                        engine?.handleSoundFontDownloaded(id)
                    }
                    engine.soundFontExistsProvider = { [weak soundFonts] id in
                        soundFonts?.item(forID: id) != nil
                    }
                    engine.soundFontNameProvider = { [weak soundFonts] id in
                        soundFonts?.item(forID: id)?.shortName
                    }
                }
                .onOpenURL { url in
                    let ext = url.pathExtension.lowercased()
                    if ["sf2", "sf3", "dls"].contains(ext) {
                        let previous = soundFonts.selected
                        if soundFonts.importFile(at: url) {
                            // 导入后走 applyGlobalTimbre 同入口校验
                            // 上限/可加载/重建：失败回退原选中库，
                            // 导入的库保留在列表里不误选
                            if !engine.applyGlobalTimbre(
                                soundFonts.selectedID, store: soundFonts) {
                                soundFonts.select(previous)
                            }
                            windows.openWindow(.soundFont)
                        }
                    } else if let song = library.importFile(at: url) {
                        engine.load(song: song, autoplay: true)
                        windows.openWindow(.project)
                    }
                }
        }
    }
}
