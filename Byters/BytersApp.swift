import SwiftUI
import UserNotifications

extension Notification.Name {
    static let chatMessageReceived = Notification.Name("chatMessageReceived")
}

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // 全てのSDK初期化はContentView.onAppearまで遅延（起動クラッシュ防止）
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
        Task {
            for attempt in 0..<3 {
                do {
                    _ = try await APIClient.shared.registerDeviceToken(token: token)
                    return
                } catch {
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt + 1))) * 1_000_000_000)
                    }
                }
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        #if DEBUG
        print("[Push] Registration failed: \(error.localizedDescription)")
        #endif
    }

    // Handle foreground notifications
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        if let type = userInfo["type"] as? String, type == "chat_message" {
            NotificationCenter.default.post(name: .chatMessageReceived, object: nil, userInfo: userInfo)
        }

        if let imageUrl = userInfo["image_url"] as? String,
           !imageUrl.isEmpty,
           notification.request.content.attachments.isEmpty {
            Task {
                await NotificationManager.shared.enrichPushNotificationWithImage(userInfo: userInfo)
            }
            completionHandler([])
            return
        }

        completionHandler([.banner, .badge, .sound])
    }

    // Handle notification tap
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let actionIdentifier = response.actionIdentifier

        Task { @MainActor in
            await NotificationManager.shared.loadUnreadCount()
            let appState = AppState.shared

            switch actionIdentifier {
            case "reply_action":
                if let textResponse = response as? UNTextInputNotificationResponse {
                    let replyText = textResponse.userText
                    let roomId = userInfo["room_id"] as? String
                    if let roomId = roomId, !replyText.isEmpty {
                        _ = try? await APIClient.shared.sendMessage(roomId: roomId, content: replyText)
                    }
                    appState.handleDeepLink(.chat(roomId: roomId))
                }
                completionHandler()
                return
            case "open_action":
                appState.handleDeepLink(.chat(roomId: userInfo["room_id"] as? String))
                completionHandler()
                return
            case "view_details_action", "confirm_action":
                if let jobId = userInfo["job_id"] as? String {
                    appState.handleDeepLink(.job(jobId: jobId))
                }
                completionHandler()
                return
            default:
                break
            }

            if let type = userInfo["type"] as? String {
                switch type {
                case "chat_message":
                    appState.handleDeepLink(.chat(roomId: userInfo["room_id"] as? String))
                case "job_update", "new_job", "application_update":
                    if let jobId = userInfo["job_id"] as? String {
                        appState.handleDeepLink(.job(jobId: jobId))
                    }
                default:
                    appState.handleDeepLink(.notifications)
                }
            }
        }
        completionHandler()
    }
}

@main
struct BytersApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var authManager = AuthManager.shared
    @ObservedObject private var appState = AppState.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var didInitialize = false

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(authManager)
                .environmentObject(appState)
                .task {
                    guard !didInitialize else { return }
                    didInitialize = true
                    // 全初期化をUIが表示された後に遅延実行（クラッシュ防止）
                    await initializeServices()
                }
                .onOpenURL { url in
                    handleDeepLink(url)
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                if authManager.isAuthenticated {
                    Task {
                        await NotificationManager.shared.loadUnreadCount()
                        if authManager.currentUser == nil {
                            await authManager.checkAuthStatus()
                        }
                    }
                    if KeychainHelper.load(key: "auth_token") != nil {
                        WebSocketManager.shared.connect()
                    }
                }
                AnalyticsService.shared.track("app_foreground")
            case .background:
                AnalyticsService.shared.endSession()
            default:
                break
            }
        }
    }

    /// UIが表示された後にサービスを初期化（起動クラッシュを完全に防止）
    private func initializeServices() async {
        // 1. 通知許可リクエスト
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            if granted {
                await MainActor.run {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        } catch {
            #if DEBUG
            print("[Init] Notification permission failed: \(error)")
            #endif
        }

        // 2. 通知カテゴリ登録
        NotificationManager.shared.registerNotificationCategories()

        // 3. ソーシャルSDK初期化（LINE）
        SocialAuthService.shared.setupSDKs()

        // 4. アナリティクスセッション開始
        AnalyticsService.shared.startNewSession()

        // 5. ATT（遅延あり - Apple審査ガイドライン準拠）
        Task(priority: .utility) {
            await TrackingTransparencyManager.shared.requestPermission()
        }
    }

    private func handleDeepLink(_ url: URL) {
        if SocialAuthService.shared.handleURL(url) {
            return
        }

        if url.scheme == "byters" {
            if url.host == "job", let jobId = url.pathComponents.dropFirst().first {
                appState.navigateToJobDetail(jobId: jobId)
            } else if url.host == "chat" {
                appState.handleDeepLink(.chat(roomId: url.pathComponents.dropFirst().first))
            } else if url.host == "notifications" {
                appState.handleDeepLink(.notifications)
            }
            return
        }

        guard let host = url.host,
              host == "byters.jp" || host == "www.byters.jp" else { return }

        let pathComponents = url.pathComponents.filter { $0 != "/" }
        guard let first = pathComponents.first else { return }

        switch first {
        case "jobs":
            if let jobId = pathComponents.dropFirst().first {
                appState.handleDeepLink(.job(jobId: jobId))
            }
        case "chat":
            appState.handleDeepLink(.chat(roomId: pathComponents.dropFirst().first))
        case "notifications":
            appState.handleDeepLink(.notifications)
        case "mypage":
            appState.handleDeepLink(.mypage)
        default:
            break
        }
    }
}
