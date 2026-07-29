import SwiftUI

// MARK: - Favorites View

struct FavoritesView: View {
    @StateObject private var viewModel = FavoritesViewModel()

    var body: some View {
        Group {
            if viewModel.isLoading {
                ProgressView("読み込み中...")
            } else if let error = viewModel.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("再試行") { Task { await viewModel.loadFavorites() } }
                        .buttonStyle(.bordered)
                }
            } else if viewModel.favorites.isEmpty {
                EmptyFavoritesView()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(viewModel.favorites) { favorite in
                            NavigationLink(destination: JobDetailView(jobId: favorite.jobId)) {
                                FavoriteJobCard(favorite: favorite) {
                                    viewModel.removeFavorite(jobId: favorite.jobId)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("お気に入り")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadFavorites()
        }
        .refreshable {
            await viewModel.loadFavorites()
        }
    }
}

struct EmptyFavoritesView: View {
    var body: some View {
        EnhancedEmptyStateView(
            icon: "heart.slash",
            title: "お気に入りの求人はまだありません",
            message: "気になる求人をハートボタンで保存しましょう"
        )
        .padding()
    }
}

struct FavoriteJobCard: View {
    let favorite: FavoriteJob
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(favorite.jobTitle)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)

                    Text(favorite.employerName ?? "")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }

                Spacer()

                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onRemove()
                }) {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.red)
                        .font(.title2)
                }
                .buttonStyle(BorderlessButtonStyle())
                .accessibilityLabel("お気に入りから削除")
            }

            HStack(spacing: 16) {
                if let wage = favorite.hourlyWage {
                    Label("¥\(wage)/時", systemImage: "yensign.circle")
                        .font(.caption)
                        .foregroundColor(.green)
                }

                if let location = favorite.location {
                    Label(location, systemImage: "mappin.circle")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            if let addedAt = favorite.createdAt {
                Text("追加日: \(formatDate(addedAt))")
                    .font(.caption2)
                    .foregroundColor(.gray.opacity(0.8))
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }

    private func formatDate(_ dateString: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "M月d日"
            return displayFormatter.string(from: date)
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "M月d日"
            return displayFormatter.string(from: date)
        }
        return dateString
    }
}

@MainActor
class FavoritesViewModel: ObservableObject {
    @Published var favorites: [FavoriteJob] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadFavorites() async {
        isLoading = true
        do {
            favorites = try await api.getFavorites()
        } catch {
            errorMessage = "お気に入りの読み込みに失敗しました"
        }
        isLoading = false
    }

    func removeFavorite(jobId: String) {
        // 即座にUI更新
        let removed = favorites.filter { $0.jobId == jobId }
        favorites.removeAll { $0.jobId == jobId }
        HapticManager.impact(.light)

        // バックグラウンドでAPI同期
        Task(priority: .utility) {
            do {
                _ = try await api.removeFavoriteJob(jobId: jobId)
            } catch {
                // ロールバック
                await MainActor.run {
                    favorites.append(contentsOf: removed)
                    errorMessage = "お気に入りの削除に失敗しました"
                }
            }
        }
    }
}

// MARK: - Favorite Employers View

struct FavoriteEmployersView: View {
    @StateObject private var viewModel = FavoriteEmployersViewModel()

    var body: some View {
        Group {
            if viewModel.isLoading {
                ProgressView("読み込み中...")
            } else if let error = viewModel.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("再試行") { Task { await viewModel.loadFavoriteEmployers() } }
                        .buttonStyle(.bordered)
                }
            } else if viewModel.employers.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "building.2.crop.circle")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("お気に入り事業者がありません")
                        .font(.headline)
                        .foregroundColor(.gray)
                    Text("気になる事業者をお気に入りに追加しましょう")
                        .font(.subheadline)
                        .foregroundColor(.gray.opacity(0.8))
                }
                .padding()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(viewModel.employers) { employer in
                            FavoriteEmployerCard(employer: employer) {
                                Task { await viewModel.removeFavorite(employerId: employer.employerId) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("お気に入り事業者")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadFavoriteEmployers()
        }
        .refreshable {
            await viewModel.loadFavoriteEmployers()
        }
    }
}

struct FavoriteEmployerCard: View {
    let employer: EmployerProfile
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let logoUrl = employer.logoUrl, let url = URL(string: logoUrl) {
                    CachedAsyncImage(url: url) {
                        Image(systemName: "building.2.fill")
                            .foregroundColor(.gray)
                    }
                    .scaledToFill()
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: "building.2.fill")
                        .font(.title2)
                        .foregroundColor(.gray)
                        .frame(width: 50, height: 50)
                        .background(Color(.systemGray6))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(employer.displayName ?? employer.companyName ?? "事業者")
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if let prefecture = employer.prefecture {
                        Label(prefecture + (employer.city.map { " \($0)" } ?? ""), systemImage: "mappin.circle")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onRemove()
                }) {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.red)
                        .font(.title2)
                }
                .buttonStyle(BorderlessButtonStyle())
                .accessibilityLabel("お気に入りから削除")
            }

            HStack(spacing: 16) {
                if let rating = employer.averageRating, rating > 0 {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                if let jobs = employer.totalJobs {
                    Label("\(jobs)件の求人", systemImage: "briefcase")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
                if let hires = employer.totalHires {
                    Label("\(hires)人採用", systemImage: "person.2")
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

@MainActor
class FavoriteEmployersViewModel: ObservableObject {
    @Published var employers: [EmployerProfile] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadFavoriteEmployers() async {
        isLoading = true
        errorMessage = nil
        do {
            employers = try await api.getFavoriteEmployers()
        } catch {
            errorMessage = "お気に入り事業者の読み込みに失敗しました"
        }
        isLoading = false
    }

    func removeFavorite(employerId: String) async {
        do {
            _ = try await api.removeFavoriteEmployer(employerId: employerId)
            employers.removeAll { $0.employerId == employerId }
        } catch {
            errorMessage = "お気に入りの削除に失敗しました"
        }
    }
}

// MARK: - Model

struct FavoriteJob: Codable, Identifiable {
    let id: String
    let title: String?
    let employerName: String?
    let hourlyWage: Int?
    let location: String?
    let createdAt: String?

    var jobId: String { id }
    var jobTitle: String { title ?? "" }
}
