import Foundation
import SwiftUI

// MARK: - Optimistic Update Manager
// 操作を瞬時に反映し、バックグラウンドでサーバー同期する
// Timee/メルカリ等の大規模アプリと同等のUX を実現

@MainActor
final class OptimisticUpdateManager: ObservableObject {
    static let shared = OptimisticUpdateManager()

    /// 進行中の楽観的更新を追跡（ロールバック用）
    private var pendingUpdates: [String: Any] = [:]

    private init() {}

    // MARK: - お気に入りトグル（瞬時反映）

    func toggleFavorite(jobId: String, currentState: Bool, onUI: @escaping (Bool) -> Void) {
        // 1. UIを即座に更新
        let newState = !currentState
        onUI(newState)
        HapticManager.impact(.light)

        // 2. バックグラウンドでAPI同期
        Task(priority: .utility) {
            do {
                if newState {
                    _ = try await APIClient.shared.addFavoriteJob(jobId: jobId)
                } else {
                    _ = try await APIClient.shared.removeFavoriteJob(jobId: jobId)
                }
            } catch {
                // 3. 失敗時はロールバック
                await MainActor.run {
                    onUI(currentState)
                    HapticManager.notification(.error)
                }
            }
        }
    }

    // MARK: - 応募（楽観的UI + 確実な送信）

    func applyForJob(
        jobId: String,
        message: String?,
        onOptimistic: @escaping () -> Void,
        onConfirmed: @escaping () -> Void,
        onFailed: @escaping (String) -> Void
    ) {
        // 1. 即座にUI更新（応募完了表示）
        onOptimistic()
        HapticManager.notification(.success)

        // 2. バックグラウンドでAPI送信
        Task(priority: .userInitiated) {
            do {
                _ = try await APIClient.shared.applyForJob(
                    jobId: jobId,
                    message: message?.isEmpty == false ? message : nil
                )
                AnalyticsService.shared.track(AnalyticsService.eventJobApplied, properties: ["job_id": jobId])
                await MainActor.run { onConfirmed() }
            } catch let apiError as APIError {
                await MainActor.run { onFailed(apiError.errorDescription ?? "応募に失敗しました") }
            } catch {
                await MainActor.run { onFailed("応募に失敗しました。再度お試しください。") }
            }
        }
    }

    // MARK: - メッセージ送信（瞬時表示）

    func sendMessage(
        roomId: String,
        content: String,
        tempId: String = UUID().uuidString,
        onOptimistic: @escaping (String) -> Void,
        onConfirmed: @escaping () -> Void,
        onFailed: @escaping (String) -> Void
    ) {
        // 1. 仮IDでメッセージを即座にUI表示
        onOptimistic(tempId)

        // 2. バックグラウンドで送信
        Task(priority: .userInitiated) {
            do {
                _ = try await APIClient.shared.sendMessage(roomId: roomId, content: content)
                await MainActor.run { onConfirmed() }
            } catch {
                await MainActor.run { onFailed(tempId) }
            }
        }
    }

    // MARK: - レビュー送信

    func submitReview(
        jobId: String,
        revieweeId: String,
        revieweeType: String = "employer",
        rating: Int,
        comment: String?,
        onOptimistic: @escaping () -> Void,
        onFailed: @escaping (String) -> Void
    ) {
        onOptimistic()
        HapticManager.notification(.success)

        Task(priority: .utility) {
            do {
                _ = try await APIClient.shared.submitReview(
                    jobId: jobId,
                    revieweeId: revieweeId,
                    revieweeType: revieweeType,
                    rating: rating,
                    comment: comment
                )
            } catch {
                await MainActor.run { onFailed("レビューの送信に失敗しました") }
            }
        }
    }

    // MARK: - 通知既読（即座に反映、失敗無視）

    func markNotificationRead(id: String, onUI: @escaping () -> Void) {
        onUI() // 即座にUI反映
        Task(priority: .background) {
            _ = try? await APIClient.shared.markNotificationRead(notificationId: id)
        }
    }
}

// MARK: - Haptic Feedback Manager

enum HapticManager {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}

// MARK: - Prefetch Manager
// タブ切替・スクロール時にデータを先読みする

@MainActor
final class PrefetchManager {
    static let shared = PrefetchManager()

    private var prefetchedKeys: Set<String> = []
    private let cache = CacheService.shared

    private init() {}

    /// タブが表示される前にデータをプリフェッチ
    func prefetchForTab(_ tab: AppState.Tab) {
        let key = "tab_\(tab.rawValue)"
        guard !prefetchedKeys.contains(key) else { return }
        prefetchedKeys.insert(key)

        Task(priority: .utility) {
            switch tab {
            case .search:
                // 検索画面で必要なカテゴリをプリフェッチ
                if cache.load([JobCategory].self, forKey: "categories", ttl: 3600) == nil {
                    _ = try? await APIClient.shared.getCategories()
                }
            case .work:
                // お仕事画面の応募一覧をプリフェッチ
                if cache.load([Application].self, forKey: "my_applications", ttl: 300) == nil {
                    _ = try? await APIClient.shared.getMyApplications()
                }
            case .chat:
                // チャットルーム一覧をプリフェッチ
                _ = try? await APIClient.shared.getChatRooms()
            case .mypage:
                // ウォレット情報をプリフェッチ
                if cache.load(Wallet.self, forKey: "wallet", ttl: 600) == nil {
                    _ = try? await APIClient.shared.getWallet()
                }
            default:
                break
            }
        }
    }

    /// 隣接タブのプリフェッチ（ユーザーが次に行く可能性が高いタブ）
    func prefetchAdjacentTabs(current: AppState.Tab) {
        let allTabs = AppState.Tab.allCases
        guard let index = allTabs.firstIndex(of: current) else { return }

        // 左右のタブをプリフェッチ
        if index > 0 { prefetchForTab(allTabs[index - 1]) }
        if index < allTabs.count - 1 { prefetchForTab(allTabs[index + 1]) }
    }

    /// セッション開始時にリセット
    func reset() {
        prefetchedKeys.removeAll()
    }

    /// 求人詳細をバックグラウンドでプリフェッチ（リスト表示中に事前取得）
    func prefetchJob(jobId: String) {
        let key = "job_detail_\(jobId)"
        guard !prefetchedKeys.contains(key) else { return }
        prefetchedKeys.insert(key)

        Task(priority: .utility) {
            // 5分のTTLでキャッシュにヒットしなければプリフェッチ
            if cache.load(Job.self, forKey: key, ttl: 300) == nil {
                if let job = try? await APIClient.shared.getJobDetail(jobId: jobId) {
                    cache.save(job, forKey: key)
                }
            }
        }
    }

    /// 見える範囲の求人リストを一括プリフェッチ（最大3件）
    func prefetchVisibleJobs(_ jobIds: [String]) {
        for id in jobIds.prefix(3) {
            prefetchJob(jobId: id)
        }
    }
}
