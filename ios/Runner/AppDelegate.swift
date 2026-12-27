import app_links
import UIKit
import Flutter
import Intents
import AVFoundation
import MediaPlayer

// Shared engine for CarPlay - the flutter_carplay plugin requires this
let flutterEngine = FlutterEngine(name: "SharedEngine", project: nil, allowHeadlessExecution: true)

@main
@objc class AppDelegate: FlutterAppDelegate, INPlayMediaIntentHandling {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Start the shared engine and register plugins with it for CarPlay
        flutterEngine.run()
        GeneratedPluginRegistrant.register(with: flutterEngine)

        // Set up method channel for Siri media intent handling
        setupSiriIntentChannel()

        // Animated artwork on the lock screen
        setupLockScreenArtworkChannel()

        // Exclude the documents and support folders from iCloud backup since we keep songs there.
        if let documentsDir = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            try? setExcludeFromiCloudBackup(documentsDir, isExcluded: true)
        }
        
        if let appSupportDir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            try? setExcludeFromiCloudBackup(appSupportDir, isExcluded: true)
        }
        
        // Retrieve the link from parameters
        if let url = AppLinks.shared.getLink(launchOptions: launchOptions) {
            // We have a link, propagate it to your Flutter app or not
            AppLinks.shared.handleLink(url: url)
            return true  // Returning true will stop the propagation to other packages
        }
            
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    // Tell iOS to dispatch media intents to this AppDelegate (in-app intent handling, iOS 14+)
    override func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        if intent is INPlayMediaIntent {
            return self
        }
        return nil
    }

    override func applicationWillTerminate(_ application: UIApplication) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            AnimatedLockScreenArtwork.shared.set(albumTitle: nil, square: nil, tall: nil)
        }
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.endReceivingRemoteControlEvents()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        super.applicationWillTerminate(application)
    }
}

private func setExcludeFromiCloudBackup(_ dir: URL, isExcluded: Bool) throws {
//    Awkwardly make a mutable copy of the dir
    var mutableDir = dir

    var values = URLResourceValues()
    values.isExcludedFromBackup = isExcluded
    try mutableDir.setResourceValues(values)
}

// Handles voice commands like "Hey Siri, play [track/artist] on Finamp"

private var siriIntentChannel: FlutterMethodChannel?

extension AppDelegate {
    func setupSiriIntentChannel() {
        siriIntentChannel = FlutterMethodChannel(
            name: "\(Bundle.main.bundleIdentifier!)/siri_intent",
            binaryMessenger: flutterEngine.binaryMessenger
        )
    }

    /// Resolves media items for Siri so it knows the app can handle the request.
    /// Without this, Siri says "That action is not supported on Finamp."
    func resolveMediaItems(for intent: INPlayMediaIntent, with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        // If Siri provided media items, accept them
        if let mediaItems = intent.mediaItems, !mediaItems.isEmpty {
            completion(mediaItems.map { INPlayMediaMediaItemResolutionResult.success(with: $0) })
            return
        }

        // Otherwise, create a media item from the search to tell Siri we can handle it
        let mediaSearch = intent.mediaSearch
        let title = mediaSearch?.mediaName ?? mediaSearch?.artistName ?? mediaSearch?.albumName ?? "Music"
        let mediaItem = INMediaItem(
            identifier: nil,
            title: title,
            type: .music,
            artwork: nil
        )
        completion([INPlayMediaMediaItemResolutionResult.success(with: mediaItem)])
    }

    /// Handles the play media intent from Siri by forwarding to Flutter.
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        activateAudioSessionForPlayIntent()

        let searchData = extractSearchData(from: intent)

        NSLog("[FINAMP] Siri handle play intent - query: \(searchData["query"] ?? "nil"), artist: \(searchData["artist"] ?? "nil"), album: \(searchData["album"] ?? "nil")")

        siriIntentChannel?.invokeMethod("playFromSearch", arguments: searchData)

        completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
    }

    /// Extracts search parameters from an INPlayMediaIntent into a dictionary for Flutter.
    private func extractSearchData(from intent: INPlayMediaIntent) -> [String: Any] {
        let mediaSearch = intent.mediaSearch
        var searchData: [String: Any] = [:]

        if let mediaName = mediaSearch?.mediaName {
            searchData["query"] = mediaName
        }
        if let artistName = mediaSearch?.artistName {
            searchData["artist"] = artistName
        }
        if let albumName = mediaSearch?.albumName {
            searchData["album"] = albumName
        }
        if let genreNames = mediaSearch?.genreNames, !genreNames.isEmpty {
            searchData["genre"] = genreNames.first
        }
        if let mediaType = mediaSearch?.mediaType {
            switch mediaType {
            case .artist: searchData["mediaType"] = "artist"
            case .album: searchData["mediaType"] = "album"
            case .song: searchData["mediaType"] = "song"
            case .playlist: searchData["mediaType"] = "playlist"
            case .genre: searchData["mediaType"] = "genre"
            default: break
            }
        }
        if intent.playShuffled == true {
            searchData["shuffle"] = true
        }

        return searchData
    }

    // Handle Siri media intents via NSUserActivity (fallback path)
    override func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        // Check if this is a Siri media intent
        if userActivity.activityType == NSStringFromClass(INPlayMediaIntent.self) ||
           userActivity.activityType == "INPlayMediaIntent" {
            return handlePlayMediaIntent(userActivity: userActivity)
        }

        if userActivity.activityType == NSStringFromClass(INSearchForMediaIntent.self) ||
           userActivity.activityType == "INSearchForMediaIntent" {
            return handleSearchForMediaIntent(userActivity: userActivity)
        }

        // Fall back to default handling (e.g., app links)
        return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
    }

    private func handlePlayMediaIntent(userActivity: NSUserActivity) -> Bool {
        guard let interaction = userActivity.interaction,
              let intent = interaction.intent as? INPlayMediaIntent else {
            NSLog("[FINAMP] Could not extract INPlayMediaIntent from user activity")
            return false
        }

        activateAudioSessionForPlayIntent()

        let searchData = extractSearchData(from: intent)

        NSLog("[FINAMP] Play media intent via NSUserActivity - query: \(searchData["query"] ?? "nil"), artist: \(searchData["artist"] ?? "nil"), album: \(searchData["album"] ?? "nil")")

        siriIntentChannel?.invokeMethod("playFromSearch", arguments: searchData)

        return true
    }

    /// Activates the audio session before Flutter processes a play intent.
    /// This prevents other apps from briefly resuming during the Siri-to-Flutter handoff gap.
    /// Calling setActive(true) on an already-active session is a no-op.
    private func activateAudioSessionForPlayIntent() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
        } catch {
            NSLog("[FINAMP] Failed to activate audio session for play intent: \(error)")
        }
    }

    private func handleSearchForMediaIntent(userActivity: NSUserActivity) -> Bool {
        guard let interaction = userActivity.interaction,
              let intent = interaction.intent as? INSearchForMediaIntent else {
            NSLog("[FINAMP] Could not extract INSearchForMediaIntent from user activity")
            return false
        }

        let mediaSearch = intent.mediaSearch
        var searchData: [String: Any] = [:]

        if let mediaName = mediaSearch?.mediaName {
            searchData["query"] = mediaName
        }
        if let artistName = mediaSearch?.artistName {
            searchData["artist"] = artistName
        }
        if let albumName = mediaSearch?.albumName {
            searchData["album"] = albumName
        }
        searchData["searchOnly"] = true

        NSLog("[FINAMP] Search media intent - query: \(searchData["query"] ?? "nil")")

        siriIntentChannel?.invokeMethod("searchMedia", arguments: searchData)

        return true
    }
}

// MARK: - Animated lock screen artwork (iOS 26+)

private var lockScreenArtworkChannel: FlutterMethodChannel?

