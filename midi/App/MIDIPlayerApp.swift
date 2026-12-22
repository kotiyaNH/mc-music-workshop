import SwiftUI

@main
struct MIDIPlayerApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var engine = PlayerEngine()
    @StateObject private var soundFonts = SoundFontStore()
    @StateObject private var windows = WindowManager()
    @StateObject private var ui = UIState()
    @StateObject private var memory = PlaybackMemory.shared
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
                    engine.soundFontURLProvider = { [weak soundFonts] in
                        soundFonts?.currentURL
                    }
                }
                .onOpenURL { url in
                    let ext = url.pathExtension.lowercased()
                    if ["sf2", "sf3", "dls"].contains(ext) {
                        if soundFonts.importFile(at: url) {
                            engine.setSoundMode(.real)
                            engine.soundFontChanged()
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
