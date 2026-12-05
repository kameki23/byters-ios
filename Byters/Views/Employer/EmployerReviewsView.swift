import SwiftUI

struct EmployerReviewsView: View {
    @StateObject private var viewModel = EmployerReviewsViewModel()

    var body: some View {
        List {
            if viewModel.isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if viewModel.reviews.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "star.slash")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("まだレビューがありません")
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
                .listRowBackground(Color.clear)
            } else {
                ForEach(viewModel.reviews) { review in
                    ReviewRow(review: review)
                }
            }
        }
        .navigationTitle("評価・レビュー")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadReviews()
        }
        .refreshable {
            await viewModel.loadReviews()
        }
        .alert("エラー", isPresented: .init(get: { viewModel.errorMessage != nil }, set: { _ in viewModel.errorMessage = nil })) {
            Button("OK", role: .cancel) { }
        } message: {
            if let message = viewModel.errorMessage {
                Text(message)
            }
        }
    }
}

class EmployerReviewsViewModel: ObservableObject {
    @Published var reviews: [Review] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    func loadReviews() async {
        isLoading = true
        do {
            reviews = try await APIClient.shared.getEmployerReviews()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct ReviewRow: View {
    let review: Review

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(review.reviewerName ?? "求職者")
                    .font(.subheadline)
                    .fontWeight(.bold)
                Spacer()
                if let date = review.createdAt {
                    Text(date)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { index in
                    Image(systemName: index <= review.rating ? "star.fill" : "star")
                        .font(.caption)
                        .foregroundColor(index <= review.rating ? .yellow : .gray.opacity(0.3))
                }
                Text("\(review.rating)")
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.leading, 4)
            }

            if let comment = review.comment, !comment.isEmpty {
                Text(comment)
                    .font(.body)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 8)
    }
}

#Preview {
    NavigationStack {
        EmployerReviewsView()
    }
}