extension AppDelegate {
    func setupLockScreenArtworkChannel() {
        let channel = FlutterMethodChannel(
            name: "com.unicornsonlsd.finamp/lock_screen_artwork",
            binaryMessenger: flutterEngine.binaryMessenger
        )
        channel.setMethodCallHandler { call, result in
            // The animated artwork API only exists in the iOS 26 SDK (Swift 6.2).
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                switch call.method {
                case "setAnimatedArtwork":
                    let arguments = call.arguments as? [String: Any]
                    AnimatedLockScreenArtwork.shared.set(
                        albumTitle: arguments?["albumTitle"] as? String,
                        square: arguments?["square"] as? String,
                        tall: arguments?["tall"] as? String
                    )
                case "clearAnimatedArtwork":
                    AnimatedLockScreenArtwork.shared.set(albumTitle: nil, square: nil, tall: nil)
                default:
                    result(FlutterMethodNotImplemented)
                    return
                }
            }
            #endif
            result(nil)
        }
        lockScreenArtworkChannel = channel
    }
}

#if compiler(>=6.2)
/// audio_service owns the now playing dictionary and replaces it as a whole on
/// every update. The animated artwork is therefore added inside the setter.
@available(iOS 26.0, *)
final class AnimatedLockScreenArtwork {
    static let shared = AnimatedLockScreenArtwork()

    private var albumTitle: String?
    private var artworks: [String: MPMediaItemAnimatedArtwork] = [:]

    private init() {
        let original = #selector(setter: MPNowPlayingInfoCenter.nowPlayingInfo)
        let replacement = #selector(MPNowPlayingInfoCenter.finamp_setNowPlayingInfo(_:))
        if let originalMethod = class_getInstanceMethod(MPNowPlayingInfoCenter.self, original),
           let replacementMethod = class_getInstanceMethod(MPNowPlayingInfoCenter.self, replacement) {
            method_exchangeImplementations(originalMethod, replacementMethod)
        }
    }

    func set(albumTitle: String?, square: String?, tall: String?) {
        self.albumTitle = albumTitle
        artworks = [:]
        let supported = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
        for (key, path) in [
            (MPNowPlayingInfoProperty1x1AnimatedArtwork, square),
            (MPNowPlayingInfoProperty3x4AnimatedArtwork, tall),
        ] {
            guard let path, supported.contains(key) else { continue }
            artworks[key] = Self.artwork(URL(fileURLWithPath: path))
        }
        let center = MPNowPlayingInfoCenter.default()
        if let info = center.nowPlayingInfo {
            center.nowPlayingInfo = info
        }
    }

    /// Adds the artwork to `info`, but only for tracks of the album it belongs to.
    func decorate(_ info: [String: Any]) -> [String: Any] {
        var result = info
        result.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
        result.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
        guard let albumTitle, result[MPMediaItemPropertyAlbumTitle] as? String == albumTitle else {
            return result
        }
        for (key, artwork) in artworks {
            result[key] = artwork
        }
        return result
    }

    private static func artwork(_ video: URL) -> MPMediaItemAnimatedArtwork {
        // The path contains the album directory, so it identifies the artwork.
        MPMediaItemAnimatedArtwork(
            artworkID: video.path,
            previewImageRequestHandler: { _ in
                // The preview has to have the aspect ratio of the video: use its first frame.
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
                generator.appliesPreferredTrackTransform = true
                guard let frame = try? await generator.image(at: .zero).image else { return nil }
                return UIImage(cgImage: frame)
            },
            videoAssetFileURLRequestHandler: { _ in video }
        )
    }
}

extension MPNowPlayingInfoCenter {
    @available(iOS 26.0, *)
    @objc fileprivate func finamp_setNowPlayingInfo(_ info: [String: Any]?) {
        // The implementations are exchanged, so this calls the original setter.
        finamp_setNowPlayingInfo(info.map(AnimatedLockScreenArtwork.shared.decorate))
    }
}
#endif
