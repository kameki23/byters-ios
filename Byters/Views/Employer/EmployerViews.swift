import SwiftUI
import PhotosUI
import CoreImage.CIFilterBuiltins
import AVKit
import AVFoundation

// MARK: - Plan Manager

@MainActor
class PlanManager: ObservableObject {
    static let shared = PlanManager()

    @Published var currentPlan: EmployerPlanInfo?
    @Published var isLoaded = false

    private let api = APIClient.shared
    private init() {}

    func loadPlan() async {
        do {
            currentPlan = try await api.getEmployerPlan()
            isLoaded = true
        } catch {
            currentPlan = EmployerPlanInfo.freePlan
            isLoaded = true
        }
    }

    var planId: String { currentPlan?.planId ?? "free" }
    var isFree: Bool { planId == "free" }
    var isStandard: Bool { planId == "standard" }
    var isPremium: Bool { planId == "premium" }
    var isActive: Bool { currentPlan?.isActive ?? false }

    // NOTE: アプリ内プラン購入を廃止（App Store 3.1.1 対応）したため、有料ティアで機能を
    // ロックするとユーザーが永久に解放できなくなる。収益は取引手数料(15%)で得るモデルのため、
    // 全事業者にフル機能を開放する（ペイウォール撤廃）。
    var maxJobPostings: Int { 999 }
    var canUsePriorityListing: Bool { true }
    var canUseAnalytics: Bool { true }
    var canUseDetailedAnalytics: Bool { true }
    var canUseBulkMessage: Bool { true }
    var canExportCSV: Bool { true }
    var canUseTemplates: Bool { true }
}

extension EmployerPlanInfo {
    static let freePlan = EmployerPlanInfo(
        planId: "free", planName: "フリー", isActive: true, expiresAt: nil,
        features: ["月3件まで求人掲載", "基本機能"], monthlyPrice: 0,
        maxJobPostings: 3, maxApplicationsPerJob: 10
    )
}

// MARK: - Employer Dashboard

enum EmployerDashDestination: Hashable {
    case applications, jobCreate, jobTemplates, timesheetBulkApproval
    case reliableWorkers, attendanceDashboard, invoices
    case bulkMessage, csvExport, allJobs
    case workerAvailability, reviews
}

struct EmployerDashboardView: View {
    @StateObject private var viewModel = EmployerDashboardViewModel()
    @ObservedObject private var planManager = PlanManager.shared

    var body: some View {
        NavigationStack {
            List {
                // Error Banner
                if let error = viewModel.errorMessage {
                    Section {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.red)
                            Spacer()
                            Button("再試行") {
                                Task { await viewModel.loadData() }
                            }
                            .font(.caption)
                            .fontWeight(.medium)
                        }
                    }
                }

                // Stats
                Section {
                    VStack(spacing: 16) {
                        HStack(spacing: 12) {
                            NavigationLink(destination: EmployerJobsView()) {
                                StatCard(title: "掲載中", value: "\(viewModel.stats?.activeJobs ?? 0)", icon: "doc.text.fill", color: .blue)
                            }
                            .buttonStyle(.plain)

                            NavigationLink(destination: EmployerApplicationsView()) {
                                StatCard(title: "応募者", value: "\(viewModel.stats?.totalApplicants ?? 0)", icon: "person.2.fill", color: .green)
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(spacing: 12) {
                            StatCard(title: "今月の採用", value: "\(viewModel.stats?.thisMonthHires ?? 0)", icon: "checkmark.circle.fill", color: .green)
                            StatCard(title: "評価", value: String(format: "%.1f", viewModel.stats?.averageRating ?? 0), icon: "star.fill", color: .orange)
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                // Quick Actions
                Section("クイックアクション") {
                    NavigationLink(destination: JobCreateView()) {
                        Label("求人作成", systemImage: "plus.circle.fill")
                            .foregroundColor(.blue)
                    }
                    NavigationLink(destination: EmployerApplicationsView()) {
                        Label("応募確認", systemImage: "bell.fill")
                            .foregroundColor(.orange)
                    }
                    NavigationLink(destination: JobTemplatesView()) {
                        Label("テンプレート", systemImage: "doc.on.doc.fill")
                            .foregroundColor(.purple)
                    }
                    NavigationLink(destination: TimesheetBulkApprovalView()) {
                        Label("勤怠一括承認", systemImage: "checkmark.circle.fill")
                            .foregroundColor(.green)
                    }
                }

                // Management
                Section("管理") {
                    NavigationLink(destination: ReliableWorkersView()) {
                        Label("信頼できるワーカー一覧", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    NavigationLink(destination: EmployerAttendanceDashboardView()) {
                        Label("出勤ダッシュボード", systemImage: "person.badge.clock")
                    }
                    NavigationLink(destination: WorkerAvailabilityView()) {
                        Label("ワーカー空き状況", systemImage: "calendar.badge.clock")
                    }
                    NavigationLink(destination: EmployerInvoiceView()) {
                        Label("請求・支払管理", systemImage: "doc.text.below.ecg")
                    }
                    if planManager.canUseDetailedAnalytics {
                        NavigationLink(destination: EmployerDetailedAnalyticsView()) {
                            HStack {
                                Label("詳細分析", systemImage: "chart.bar.xaxis")
                                Spacer()
                                Image(systemName: "crown.fill")
                                    .font(.caption)
                                    .foregroundColor(.yellow)
                            }
                        }
                    } else {
                        HStack {
                            Label("詳細分析", systemImage: "chart.bar.xaxis")
                                .foregroundColor(.gray)
                            Spacer()
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundColor(.yellow)
                            Text("プレミアム")
                                .font(.caption2)
                                .foregroundColor(.yellow)
                        }
                    }
                }

                // Tools
                Section("ツール") {
                    if planManager.canUseBulkMessage {
                        NavigationLink(destination: BulkMessageView(jobId: nil)) {
                            Label("一括メッセージ", systemImage: "paperplane.fill")
                        }
                    } else {
                        HStack {
                            Label("一括メッセージ", systemImage: "paperplane.fill")
                                .foregroundColor(.gray)
                            Spacer()
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Text("スタンダード+")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                    }
                    NavigationLink(destination: CSVExportView()) {
                        Label("データ出力", systemImage: "square.and.arrow.up")
                    }
                }

                // Recent Jobs
                Section {
                    HStack {
                        Text("最近の求人")
                            .font(.headline)
                        Spacer()
                        NavigationLink(destination: EmployerJobsView()) {
                            Text("すべて見る")
                                .font(.caption)
                        }
                    }
                    if viewModel.recentJobs.isEmpty {
                        EnhancedEmptyStateView(
                            icon: "doc.text",
                            title: "まだ求人がありません",
                            message: "最初の求人を作成して\nワーカーを募集しましょう"
                        )
                        .padding(.vertical, 8)
                    } else {
                        ForEach(viewModel.recentJobs.prefix(3)) { job in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(job.title)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                HStack {
                                    Text(job.wageDisplay)
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                    Spacer()
                                    Text(job.statusDisplay)
                                        .font(.caption2)
                                        .foregroundColor(job.status == "active" ? .green : .gray)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("ダッシュボード")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await viewModel.loadData()
                await planManager.loadPlan()
            }
        }
        .task {
            await viewModel.loadData()
            await planManager.loadPlan()
        }
    }
}

struct EmployerJobCard: View {
    let job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(job.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(job.statusDisplay)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(job.status == "active" ? Color.green.opacity(0.1) : Color.gray.opacity(0.1))
                    .foregroundColor(job.status == "active" ? .green : .gray)
                    .clipShape(Capsule())
            }

            HStack {
                Label(job.wageDisplay, systemImage: "yensign.circle")
                    .font(.subheadline)
                    .foregroundColor(.gray)

                Spacer()

                if let applicants = job.currentApplicants {
                    Label("\(applicants)名応募", systemImage: "person.2")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

@MainActor
class EmployerDashboardViewModel: ObservableObject {
    @Published var stats: EmployerStats?
    @Published var recentJobs: [Job] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        errorMessage = nil

        // 並列でStats + 求人を同時取得（速度2倍）
        async let statsResult: EmployerStats? = {
            do { return try await api.getEmployerStats() }
            catch {
                #if DEBUG
                print("[EmployerDashboard] Stats load failed: \(error)")
                #endif
                return nil
            }
        }()

        async let jobsResult: [Job] = {
            do { return try await api.getEmployerJobs() }
            catch {
                #if DEBUG
                print("[EmployerDashboard] Jobs load failed: \(error)")
                #endif
                return []
            }
        }()

        let (loadedStats, loadedJobs) = await (statsResult, jobsResult)
        if let s = loadedStats { stats = s }
        recentJobs = loadedJobs

        isLoading = false
    }
}

struct EmployerQuickActionButton: View {
    let title: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundColor(color)

            Text(title)
                .font(.subheadline)
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct DashMenuRow: View {
    let icon: String
    let color: Color
    let title: String

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(title)
                .font(.subheadline)
                .foregroundColor(.primary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.gray)
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Employer Jobs

struct EmployerJobsView: View {
    @StateObject private var viewModel = EmployerJobsViewModel()
    @ObservedObject private var planManager = PlanManager.shared
    @State private var showingCreateSheet = false
    @State private var selectedJobForQR: Job?
    @State private var repostTargetJob: Job?
    @State private var showRepostSheet = false
    @State private var showLimitAlert = false
    @State private var duplicateTargetJob: Job?
    @State private var cancelTargetJob: Job?
    @State private var showUpgradeSheet = false

    private var maxActiveJobs: Int { planManager.maxJobPostings }

    private var activeJobs: [Job] {
        viewModel.jobs.filter {
            let s = $0.status ?? ""
            return s == "active" || s == "recruiting" || s == "published" || s == "open"
        }
    }
    private var draftJobs: [Job] {
        viewModel.jobs.filter { $0.status == "draft" }
    }
    private var closedJobs: [Job] {
        viewModel.jobs.filter {
            let s = $0.status ?? ""
            return s == "closed" || s == "expired" || s == "cancelled"
        }
    }
    /// フィルターに一致しない求人も表示（新しいステータスが追加された場合に備える）
    private var otherJobs: [Job] {
        let knownStatuses: Set<String> = ["active", "recruiting", "published", "open", "draft", "closed", "expired", "cancelled"]
        return viewModel.jobs.filter { !knownStatuses.contains($0.status ?? "") }
    }

    private var canCreateNewJob: Bool {
        activeJobs.count < maxActiveJobs
    }

    var body: some View {
        List {
            if viewModel.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                if !canCreateNewJob {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text("掲載中の求人が上限（\(maxActiveJobs)件）に達しています")
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                        .padding(.vertical, 4)
                    }
                }
                activeJobsSection
                draftJobsSection
                closedJobsSection
                otherJobsSection
                emptySection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("求人管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: {
                    if canCreateNewJob {
                        showingCreateSheet = true
                    } else {
                        showLimitAlert = true
                    }
                }) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新しい求人を作成")
            }
        }
        .alert("投稿上限", isPresented: $showLimitAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("掲載中の求人は最大\(maxActiveJobs)件までです。新しい求人を作成するには、既存の求人を終了してください。")
        }
        .sheet(isPresented: $showingCreateSheet) {
            JobCreateView(onSuccess: {
                Task { await viewModel.loadData() }
            })
        }
        .sheet(item: $selectedJobForQR) { job in
            JobQRCodeView(job: job)
        }
        .sheet(isPresented: $showRepostSheet) {
            if let job = repostTargetJob {
                RepostJobSheet(job: job, onSuccess: {
                    Task { await viewModel.loadData() }
                })
            }
        }
        .sheet(item: $duplicateTargetJob) { job in
            JobCreateView(duplicateFrom: job, onSuccess: {
                Task { await viewModel.loadData() }
            })
        }
        .sheet(item: $cancelTargetJob) { job in
            ShiftCancellationView(job: job, onCancelled: {
                Task { await viewModel.loadData() }
            })
        }
        .refreshable {
            await viewModel.loadData()
        }
        .task {
            // プランデータを先にロードしてから求人を読み込む
            await planManager.loadPlan()
            await viewModel.loadData()
        }
    }

    @ViewBuilder
    private var activeJobsSection: some View {
        if !activeJobs.isEmpty {
            Section("掲載中") {
                ForEach(activeJobs) { job in
                    NavigationLink(destination: JobEditView(job: job)) {
                        ActiveJobRow(job: job, onQR: { selectedJobForQR = job }, onClose: {
                            Task {
                                do {
                                    _ = try await APIClient.shared.closeJob(jobId: job.id)
                                } catch {
                                    viewModel.errorMessage = "求人の締め切りに失敗しました"
                                }
                                await viewModel.loadData()
                            }
                        }, onDuplicate: { duplicateTargetJob = job },
                           onCancel: { cancelTargetJob = job })
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var draftJobsSection: some View {
        if !draftJobs.isEmpty {
            Section("下書き") {
                ForEach(draftJobs) { job in
                    NavigationLink(destination: JobEditView(job: job)) {
                        EmployerJobRow(job: job)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var closedJobsSection: some View {
        if !closedJobs.isEmpty {
            Section("終了") {
                ForEach(closedJobs) { job in
                    NavigationLink(destination: JobEditView(job: job)) {
                        ClosedJobRow(job: job, onRepost: {
                            repostTargetJob = job
                            showRepostSheet = true
                        }, onDuplicate: { duplicateTargetJob = job })
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var otherJobsSection: some View {
        if !otherJobs.isEmpty {
            Section("その他") {
                ForEach(otherJobs) { job in
                    NavigationLink(destination: JobEditView(job: job)) {
                        EmployerJobRow(job: job)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptySection: some View {
        if viewModel.jobs.isEmpty {
            EnhancedEmptyStateView(
                icon: "doc.text",
                title: "求人がありません",
                message: "求人を作成してワーカーを募集しましょう",
                actionLabel: "求人を作成",
                action: { showingCreateSheet = true }
            )
            .padding()
        }
    }
}

// MARK: - Active Job Row

struct ActiveJobRow: View {
    let job: Job
    let onQR: () -> Void
    let onClose: () -> Void
    var onDuplicate: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    var body: some View {
        EmployerJobRow(job: job)
            .swipeActions(edge: .trailing) {
                Button { onQR() } label: {
                    Label("QR", systemImage: "qrcode")
                }.tint(.blue)
                Button { onClose() } label: {
                    Label("終了", systemImage: "xmark.circle")
                }.tint(.orange)
            }
            .swipeActions(edge: .leading) {
                Button { onCancel?() } label: {
                    Label("キャンセル", systemImage: "xmark.shield")
                }.tint(.red)
            }
            .contextMenu {
                Button { onQR() } label: {
                    Label("チェックインQR表示", systemImage: "qrcode")
                }
                Button { onDuplicate?() } label: {
                    Label("求人を複製", systemImage: "doc.on.doc")
                }
                Button { onClose() } label: {
                    Label("募集を終了", systemImage: "xmark.circle")
                }
                Button(role: .destructive) { onCancel?() } label: {
                    Label("シフトをキャンセル", systemImage: "xmark.shield")
                }
            }
    }
}

// MARK: - Closed Job Row

struct ClosedJobRow: View {
    let job: Job
    let onRepost: () -> Void
    var onDuplicate: (() -> Void)? = nil

    var body: some View {
        EmployerJobRow(job: job)
            .swipeActions(edge: .trailing) {
                Button { onRepost() } label: {
                    Label("再投稿", systemImage: "arrow.clockwise")
                }.tint(.green)
            }
            .contextMenu {
                Button { onRepost() } label: {
                    Label("再投稿する", systemImage: "arrow.clockwise")
                }
                Button { onDuplicate?() } label: {
                    Label("求人を複製", systemImage: "doc.on.doc")
                }
            }
    }
}

// MARK: - Repost Job Sheet

struct RepostJobSheet: View {
    let job: Job
    let onSuccess: () -> Void
    @Environment(\.dismiss) var dismiss
    @State private var workDate = Date()
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.green)
                        Text("求人を再投稿")
                            .font(.title3)
                            .fontWeight(.bold)
                        Text(job.title)
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }

                Section("新しい勤務日") {
                    DatePicker("勤務日", selection: $workDate, in: Date()..., displayedComponents: .date)
                }

                Section("求人情報（前回と同じ）") {
                    LabeledContent("時給", value: "¥\(job.hourlyRate ?? 0)")
                    LabeledContent("勤務時間", value: job.workTime ?? "未設定")
                    LabeledContent("募集人数", value: "\(job.requiredPeople ?? 1)名")
                }

                if let error = errorMessage {
                    Section {
                        Text(error).foregroundColor(.red).font(.caption)
                    }
                }

                Section {
                    Button(action: repost) {
                        if isLoading {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        } else {
                            HStack {
                                Spacer()
                                Label("再投稿する", systemImage: "paperplane.fill")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }

    private func repost() {
        isLoading = true
        errorMessage = nil
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateStr = formatter.string(from: workDate)

        Task {
            do {
                _ = try await APIClient.shared.repostJob(
                    jobId: job.id,
                    workDate: dateStr,
                    hourlyRate: job.hourlyRate,
                    requiredPeople: job.requiredPeople
                )
                await MainActor.run {
                    isLoading = false
                    onSuccess()
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorMessage = "再投稿に失敗しました"
                }
            }
        }
    }
}

// MARK: - Job QR Code View

struct JobQRCodeView: View {
    let job: Job
    @Environment(\.dismiss) var dismiss
    @StateObject private var viewModel = JobQRCodeViewModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(job.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if viewModel.isLoading {
                    ProgressView()
                        .frame(width: 200, height: 200)
                } else if let qrImage = viewModel.qrImage {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 250, height: 250)
                        .background(Color(.systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 10)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 80))
                            .foregroundColor(.gray)
                        Text("QRコードを生成できません")
                            .foregroundColor(.gray)
                    }
                    .frame(width: 250, height: 250)
                }

                VStack(spacing: 8) {
                    Text("出勤チェックイン用QRコード")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    Text("従業員にこのQRコードをスキャンしてもらい\n出勤を記録します")
                        .font(.caption)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                }

                if let token = viewModel.checkInToken {
                    HStack {
                        Text("コード: \(token.prefix(8))...")
                            .font(.caption)
                            .foregroundColor(.gray)

                        Button(action: {
                            UIPasteboard.general.string = token
                        }) {
                            Image(systemName: "doc.on.doc")
                                .foregroundColor(.blue)
                        }
                    }
                    .padding()
                    .background(Color.gray.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button(action: {
                    Task {
                        await viewModel.regenerateQR(jobId: job.id)
                    }
                }) {
                    HStack {
                        Image(systemName: "arrow.clockwise")
                        Text("QRコードを再生成")
                    }
                    .foregroundColor(.blue)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("チェックインQR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let qrImage = viewModel.qrImage {
                        ShareLink(item: Image(uiImage: qrImage), preview: SharePreview("QRコード", image: Image(uiImage: qrImage)))
                    }
                }
            }
        }
        .task {
            await viewModel.loadQR(jobId: job.id)
        }
    }
}

@MainActor
class JobQRCodeViewModel: ObservableObject {
    @Published var qrImage: UIImage?
    @Published var checkInToken: String?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadQR(jobId: String) async {
        isLoading = true
        do {
            let response = try await api.getJobQRCode(jobId: jobId)
            checkInToken = response.token
            qrImage = generateQRCode(from: "\(jobId)|\(response.token)")
            if qrImage == nil {
                errorMessage = "QRコードの生成に失敗しました。再生成してください。"
            }
        } catch {
            errorMessage = "QRコードの取得に失敗しました。再生成してください。"
        }
        isLoading = false
    }

    func regenerateQR(jobId: String) async {
        isLoading = true
        do {
            // 再生成: GET ?regenerate=true で新しいトークンを発行し qr_tokens に保存する
            let response = try await api.getJobQRCode(jobId: jobId, regenerate: true)
            checkInToken = response.token
            qrImage = generateQRCode(from: "\(jobId)|\(response.token)")
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func generateQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }

        let scale = 10.0
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let scaledImage = outputImage.transformed(by: transform)

        if let cgImage = context.createCGImage(scaledImage, from: scaledImage.extent) {
            return UIImage(cgImage: cgImage)
        }

        return nil
    }
}

struct EmployerJobRow: View {
    let job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(job.title)
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                Text(job.statusDisplay)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.1))
                    .foregroundColor(statusColor)
                    .clipShape(Capsule())
            }

            HStack {
                Text(job.wageDisplay)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundColor(.accentColor)

                Spacer()

                if let count = job.currentApplicants, count > 0 {
                    Text("応募者: \(count)名")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor)
                        .clipShape(Capsule())
                }
            }

            if let date = job.workDate {
                Label("勤務日: \(date)", systemImage: "calendar")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    var statusColor: Color {
        switch job.status {
        case "active", "recruiting": return .green
        case "draft": return .orange
        case "closed", "expired": return .gray
        default: return .gray
        }
    }

    var statusText: String {
        switch job.status {
        case "active", "recruiting": return "掲載中"
        case "draft": return "下書き"
        case "closed": return "終了"
        case "expired": return "期限切れ"
        default: return job.status ?? "不明"
        }
    }
}

@MainActor
class EmployerJobsViewModel: ObservableObject {
    @Published var jobs: [Job] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        errorMessage = nil
        do {
            let loadedJobs = try await api.getEmployerJobs()
            jobs = loadedJobs
            #if DEBUG
            print("[EmployerJobs] Loaded \(loadedJobs.count) jobs")
            for job in loadedJobs {
                print("  - \(job.title) [status: \(job.status ?? "nil")]")
            }
            #endif
        } catch {
            #if DEBUG
            print("[EmployerJobs] Load failed: \(error)")
            #endif
            // キャッシュからフォールバック
            if let cached = CacheService.shared.load([Job].self, forKey: "employer_jobs") {
                jobs = cached
            }
        }
        isLoading = false
    }
}

// MARK: - Job Create View

struct JobCreateView: View {
    @Environment(\.dismiss) var dismiss
    var duplicateFrom: Job? = nil
    var onSuccess: (() -> Void)? = nil

    @State private var title = ""
    @State private var description = ""
    @State private var prefecture = ""
    @State private var city = ""
    @State private var address = ""
    @State private var hourlyWage = ""
    @State private var workDateStart = Date()
    @State private var workDateEnd = Date()
    @State private var isMultiDay = false
    @State private var startTime = "09:00"
    @State private var endTime = "18:00"
    @State private var requiredPeople = "1"
    @State private var requirements = ""
    @State private var benefits = ""
    @State private var paymentType: PaymentType = .auto
    @State private var isLoading = false
    @State private var errorMessage: String?

    // New fields for Timee parity
    @State private var dressCode = ""
    @State private var smokingPolicy = "屋内全面禁煙"
    @State private var accessDirections = ""
    @State private var autoMessage = ""
    @State private var breakMinutes = 0

    // Timee parity: additional fields
    @State private var transportationFee = ""
    @State private var requiredItemsText = ""
    @State private var cautionNotes = ""
    @State private var meetingPoint = ""

    // Recurring job
    @State private var isRecurring = false
    @State private var recurringFrequency: RecurringFrequency = .weekly
    @State private var recurringEndDate = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()

    enum RecurringFrequency: String, CaseIterable {
        case daily = "毎日"
        case weekly = "毎週"
        case biweekly = "隔週"
        case monthly = "毎月"
    }

    // Template selection
    @State private var showTemplateSheet = false
    @State private var selectedIndustry: JobIndustry?
    @State private var selectedRole: JobRole?
    @State private var templateApplied = false

    // Image upload states
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var selectedImages: [UIImage] = []
    @State private var thumbnailIndex: Int = 0
    @State private var showImageValidationAlert = false
    @State private var imageValidationMessage = ""

    // Video upload states
    @State private var selectedVideoItem: PhotosPickerItem?
    @State private var selectedVideoURL: URL?
    @State private var videoThumbnail: UIImage?
    @State private var isCompressingVideo = false
    @State private var compressedVideoData: Data?
    @State private var videoDuration: Double = 0
    @State private var showVideoValidationAlert = false
    @State private var videoValidationMessage = ""

    // Preview
    @State private var showPreview = false

    // Platform fee (fetched from backend, default 20%)
    @State private var platformFeePercent: Double = 18.0

    // Auto-save draft（アプリクラッシュや誤操作時のデータ保護）
    @State private var autoSaveTimer: Timer?
    @State private var showDraftRestored = false
    private let draftKey = "job_create_draft"

    var body: some View {
        NavigationStack {
            Form {
                // Template Quick-Fill Section
                Section {
                    Button(action: { showTemplateSheet = true }) {
                        HStack {
                            Image(systemName: "wand.and.stars")
                                .foregroundColor(.blue)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("かんたん自動入力")
                                    .font(.headline)
                                    .foregroundColor(.blue)
                                Text("業種・職種を選ぶだけで内容が自動入力されます")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)

                    if templateApplied, let role = selectedRole {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("\(role.industry.rawValue) > \(role.rawValue) のテンプレートを適用済み")
                                .font(.caption)
                                .foregroundColor(.green)
                        }
                    }
                }

                Section("基本情報") {
                    TextField("求人タイトル", text: $title)
                        .submitLabel(.done)
                        .onChange(of: title) { _, newValue in
                            if newValue.count > 100 { title = String(newValue.prefix(100)) }
                        }

                    if let titleErr = ValidationHelper.textLengthError(title, maxLength: 100, fieldName: "タイトル") {
                        Text(titleErr)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    TextEditor(text: $description)
                        .frame(height: 100)
                        .overlay(
                            Group {
                                if description.isEmpty {
                                    Text("仕事内容の詳細")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                        .onChange(of: description) { _, newValue in
                            if newValue.count > 2000 { description = String(newValue.prefix(2000)) }
                        }
                    Text("\(description.count)/2000")
                        .font(.caption2)
                        .foregroundColor(description.count > 1800 ? .orange : .gray)
                        .frame(maxWidth: .infinity, alignment: .trailing)

                    // 職種カテゴリ（求職者のカテゴリ検索に表示されるために必要）
                    Picker("カテゴリ", selection: $selectedIndustry) {
                        Text("選択してください").tag(nil as JobIndustry?)
                        ForEach(JobIndustry.allCases) { ind in
                            Text(ind.rawValue).tag(ind as JobIndustry?)
                        }
                    }
                }

                // Image Upload Section
                Section("写真（最大5枚）") {
                    if selectedImages.isEmpty {
                        PhotosPicker(
                            selection: $selectedPhotos,
                            maxSelectionCount: 5,
                            matching: .images
                        ) {
                            HStack {
                                Image(systemName: "camera.fill")
                                Text("写真を追加")
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.blue.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(selectedImages.indices, id: \.self) { index in
                                    ZStack(alignment: .topTrailing) {
                                        Image(uiImage: selectedImages[index])
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 100, height: 100)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(thumbnailIndex == index ? Color.blue : Color.clear, lineWidth: 3)
                                            )
                                            .onTapGesture {
                                                thumbnailIndex = index
                                            }

                                        Button(action: {
                                            selectedImages.remove(at: index)
                                            selectedPhotos.remove(at: index)
                                            if thumbnailIndex >= selectedImages.count {
                                                thumbnailIndex = max(0, selectedImages.count - 1)
                                            }
                                        }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(.white)
                                                .background(Circle().fill(Color.red))
                                        }
                                        .offset(x: 8, y: -8)

                                        if thumbnailIndex == index {
                                            Text("表紙")
                                                .font(.caption2)
                                                .fontWeight(.bold)
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.blue)
                                                .clipShape(Capsule())
                                                .offset(y: 80)
                                        }
                                    }
                                }

                                if selectedImages.count < 5 {
                                    PhotosPicker(
                                        selection: $selectedPhotos,
                                        maxSelectionCount: 5,
                                        matching: .images
                                    ) {
                                        VStack {
                                            Image(systemName: "plus")
                                                .font(.title2)
                                            Text("追加")
                                                .font(.caption)
                                        }
                                        .frame(width: 100, height: 100)
                                        .background(Color.gray.opacity(0.1))
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 8)

                        Text("タップして表紙に設定")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                }
                .onChange(of: selectedPhotos) { _, newItems in
                    Task {
                        selectedImages = []
                        for item in newItems {
                            if let data = try? await item.loadTransferable(type: Data.self) {
                                // Validate file size (max 10MB)
                                let maxSize = 10 * 1024 * 1024 // 10MB in bytes
                                if data.count > maxSize {
                                    imageValidationMessage = "画像サイズが大きすぎます。最大10MBまでです。"
                                    showImageValidationAlert = true
                                    continue
                                }

                                // Validate file format (JPEG, PNG)
                                // 原寸(12MP等)のままbase64で送るとJSONが数十MBになりタイムアウトするため長辺1600pxに縮小する
                                guard let image = ImageCache.downsample(data: data, maxPixelSize: 1600) else {
                                    imageValidationMessage = "サポートされていない画像形式です。JPEG、PNGのみ対応しています。"
                                    showImageValidationAlert = true
                                    continue
                                }

                                selectedImages.append(image)
                            }
                        }
                    }
                }

                // Video Upload Section
                Section {
                    if selectedVideoURL == nil {
                        PhotosPicker(
                            selection: $selectedVideoItem,
                            matching: .videos
                        ) {
                            HStack {
                                Image(systemName: "video.fill")
                                Text("動画を追加")
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.purple.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    } else {
                        VStack(spacing: 12) {
                            // Video thumbnail preview
                            ZStack {
                                if let thumbnail = videoThumbnail {
                                    Image(uiImage: thumbnail)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(height: 160)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                } else {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color.gray.opacity(0.2))
                                        .frame(height: 160)
                                }

                                // Play icon overlay
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 44))
                                    .foregroundColor(.white.opacity(0.9))
                                    .shadow(radius: 4)

                                // Duration badge
                                if videoDuration > 0 {
                                    VStack {
                                        Spacer()
                                        HStack {
                                            Spacer()
                                            Text(formatVideoDuration(videoDuration))
                                                .font(.caption2)
                                                .fontWeight(.bold)
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(Color.black.opacity(0.7))
                                                .clipShape(Capsule())
                                                .padding(8)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity)

                            HStack {
                                if isCompressingVideo {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .scaleEffect(0.8)
                                        Text("動画を圧縮中...")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                } else if let data = compressedVideoData {
                                    Text("サイズ: \(formatFileSize(data.count))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Button(action: {
                                    selectedVideoItem = nil
                                    selectedVideoURL = nil
                                    videoThumbnail = nil
                                    compressedVideoData = nil
                                    videoDuration = 0
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "trash")
                                        Text("削除")
                                    }
                                    .font(.caption)
                                    .foregroundColor(.red)
                                }
                            }
                        }
                    }
                } header: {
                    Text("動画（最大1本・60秒以内）")
                } footer: {
                    Text("職場の雰囲気が伝わる短い動画を追加すると、応募率がアップします")
                        .font(.caption2)
                }
                .onChange(of: selectedVideoItem) { _, newItem in
                    guard let newItem = newItem else { return }
                    Task {
                        await loadAndCompressVideo(item: newItem)
                    }
                }
                .alert("動画エラー", isPresented: $showVideoValidationAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(videoValidationMessage)
                }

                Section("勤務地") {
                    Picker("都道府県", selection: $prefecture) {
                        Text("選択してください").tag("")
                        ForEach(Prefecture.all) { pref in
                            Text(pref.name).tag(pref.name)
                        }
                    }
                    TextField("市区町村", text: $city)
                        .submitLabel(.done)
                    TextField("詳細住所", text: $address)
                        .submitLabel(.done)
                }

                Section("勤務条件") {
                    HStack {
                        Text("時給")
                        Spacer()
                        TextField("1200", text: $hourlyWage)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 100)
                        Text("円")
                    }

                    if let wageErr = ValidationHelper.wageError(hourlyWage) {
                        Text(wageErr)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    Toggle("複数日募集", isOn: $isMultiDay)

                    DatePicker("開始日", selection: $workDateStart, in: Date()..., displayedComponents: .date)

                    if isMultiDay {
                        DatePicker("終了日", selection: $workDateEnd, in: workDateStart..., displayedComponents: .date)
                            .onChange(of: workDateStart) { _, newValue in
                                if workDateEnd < newValue {
                                    workDateEnd = newValue
                                }
                            }
                    }

                    HStack {
                        Text("開始時間")
                        Spacer()
                        TextField("09:00", text: $startTime)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                    }

                    if let timeErr = ValidationHelper.timeFormatError(startTime) {
                        Text(timeErr)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    HStack {
                        Text("終了時間")
                        Spacer()
                        TextField("18:00", text: $endTime)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                    }

                    if let timeErr = ValidationHelper.timeFormatError(endTime) {
                        Text(timeErr)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    HStack {
                        Text("募集人数")
                        Spacer()
                        TextField("1", text: $requiredPeople)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Text("名")
                    }

                    // 休憩時間（無給。自動精算で勤務時間から差し引く）
                    Picker("休憩時間", selection: $breakMinutes) {
                        Text("なし").tag(0)
                        Text("15分").tag(15)
                        Text("30分").tag(30)
                        Text("45分").tag(45)
                        Text("60分").tag(60)
                        Text("90分").tag(90)
                    }
                }

                // Recurring Job Section
                Section("定期求人") {
                    Toggle("定期的に繰り返す", isOn: $isRecurring)

                    if isRecurring {
                        Picker("頻度", selection: $recurringFrequency) {
                            ForEach(RecurringFrequency.allCases, id: \.rawValue) { freq in
                                Text(freq.rawValue).tag(freq)
                            }
                        }

                        DatePicker("繰り返し終了日", selection: $recurringEndDate, in: workDateStart..., displayedComponents: .date)

                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .foregroundColor(.blue)
                                .font(.caption)
                            Text("選択した頻度で自動的に求人が再投稿されます")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // Payment Type Section
                Section("支払い方式") {
                    Picker("支払い方式", selection: $paymentType) {
                        ForEach(PaymentType.allCases, id: \.self) { type in
                            Text(type.displayName).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Image(systemName: paymentType == .auto ? "bolt.fill" : "pencil.and.list.clipboard")
                            .foregroundColor(paymentType == .auto ? .blue : .orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(paymentType.displayName)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(paymentType.description)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Fee Breakdown
                if let wage = Int(hourlyWage), wage > 0 {
                    Section("費用見積もり") {
                        let estimatedHours = calculateHours()
                        let workerPay = wage * estimatedHours
                        let feeRate = platformFeePercent / 100.0
                        let fee = Int(Double(workerPay) * feeRate)
                        let subtotal = workerPay + fee
                        // Stripe決済手数料（約3.6%）を事業者に転嫁したカード決済総額（グロスアップ）
                        let stripeRate = 0.036
                        let totalPerPerson = Int((Double(subtotal) / (1.0 - stripeRate)).rounded(.up))
                        let stripeFee = totalPerPerson - subtotal
                        let people = Int(requiredPeople) ?? 1
                        let feeDisplay = platformFeePercent.truncatingRemainder(dividingBy: 1) == 0
                            ? String(format: "%.0f", platformFeePercent)
                            : String(format: "%.1f", platformFeePercent)

                        LabeledContent("ワーカーへの報酬", value: "¥\(workerPay.formatted())")
                        LabeledContent("プラットフォーム手数料（\(feeDisplay)%）", value: "¥\(fee.formatted())")
                            .foregroundColor(.orange)
                        LabeledContent("カード決済手数料（3.6%）", value: "¥\(stripeFee.formatted())")
                            .foregroundColor(.orange)
                        LabeledContent("1人あたりお支払い額", value: "¥\(totalPerPerson.formatted())")
                            .fontWeight(.semibold)
                        if people > 1 {
                            LabeledContent("総額（\(people)名）", value: "¥\((totalPerPerson * people).formatted())")
                                .fontWeight(.bold)
                                .foregroundColor(.blue)
                        }

                        Text("※ お支払い額 = ワーカー報酬 + プラットフォーム手数料\(feeDisplay)% + カード決済手数料3.6%")
                            .font(.caption2)
                            .foregroundColor(.gray)
                    }
                }

                Section("応募条件（任意）") {
                    TextEditor(text: $requirements)
                        .frame(height: 80)
                        .overlay(
                            Group {
                                if requirements.isEmpty {
                                    Text("例：未経験歓迎 / 18歳以上 / 日本語での接客が可能な方")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section("待遇・福利厚生（任意）") {
                    TextEditor(text: $benefits)
                        .frame(height: 80)
                        .overlay(
                            Group {
                                if benefits.isEmpty {
                                    Text("例：交通費支給 / まかない付き / 制服貸与")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section(header: Text("服装規定"), footer: Text("ワーカーが当日の準備をしやすくなります")) {
                    TextEditor(text: $dressCode)
                        .frame(height: 60)
                        .overlay(
                            Group {
                                if dressCode.isEmpty {
                                    Text("例：制服貸与 / 黒いパンツ・靴は持参")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section(header: Text("交通費"), footer: Text("交通費支給がある場合に記入してください")) {
                    HStack {
                        Text("¥")
                            .foregroundColor(.secondary)
                        TextField("例: 1000", text: $transportationFee)
                            .keyboardType(.numberPad)
                        Text("円まで支給")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("持ち物"), footer: Text("1行に1つずつ記入してください（改行で区切り）")) {
                    TextEditor(text: $requiredItemsText)
                        .frame(height: 80)
                        .overlay(
                            Group {
                                if requiredItemsText.isEmpty {
                                    Text("例：\n身分証明書\n筆記用具\n動きやすい靴")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section(header: Text("注意事項・禁止事項"), footer: Text("当日の注意点やルールを記載してください")) {
                    TextEditor(text: $cautionNotes)
                        .frame(height: 80)
                        .overlay(
                            Group {
                                if cautionNotes.isEmpty {
                                    Text("例：\n・遅刻厳禁\n・ネイル・アクセサリー禁止\n・撮影禁止")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section("受動喫煙対策") {
                    Picker("喫煙対策", selection: $smokingPolicy) {
                        Text("屋内全面禁煙").tag("屋内全面禁煙")
                        Text("屋内全面禁煙（喫煙所あり）").tag("屋内全面禁煙（屋外喫煙所あり）")
                        Text("分煙").tag("分煙")
                        Text("喫煙可").tag("喫煙可")
                    }
                }

                Section(header: Text("集合場所"), footer: Text("最寄駅からの行き方や集合場所を記載すると到着がスムーズです")) {
                    TextEditor(text: $meetingPoint)
                        .frame(height: 60)
                        .overlay(
                            Group {
                                if meetingPoint.isEmpty {
                                    Text("例：ビル正面入口前に集合")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section(header: Text("アクセス"), footer: Text("最寄駅からの道順など")) {
                    TextEditor(text: $accessDirections)
                        .frame(height: 80)
                        .overlay(
                            Group {
                                if accessDirections.isEmpty {
                                    Text("例：JR〇〇駅北口から徒歩5分。ビル裏のスタッフ入口から入ってください。")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                Section(header: Text("承認後の自動メッセージ"), footer: Text("応募を承認したとき自動でワーカーに送信されます")) {
                    TextEditor(text: $autoMessage)
                        .frame(height: 100)
                        .overlay(
                            Group {
                                if autoMessage.isEmpty {
                                    Text("例：ご応募ありがとうございます！当日は黒いパンツと靴でお越しください。集合場所は...")
                                        .foregroundColor(.gray.opacity(0.5))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                            },
                            alignment: .topLeading
                        )
                }

                if let error = errorMessage {
                    Section {
                        Text(error)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    // プレビューボタン
                    Button(action: { showPreview = true }) {
                        HStack {
                            Image(systemName: "eye.fill")
                            Text("プレビュー")
                        }
                        .frame(maxWidth: .infinity)
                        .foregroundColor(.blue)
                    }
                    .disabled(!isValid)

                    // 作成ボタン
                    Button(action: createJob) {
                        if isLoading {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Text("求人を作成")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!isValid || isLoading)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(duplicateFrom != nil ? "求人を複製" : "求人作成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
            .alert("画像エラー", isPresented: $showImageValidationAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(imageValidationMessage)
            }
            .sheet(isPresented: $showTemplateSheet) {
                JobTemplateSelectionSheet(onSelect: { role in
                    applyTemplate(role)
                    showTemplateSheet = false
                })
            }
            .sheet(isPresented: $showPreview) {
                JobPreviewSheet(
                    title: title,
                    description: description,
                    hourlyWage: hourlyWage,
                    prefecture: prefecture,
                    city: city,
                    address: address,
                    startTime: startTime,
                    endTime: endTime,
                    requiredPeople: requiredPeople,
                    requirements: requirements,
                    benefits: benefits,
                    dressCode: dressCode,
                    transportationFee: transportationFee,
                    requiredItems: requiredItemsText,
                    cautionNotes: cautionNotes,
                    meetingPoint: meetingPoint,
                    images: selectedImages
                )
            }
            .onAppear {
                if let job = duplicateFrom {
                    title = job.title + "（コピー）"
                    description = job.description ?? ""
                    prefecture = job.prefecture ?? ""
                    city = job.city ?? ""
                    address = job.address ?? ""
                    if let hw = job.hourlyWage { hourlyWage = String(hw) }
                    startTime = job.startTime ?? "09:00"
                    endTime = job.endTime ?? "18:00"
                    requiredPeople = String(job.requiredPeople ?? 1)
                    requirements = job.requirements ?? ""
                    benefits = job.benefits ?? ""
                } else {
                    // 前回保存したドラフトを復元
                    restoreDraft()
                }
                // バックエンドから手数料率を取得
                Task {
                    if let response = try? await APIClient.shared.getPlatformFeePercent() {
                        platformFeePercent = response.platformFeePercent
                    }
                }
                // 勤務地が空なら、登録済みの店舗情報（都道府県・市区町村・住所）を自動で入れる
                Task {
                    guard prefecture.isEmpty && city.isEmpty && address.isEmpty else { return }
                    if let p = try? await APIClient.shared.getEmployerProfile() {
                        if prefecture.isEmpty, let v = p.prefecture, !v.isEmpty { prefecture = v }
                        if city.isEmpty, let v = p.city, !v.isEmpty { city = v }
                        if address.isEmpty, let v = p.address, !v.isEmpty { address = v }
                    }
                }
                // 5秒ごとに自動下書き保存
                autoSaveTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
                    saveDraft()
                }
            }
            .onDisappear {
                autoSaveTimer?.invalidate()
                autoSaveTimer = nil
                saveDraft()
            }
        }
    }

    // MARK: - Draft Persistence（下書き自動保存）

    private func saveDraft() {
        // 空フォームは保存しない
        guard !title.isEmpty || !description.isEmpty || !hourlyWage.isEmpty else { return }
        let draft: [String: Any] = [
            "title": title,
            "description": description,
            "prefecture": prefecture,
            "city": city,
            "address": address,
            "hourlyWage": hourlyWage,
            "startTime": startTime,
            "endTime": endTime,
            "requiredPeople": requiredPeople,
            "requirements": requirements,
            "benefits": benefits,
            "dressCode": dressCode,
            "smokingPolicy": smokingPolicy,
            "accessDirections": accessDirections,
            "autoMessage": autoMessage,
            "transportationFee": transportationFee,
            "requiredItemsText": requiredItemsText,
            "cautionNotes": cautionNotes,
            "meetingPoint": meetingPoint,
            "savedAt": ISO8601DateFormatter().string(from: Date())
        ]
        UserDefaults.standard.set(draft, forKey: draftKey)
    }

    private func restoreDraft() {
        guard let draft = UserDefaults.standard.dictionary(forKey: draftKey) else { return }
        showDraftRestored = true
        title = draft["title"] as? String ?? ""
        description = draft["description"] as? String ?? ""
        prefecture = draft["prefecture"] as? String ?? ""
        city = draft["city"] as? String ?? ""
        address = draft["address"] as? String ?? ""
        hourlyWage = draft["hourlyWage"] as? String ?? ""
        startTime = draft["startTime"] as? String ?? "09:00"
        endTime = draft["endTime"] as? String ?? "18:00"
        requiredPeople = draft["requiredPeople"] as? String ?? "1"
        requirements = draft["requirements"] as? String ?? ""
        benefits = draft["benefits"] as? String ?? ""
        dressCode = draft["dressCode"] as? String ?? ""
        smokingPolicy = draft["smokingPolicy"] as? String ?? "屋内全面禁煙"
        accessDirections = draft["accessDirections"] as? String ?? ""
        autoMessage = draft["autoMessage"] as? String ?? ""
        transportationFee = draft["transportationFee"] as? String ?? ""
        requiredItemsText = draft["requiredItemsText"] as? String ?? ""
        cautionNotes = draft["cautionNotes"] as? String ?? ""
        meetingPoint = draft["meetingPoint"] as? String ?? ""
    }

    private func clearDraft() {
        UserDefaults.standard.removeObject(forKey: draftKey)
    }

    private func applyTemplate(_ role: JobRole) {
        let t = JobPostTemplate.template(for: role)
        selectedRole = role
        selectedIndustry = role.industry
        title = t.title
        description = t.description
        requirements = t.requirements
        benefits = t.benefits
        dressCode = t.dressCode
        smokingPolicy = t.smokingPolicy
        hourlyWage = String(t.defaultWage)
        startTime = t.startTime
        endTime = t.endTime
        autoMessage = t.autoMessage
        templateApplied = true
    }

    var isValid: Bool {
        !title.isEmpty && title.count <= 100 &&
        !description.isEmpty && description.count <= 2000 &&
        !prefecture.isEmpty && !city.isEmpty &&
        !hourlyWage.isEmpty && ValidationHelper.isValidWage(hourlyWage) &&
        !startTime.isEmpty && ValidationHelper.isValidTimeFormat(startTime) &&
        !endTime.isEmpty && ValidationHelper.isValidTimeFormat(endTime) &&
        !requiredPeople.isEmpty && Int(requiredPeople) != nil
    }

    private func calculateHours() -> Int {
        let parts1 = startTime.split(separator: ":").compactMap { Int($0) }
        let parts2 = endTime.split(separator: ":").compactMap { Int($0) }
        guard parts1.count >= 2, parts2.count >= 2 else { return 8 }
        let start = parts1[0] * 60 + parts1[1]
        let end = parts2[0] * 60 + parts2[1]
        let diff = end > start ? end - start : (end + 24 * 60) - start
        return max(1, diff / 60)
    }

    func createJob() {
        isLoading = true
        errorMessage = nil

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let workDateStr = dateFormatter.string(from: workDateStart)
        let workDateEndStr = isMultiDay ? dateFormatter.string(from: workDateEnd) : nil

        Task {
            do {
                // Convert images to base64
                var imageBase64Strings: [String] = []
                for image in selectedImages {
                    if let data = image.jpegData(compressionQuality: 0.7) {
                        imageBase64Strings.append(data.base64EncodedString())
                    }
                }

                // Build description with additional details
                var fullDescription = description
                if !dressCode.isEmpty {
                    fullDescription += "\n\n【服装規定】\n\(dressCode)"
                }
                if !requiredItemsText.isEmpty {
                    fullDescription += "\n\n【持ち物】\n\(requiredItemsText)"
                }
                if !cautionNotes.isEmpty {
                    fullDescription += "\n\n【注意事項】\n\(cautionNotes)"
                }
                fullDescription += "\n\n【受動喫煙対策】\n\(smokingPolicy)"
                if !meetingPoint.isEmpty {
                    fullDescription += "\n\n【集合場所】\n\(meetingPoint)"
                }
                if !accessDirections.isEmpty {
                    fullDescription += "\n\n【アクセス】\n\(accessDirections)"
                }
                if !transportationFee.isEmpty, let fee = Int(transportationFee), fee > 0 {
                    fullDescription += "\n\n【交通費】\n¥\(fee.formatted())まで支給"
                }
                if breakMinutes > 0 {
                    fullDescription += "\n\n【休憩】\n\(breakMinutes)分（無給）"
                }
                let recurrenceFreq: String? = {
                    guard isRecurring else { return nil }
                    switch recurringFrequency {
                    case .daily: return "daily"
                    case .weekly: return "weekly"
                    case .biweekly: return "biweekly"
                    case .monthly: return "monthly"
                    }
                }()

                let createdJob = try await APIClient.shared.createJobWithImages(
                    title: title,
                    description: fullDescription,
                    prefecture: prefecture,
                    city: city,
                    address: address.isEmpty ? nil : address,
                    hourlyWage: Int(hourlyWage),
                    dailyWage: nil,
                    workDate: workDateStr,
                    workDateEnd: workDateEndStr,
                    startTime: startTime,
                    endTime: endTime,
                    requiredPeople: Int(requiredPeople) ?? 1,
                    categories: selectedIndustry.map { [$0.rawValue] },
                    requirements: requirements.isEmpty ? nil : requirements,
                    benefits: benefits.isEmpty ? nil : benefits,
                    images: imageBase64Strings,
                    thumbnailIndex: thumbnailIndex,
                    paymentType: paymentType.rawValue,
                    videoBase64: compressedVideoData?.base64EncodedString(),
                    transportationFee: Int(transportationFee),
                    dressCode: dressCode,
                    accessInfo: [meetingPoint, accessDirections].filter { !$0.isEmpty }.joined(separator: " / "),
                    itemsToBring: requiredItemsText,
                    breakMinutes: breakMinutes,
                    autoMessage: autoMessage.trimmingCharacters(in: .whitespacesAndNewlines),
                    recurrenceFrequency: recurrenceFreq,
                    recurrenceEndDate: isRecurring ? dateFormatter.string(from: recurringEndDate) : nil
                )
                // 作成後に自動公開（求職者にすぐ表示される）
                _ = try? await APIClient.shared.publishJob(jobId: createdJob.id)
                clearDraft()
                onSuccess?()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    // MARK: - Video Helpers

    private func loadAndCompressVideo(item: PhotosPickerItem) async {
        isCompressingVideo = true
        selectedVideoURL = nil
        videoThumbnail = nil
        compressedVideoData = nil
        videoDuration = 0

        do {
            guard let movie = try await item.loadTransferable(type: VideoTransferable.self) else {
                videoValidationMessage = "動画の読み込みに失敗しました"
                showVideoValidationAlert = true
                isCompressingVideo = false
                return
            }

            let url = movie.url
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let durationSeconds = CMTimeGetSeconds(duration)

            // 60秒制限
            if durationSeconds > 60 {
                videoValidationMessage = "動画は60秒以内にしてください（現在: \(Int(durationSeconds))秒）"
                showVideoValidationAlert = true
                selectedVideoItem = nil
                isCompressingVideo = false
                return
            }

            videoDuration = durationSeconds

            // サムネイル生成
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 400, height: 400)
            if let cgImage = try? await generator.image(at: .zero).image {
                videoThumbnail = UIImage(cgImage: cgImage)
            }

            selectedVideoURL = url

            // 動画を圧縮 (720p, medium quality)
            let compressedData = try await compressVideo(url: url)

            // 10MB制限（サーバーはDB1件16MBまで。base64化で約1.33倍になるため10MBを上限にする）
            let maxSize = 10 * 1024 * 1024
            if compressedData.count > maxSize {
                videoValidationMessage = "動画ファイルが大きすぎます（最大10MB）。30秒程度の短い動画をお試しください。"
                showVideoValidationAlert = true
                selectedVideoItem = nil
                selectedVideoURL = nil
                videoThumbnail = nil
                isCompressingVideo = false
                return
            }

            compressedVideoData = compressedData
        } catch {
            videoValidationMessage = "動画の処理に失敗しました: \(error.localizedDescription)"
            showVideoValidationAlert = true
            selectedVideoItem = nil
        }

        isCompressingVideo = false
    }

    private func compressVideo(url: URL) async throws -> Data {
        let asset = AVURLAsset(url: url)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")

        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else {
            return try Data(contentsOf: url)
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.shouldOptimizeForNetworkUse = true

        await exportSession.export()

        guard exportSession.status == .completed else {
            if let error = exportSession.error {
                throw error
            }
            return try Data(contentsOf: url)
        }

        let data = try Data(contentsOf: outputURL)
        try? FileManager.default.removeItem(at: outputURL)
        return data
    }

    private func formatVideoDuration(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func formatFileSize(_ bytes: Int) -> String {
        if bytes < 1024 * 1024 {
            return String(format: "%.0f KB", Double(bytes) / 1024)
        }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}

// MARK: - Job Preview Sheet

struct JobPreviewSheet: View {
    let title: String
    let description: String
    let hourlyWage: String
    let prefecture: String
    let city: String
    let address: String
    let startTime: String
    let endTime: String
    let requiredPeople: String
    let requirements: String
    let benefits: String
    let dressCode: String
    let transportationFee: String
    let requiredItems: String
    let cautionNotes: String
    let meetingPoint: String
    let images: [UIImage]

    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Images
                    if !images.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(images.indices, id: \.self) { i in
                                    Image(uiImage: images[i])
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: UIScreen.main.bounds.width, height: 200)
                                        .clipped()
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        // Title
                        Text(title)
                            .font(.title2)
                            .fontWeight(.bold)

                        // Key info cards
                        HStack(spacing: 12) {
                            previewInfoCard(title: "給与", value: "¥\(hourlyWage)/時", icon: "yensign.circle.fill", color: .green)
                            previewInfoCard(title: "時間", value: "\(startTime)〜\(endTime)", icon: "clock.fill", color: .orange)
                        }
                        HStack(spacing: 12) {
                            previewInfoCard(title: "場所", value: "\(prefecture) \(city)", icon: "mappin.circle.fill", color: .red)
                            previewInfoCard(title: "募集", value: "\(requiredPeople)名", icon: "person.2.fill", color: .purple)
                        }

                        Divider()

                        // Description
                        Text("仕事内容")
                            .font(.headline)
                        Text(description.isEmpty ? "（未入力）" : description)
                            .font(.body)
                            .foregroundColor(description.isEmpty ? .red : .secondary)

                        // Transportation
                        if !transportationFee.isEmpty {
                            Divider()
                            HStack(spacing: 8) {
                                Image(systemName: "tram.fill")
                                    .foregroundColor(.blue)
                                Text("交通費: ¥\(transportationFee)まで支給")
                                    .font(.subheadline)
                            }
                        }

                        // Dress code
                        if !dressCode.isEmpty {
                            Divider()
                            Text("服装規定")
                                .font(.headline)
                            Text(dressCode)
                                .font(.body)
                                .foregroundColor(.secondary)
                        }

                        // Required items
                        if !requiredItems.isEmpty {
                            Divider()
                            Text("持ち物")
                                .font(.headline)
                            let items = requiredItems.components(separatedBy: .newlines).filter { !$0.isEmpty }
                            ForEach(items, id: \.self) { item in
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle")
                                        .font(.caption)
                                        .foregroundColor(.blue)
                                    Text(item)
                                        .font(.body)
                                }
                            }
                        }

                        // Caution notes
                        if !cautionNotes.isEmpty {
                            Divider()
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text("注意事項")
                                    .font(.headline)
                            }
                            Text(cautionNotes)
                                .font(.body)
                                .foregroundColor(.secondary)
                        }

                        // Meeting point
                        if !meetingPoint.isEmpty {
                            Divider()
                            Text("集合場所")
                                .font(.headline)
                            Text(meetingPoint)
                                .font(.body)
                                .foregroundColor(.secondary)
                        }

                        // Requirements
                        if !requirements.isEmpty {
                            Divider()
                            Text("応募条件")
                                .font(.headline)
                            Text(requirements)
                                .font(.body)
                                .foregroundColor(.secondary)
                        }

                        // Benefits
                        if !benefits.isEmpty {
                            Divider()
                            Text("待遇・福利厚生")
                                .font(.headline)
                            Text(benefits)
                                .font(.body)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal)

                    Spacer().frame(height: 40)
                }
            }
            .navigationTitle("プレビュー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .overlay(alignment: .top) {
                HStack(spacing: 8) {
                    Image(systemName: "eye.fill")
                    Text("これは求職者に表示されるプレビューです")
                }
                .font(.caption)
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.9))
                .clipShape(Capsule())
                .padding(.top, 4)
            }
        }
    }

    private func previewInfoCard(title: String, value: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
            Text(title)
                .font(.caption)
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.gray.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Video Transferable

struct VideoTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("mp4")
            try FileManager.default.copyItem(at: received.file, to: tempURL)
            return Self(url: tempURL)
        }
    }
}

// MARK: - Job Template Selection Sheet

struct JobTemplateSelectionSheet: View {
    let onSelect: (JobRole) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var selectedIndustry: JobIndustry?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Header
                    VStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 40))
                            .foregroundColor(.blue)
                        Text("かんたん自動入力")
                            .font(.title2)
                            .fontWeight(.bold)
                        Text("業種と職種を選ぶだけで\n求人内容が自動で入力されます")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 8)

                    if selectedIndustry == nil {
                        // Industry Selection Grid
                        VStack(alignment: .leading, spacing: 12) {
                            Text("業種を選択")
                                .font(.headline)
                                .padding(.horizontal)

                            LazyVGrid(columns: [
                                GridItem(.flexible()),
                                GridItem(.flexible()),
                                GridItem(.flexible())
                            ], spacing: 12) {
                                ForEach(JobIndustry.allCases) { industry in
                                    Button(action: {
                                        withAnimation(.spring(response: 0.3)) {
                                            selectedIndustry = industry
                                        }
                                    }) {
                                        VStack(spacing: 8) {
                                            Image(systemName: industry.icon)
                                                .font(.title2)
                                            Text(industry.rawValue)
                                                .font(.caption)
                                                .fontWeight(.medium)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 16)
                                        .background(Color.blue.opacity(0.08))
                                        .foregroundColor(.blue)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    } else {
                        // Role Selection for chosen industry
                        VStack(alignment: .leading, spacing: 12) {
                            Button(action: {
                                withAnimation(.spring(response: 0.3)) {
                                    selectedIndustry = nil
                                }
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "chevron.left")
                                    Text("業種を変更")
                                }
                                .font(.subheadline)
                                .foregroundColor(.blue)
                            }
                            .padding(.horizontal)

                            if let industry = selectedIndustry {
                                HStack {
                                    Image(systemName: industry.icon)
                                        .foregroundColor(.blue)
                                    Text(industry.rawValue)
                                        .font(.headline)
                                }
                                .padding(.horizontal)

                                Text("職種を選択")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal)

                                let roles = JobRole.roles(for: industry)
                            ForEach(roles) { role in
                                Button(action: { onSelect(role) }) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(role.rawValue)
                                                .font(.headline)
                                                .foregroundColor(.primary)
                                            let t = JobPostTemplate.template(for: role)
                                            Text("時給 ¥\(t.defaultWage) / \(t.startTime)〜\(t.endTime)")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.right.circle.fill")
                                            .foregroundColor(.blue)
                                            .font(.title3)
                                    }
                                    .padding()
                                    .background(Color(.systemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal)
                            }
                            }
                        }
                    }
                }
                .padding(.vertical)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("テンプレート")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Job Edit View

struct JobEditView: View {
    let job: Job
    @Environment(\.dismiss) var dismiss
    @State private var title: String
    @State private var description: String
    @State private var hourlyWage: String
    @State private var prefecture: String
    @State private var city: String
    @State private var address: String
    @State private var startTime: String
    @State private var endTime: String
    @State private var requiredPeople: String
    @State private var requirements: String
    @State private var benefits: String
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showDeleteConfirmation = false
    @State private var showSavedBanner = false
    @State private var showPauseConfirmation = false

    init(job: Job) {
        self.job = job
        _title = State(initialValue: job.title)
        _description = State(initialValue: job.description ?? "")
        _hourlyWage = State(initialValue: job.hourlyWage.map { String($0) } ?? "")
        _prefecture = State(initialValue: job.prefecture ?? "")
        _city = State(initialValue: job.city ?? "")
        _address = State(initialValue: job.address ?? "")
        _startTime = State(initialValue: job.startTime ?? "")
        _endTime = State(initialValue: job.endTime ?? "")
        _requiredPeople = State(initialValue: job.requiredPeople.map { String($0) } ?? "1")
        _requirements = State(initialValue: job.requirements ?? "")
        _benefits = State(initialValue: job.benefits ?? "")
    }

    var body: some View {
        ZStack(alignment: .top) {
        Form {
            Section("基本情報") {
                TextField("タイトル", text: $title)
                TextEditor(text: $description)
                    .frame(height: 120)
            }

            Section("給与") {
                HStack {
                    Text("¥")
                        .foregroundColor(.secondary)
                    TextField("時給", text: $hourlyWage)
                        .keyboardType(.numberPad)
                    Text("/時間")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            Section("勤務地") {
                Picker("都道府県", selection: $prefecture) {
                    Text("選択してください").tag("")
                    ForEach(Prefecture.all) { pref in
                        Text(pref.name).tag(pref.name)
                    }
                }
                TextField("市区町村", text: $city)
                TextField("詳細住所", text: $address)
            }

            Section("勤務時間") {
                HStack {
                    TextField("開始", text: $startTime)
                        .frame(maxWidth: .infinity)
                    Text("〜")
                        .foregroundColor(.secondary)
                    TextField("終了", text: $endTime)
                        .frame(maxWidth: .infinity)
                }
                if let date = job.workDate {
                    LabeledContent("勤務日", value: date)
                }
            }

            Section("募集人数") {
                HStack {
                    TextField("人数", text: $requiredPeople)
                        .keyboardType(.numberPad)
                        .frame(width: 60)
                    Text("名")
                        .foregroundColor(.secondary)
                }
            }

            Section("応募条件") {
                TextEditor(text: $requirements)
                    .frame(height: 80)
                    .overlay(
                        Group {
                            if requirements.isEmpty {
                                Text("応募条件（任意）")
                                    .foregroundColor(.gray.opacity(0.5))
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                            }
                        },
                        alignment: .topLeading
                    )
            }

            Section("待遇・福利厚生") {
                TextEditor(text: $benefits)
                    .frame(height: 80)
                    .overlay(
                        Group {
                            if benefits.isEmpty {
                                Text("待遇・福利厚生（任意）")
                                    .foregroundColor(.gray.opacity(0.5))
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                            }
                        },
                        alignment: .topLeading
                    )
            }

            if let error = errorMessage {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.red)
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }
            }

            // Status actions
            Section {
                if job.status == "draft" {
                    Button(action: { publishJob() }) {
                        HStack {
                            Image(systemName: "paperplane.fill")
                            Text("公開する")
                        }
                        .foregroundColor(.green)
                    }
                    .disabled(isLoading)
                } else if job.status == "active" || job.status == "published" {
                    Button(action: { showPauseConfirmation = true }) {
                        HStack {
                            Image(systemName: "pause.circle.fill")
                            Text("一時停止")
                        }
                        .foregroundColor(.orange)
                    }
                    .disabled(isLoading)
                } else if job.status == "paused" {
                    Button(action: { resumeJob() }) {
                        HStack {
                            Image(systemName: "play.circle.fill")
                            Text("再開する")
                        }
                        .foregroundColor(.green)
                    }
                    .disabled(isLoading)
                }
            }

            Section {
                Button("削除", role: .destructive) {
                    showDeleteConfirmation = true
                }
                .disabled(isLoading)
            }
        }
        .scrollDismissesKeyboard(.interactively)

            // 保存完了バナー
            if showSavedBanner {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.white)
                    Text("保存完了")
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color.green)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(1)
            }
        }
        .animation(.spring(response: 0.4), value: showSavedBanner)
        .navigationTitle("求人編集")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存") {
                    saveJob()
                }
                .fontWeight(.semibold)
                .disabled(isLoading || title.isEmpty)
            }
        }
        .alert("求人を削除", isPresented: $showDeleteConfirmation) {
            Button("キャンセル", role: .cancel) {}
            Button("削除する", role: .destructive) {
                deleteJob()
            }
        } message: {
            Text("この求人を削除しますか？この操作は取り消せません。")
        }
        .alert("求人を一時停止", isPresented: $showPauseConfirmation) {
            Button("キャンセル", role: .cancel) {}
            Button("一時停止する") {
                pauseJob()
            }
        } message: {
            Text("この求人への新規応募を一時的に停止します。いつでも再開できます。")
        }
    }

    func saveJob() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                var updates: [String: Any] = ["title": title]
                if !description.isEmpty { updates["description"] = description }
                // バックエンドの更新許可リストは hourly_rate / work_time_start / work_time_end。
                // 旧キー(hourly_wage/start_time/end_time)は無視されるため両方送る。
                if let wage = Int(hourlyWage) { updates["hourly_wage"] = wage; updates["hourly_rate"] = wage }
                if !prefecture.isEmpty { updates["prefecture"] = prefecture }
                if !city.isEmpty { updates["city"] = city }
                if !address.isEmpty { updates["address"] = address }
                if !startTime.isEmpty { updates["start_time"] = startTime; updates["work_time_start"] = startTime }
                if !endTime.isEmpty { updates["end_time"] = endTime; updates["work_time_end"] = endTime }
                if let people = Int(requiredPeople) { updates["required_people"] = people }
                if !requirements.isEmpty { updates["requirements"] = requirements }
                if !benefits.isEmpty { updates["benefits"] = benefits }

                _ = try await APIClient.shared.updateJob(jobId: job.id, updates: updates)

                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.success)
                showSavedBanner = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation { showSavedBanner = false }
                    dismiss()
                }
            } catch {
                errorMessage = "保存に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }

    func publishJob() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                _ = try await APIClient.shared.publishJob(jobId: job.id)
                dismiss()
            } catch {
                errorMessage = "公開に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }

    func pauseJob() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                _ = try await APIClient.shared.updateJob(jobId: job.id, updates: ["status": "paused"])
                dismiss()
            } catch {
                errorMessage = "一時停止に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }

    func resumeJob() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                _ = try await APIClient.shared.updateJob(jobId: job.id, updates: ["status": "active"])
                dismiss()
            } catch {
                errorMessage = "再開に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }

    func deleteJob() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                _ = try await APIClient.shared.deleteJob(jobId: job.id)
                dismiss()
            } catch {
                errorMessage = "削除に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }
}

// MARK: - Employer Applications

struct EmployerApplicationsView: View {
    @StateObject private var viewModel = EmployerApplicationsViewModel()
    @State private var noShowTargetApplication: Application?
    @State private var showNoShowConfirmation = false
    @State private var noShowSuccessMessage: String?

    var body: some View {
        List {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else {
                if let successMsg = noShowSuccessMessage {
                    Section {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text(successMsg)
                                .font(.caption)
                                .foregroundColor(.green)
                        }
                    }
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }

                // Pending Applications
                let pending = viewModel.applications.filter { $0.status == "pending" }
                if !pending.isEmpty {
                    Section("未対応") {
                        ForEach(pending) { application in
                            ApplicationReviewRow(
                                application: application,
                                onApprove: { await viewModel.approve(application) },
                                onReject: { await viewModel.reject(application) }
                            )
                        }
                    }
                }

                // Accepted Applications
                let accepted = viewModel.applications.filter { $0.status == "accepted" }
                if !accepted.isEmpty {
                    Section("承認済み") {
                        ForEach(accepted) { application in
                            AcceptedApplicationRow(
                                application: application,
                                onReportNoShow: {
                                    noShowTargetApplication = application
                                    showNoShowConfirmation = true
                                }
                            )
                        }
                    }
                }

                // Other Applications
                let others = viewModel.applications.filter { $0.status != "pending" && $0.status != "accepted" }
                if !others.isEmpty {
                    Section("その他") {
                        ForEach(others) { application in
                            ApplicationInfoRow(application: application)
                        }
                    }
                }

                if viewModel.applications.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2")
                            .font(.largeTitle)
                            .foregroundColor(.gray)
                        Text("応募はまだありません")
                            .foregroundColor(.gray)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("応募確認")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.loadData()
        }
        .task {
            await viewModel.loadData()
        }
        .alert("承認完了", isPresented: $viewModel.showApprovalSuccess) {
            if let chatRoom = viewModel.approvedChatRoom {
                NavigationLink("メッセージを送る", destination: ChatRoomView(roomId: chatRoom.id, room: chatRoom))
            }
            Button("OK", role: .cancel) {
                viewModel.approvedChatRoom = nil
            }
        } message: {
            Text("\(viewModel.approvedApplicantName ?? "ワーカー")を承認しました！\n相手に通知が送信されました。メッセージで連絡できます。")
        }
        .alert("無断欠勤を報告", isPresented: $showNoShowConfirmation) {
            Button("報告する", role: .destructive) {
                if let application = noShowTargetApplication {
                    Task {
                        await viewModel.reportNoShow(application)
                        noShowSuccessMessage = "\(application.applicantName ?? "ワーカー")の無断欠勤を報告しました"
                        // Auto-dismiss success message after 3 seconds
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            noShowSuccessMessage = nil
                        }
                    }
                }
            }
            Button("キャンセル", role: .cancel) {
                noShowTargetApplication = nil
            }
        } message: {
            if let application = noShowTargetApplication {
                Text("\(application.applicantName ?? "このワーカー")がチェックインせずに欠勤したことを報告しますか？\n\nこの操作はワーカーのペナルティに影響します。")
            }
        }
    }
}

struct AcceptedApplicationRow: View {
    let application: Application
    let onReportNoShow: () -> Void

    private var hasCheckedIn: Bool {
        application.checkInTime != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ApplicationInfoRow(application: application)

            HStack(spacing: 8) {
                // メッセージボタン: 合成IDではなく実ルームを作成/取得してから開く
                NavigationLink(destination: EmployerChatLoaderView(application: application)) {
                    HStack(spacing: 6) {
                        Image(systemName: "message.fill")
                            .font(.caption)
                        Text("メッセージ")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(BorderlessButtonStyle())

                if !hasCheckedIn {
                    Button(action: onReportNoShow) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                            Text("無断欠勤を報告")
                                .font(.caption)
                                .fontWeight(.medium)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct ApplicationReviewRow: View {
    let application: Application
    let onApprove: () async -> Void
    let onReject: () async -> Void

    @State private var isProcessing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(Color.blue.opacity(0.2))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: "person.fill")
                            .foregroundColor(.blue)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(application.applicantName ?? "応募者")
                        .font(.headline)
                    Text(application.jobTitle ?? "求人")
                        .font(.caption)
                        .foregroundColor(.gray)
                }

                Spacer()
            }

            if let message = application.message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                Button(action: {
                    isProcessing = true
                    Task {
                        await onApprove()
                        isProcessing = false
                    }
                }) {
                    HStack {
                        Image(systemName: "checkmark")
                        Text("承認")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.green)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .disabled(isProcessing)

                Button(action: {
                    isProcessing = true
                    Task {
                        await onReject()
                        isProcessing = false
                    }
                }) {
                    HStack {
                        Image(systemName: "xmark")
                        Text("却下")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.1))
                    .foregroundColor(.red)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .disabled(isProcessing)
            }
            .buttonStyle(BorderlessButtonStyle())
        }
        .padding(.vertical, 8)
    }
}

struct ApplicationInfoRow: View {
    let application: Application

    var statusColor: Color {
        switch application.status {
        case "accepted": return .green
        case "rejected": return .red
        case "completed": return .blue
        default: return .gray
        }
    }

    var body: some View {
        HStack {
            Circle()
                .fill(Color.blue.opacity(0.2))
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: "person.fill")
                        .foregroundColor(.blue)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(application.applicantName ?? "応募者")
                        .font(.headline)
                    if application.isVerified == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
                Text(application.jobTitle ?? "求人")
                    .font(.caption)
                    .foregroundColor(.gray)

                // Worker stats
                HStack(spacing: 8) {
                    if let rate = application.goodRate, rate > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "hand.thumbsup.fill")
                                .font(.system(size: 9))
                            Text("\(rate)%")
                                .font(.system(size: 10))
                        }
                        .foregroundColor(rate >= 80 ? .green : .orange)
                    }
                    if let count = application.completedJobs, count > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "briefcase.fill")
                                .font(.system(size: 9))
                            Text("\(count)件完了")
                                .font(.system(size: 10))
                        }
                        .foregroundColor(.gray)
                    }
                }
            }

            Spacer()

            Text(application.statusDisplay)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(statusColor.opacity(0.1))
                .foregroundColor(statusColor)
                .clipShape(Capsule())
        }
    }
}

@MainActor
class EmployerApplicationsViewModel: ObservableObject {
    @Published var applications: [Application] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        do {
            applications = try await api.getEmployerApplications()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    @Published var approvedChatRoom: ChatRoom?
    @Published var showApprovalSuccess = false
    @Published var approvedApplicantName: String?

    func approve(_ application: Application) async {
        do {
            _ = try await api.approveApplication(applicationId: application.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)

            // 承認後にチャットルームを自動作成（メッセージのやり取りを可能にする）
            do {
                let chatRoom = try await api.createChatRoom(
                    applicationId: application.id,
                    jobId: application.jobId,
                    workerId: application.applicantId
                )
                approvedChatRoom = chatRoom
                approvedApplicantName = application.applicantName ?? "ワーカー"
                showApprovalSuccess = true
            } catch {
                // チャットルーム作成に失敗してもエラーは表示しない（バックエンドで自動作成される場合もある）
                #if DEBUG
                print("[Employer] Chat room creation failed: \(error)")
                #endif
                showApprovalSuccess = true
                approvedApplicantName = application.applicantName ?? "ワーカー"
            }

            await loadData()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "承認に失敗しました: \(error.localizedDescription)"
        }
    }

    func reject(_ application: Application) async {
        do {
            _ = try await api.rejectApplication(applicationId: application.id, reason: nil)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            errorMessage = nil
            await loadData()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "却下に失敗しました: \(error.localizedDescription)"
        }
    }

    func reportNoShow(_ application: Application) async {
        do {
            _ = try await api.reportNoShow(applicationId: application.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await loadData()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "無断欠勤の報告に失敗しました: \(error.localizedDescription)"
        }
    }
}

// MARK: - Employer Settings

enum EmployerSettingsDestination: Hashable {
    case companyProfile, paymentMethods, paymentHistory, financeReport, invoices
    case timesheet, attendanceDashboard, timeModification
    case workerManagement, bulkMessage, csvExport
    case notifications, notificationSettings
    case reviews, appearance, plan
}

struct EmployerSettingsView: View {
    @EnvironmentObject var authManager: AuthManager
    @State private var navigationPath = NavigationPath()
    @State private var showDeleteAccountAlert = false
    @State private var showDeleteAccountFinalConfirm = false
    @State private var deleteErrorMessage: String?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                Section("会社情報") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.companyProfile) }) {
                        Label("会社プロフィール", systemImage: "building.2.fill")
                    }
                }

                Section("決済・収支") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.paymentMethods) }) {
                        Label("クレジットカード", systemImage: "creditcard.fill")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.paymentHistory) }) {
                        Label("支払い履歴", systemImage: "list.bullet.rectangle")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.financeReport) }) {
                        Label("収支レポート", systemImage: "chart.bar.fill")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.invoices) }) {
                        Label("請求・支払管理", systemImage: "doc.text.below.ecg")
                    }
                }

                Section("勤怠") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.timesheet) }) {
                        Label("勤怠管理", systemImage: "clock.badge.checkmark")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.attendanceDashboard) }) {
                        Label("出勤ダッシュボード", systemImage: "person.badge.clock")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.timeModification) }) {
                        Label("時間修正リクエスト", systemImage: "clock.arrow.2.circlepath")
                    }
                }

                Section("ワーカー管理") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.workerManagement) }) {
                        Label("お気に入り・ブロック", systemImage: "person.2.fill")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.bulkMessage) }) {
                        Label("一括メッセージ", systemImage: "paperplane.fill")
                    }
                }

                Section("データ管理") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.csvExport) }) {
                        Label("データエクスポート", systemImage: "square.and.arrow.up")
                    }
                }

                Section("通知") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.notifications) }) {
                        Label("通知一覧", systemImage: "bell.badge.fill")
                    }

                    Button(action: { navigationPath.append(EmployerSettingsDestination.notificationSettings) }) {
                        Label("通知設定", systemImage: "bell.fill")
                    }
                }

                Section("レビュー") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.reviews) }) {
                        Label("レビュー一覧", systemImage: "star.bubble.fill")
                    }
                }

                Section("表示") {
                    Button(action: { navigationPath.append(EmployerSettingsDestination.appearance) }) {
                        Label("表示設定", systemImage: "moon.fill")
                    }
                }

                // 有料プランの価格表示はアプリ内で購入できないデジタル商品の表示となり
                // 審査(3.1.1)で指摘されやすいため、アプリからは導線を外す（プランは本部/Webで管理）
                Section("その他") {
                    if let url = URL(string: "https://byters.jp/terms") {
                        Link(destination: url) {
                            Label("利用規約", systemImage: "doc.text")
                        }
                    }
                    if let url = URL(string: "https://byters.jp/privacy") {
                        Link(destination: url) {
                            Label("プライバシーポリシー", systemImage: "hand.raised.fill")
                        }
                    }
                    if let url = URL(string: "mailto:support@byters.jp") {
                        Link(destination: url) {
                            Label("お問い合わせ", systemImage: "envelope.fill")
                        }
                    }
                }

                Section {
                    Button(action: { authManager.logout() }) {
                        HStack {
                            Spacer()
                            Text("ログアウト")
                                .foregroundColor(.red)
                            Spacer()
                        }
                    }
                }

                Section {
                    Button(action: { showDeleteAccountAlert = true }) {
                        HStack {
                            Spacer()
                            Text("アカウントを削除する")
                                .foregroundColor(.red)
                                .font(.footnote)
                            Spacer()
                        }
                    }
                }

                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 2) {
                            Text("Byters for Business")
                                .font(.caption)
                                .foregroundColor(.gray)
                            Text("バージョン \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                                .font(.caption2)
                                .foregroundColor(.gray.opacity(0.7))
                        }
                        Spacer()
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: EmployerSettingsDestination.self) { destination in
                switch destination {
                case .companyProfile: CompanyProfileEditView()
                case .paymentMethods: PaymentMethodsView()
                case .paymentHistory: PaymentHistoryView()
                case .financeReport: EmployerFinanceReportView()
                case .invoices: EmployerInvoiceView()
                case .timesheet: EmployerTimesheetView()
                case .attendanceDashboard: EmployerAttendanceDashboardView()
                case .timeModification: EmployerTimeModificationReviewView()
                case .workerManagement: WorkerManagementView()
                case .bulkMessage: BulkMessageView(jobId: nil)
                case .csvExport: CSVExportView()
                case .notifications: NotificationListView()
                case .notificationSettings: QuickNotificationSettingsView()
                case .reviews: EmployerMyReviewsView()
                case .appearance: AppearanceSettingsView()
                case .plan: EmployerPlanView()
                }
            }
            .alert("アカウント削除", isPresented: $showDeleteAccountAlert) {
                Button("キャンセル", role: .cancel) {}
                Button("削除する", role: .destructive) {
                    showDeleteAccountFinalConfirm = true
                }
            } message: {
                Text("アカウントを削除すると、すべてのデータが完全に削除され、元に戻すことはできません。本当に削除しますか？")
            }
            .alert("最終確認", isPresented: $showDeleteAccountFinalConfirm) {
                Button("キャンセル", role: .cancel) {}
                Button("完全に削除する", role: .destructive) {
                    Task {
                        do {
                            _ = try await APIClient.shared.deleteMyAccount()
                            authManager.logout()
                        } catch {
                            deleteErrorMessage = "アカウント削除に失敗しました: \(error.localizedDescription)"
                        }
                    }
                }
            } message: {
                Text("この操作は取り消せません。アカウントに関連するすべてのデータ（求人、応募者情報、決済情報等）が削除されます。")
            }
            .alert("エラー", isPresented: Binding(
                get: { deleteErrorMessage != nil },
                set: { if !$0 { deleteErrorMessage = nil } }
            )) {
                Button("OK") { deleteErrorMessage = nil }
            } message: {
                Text(deleteErrorMessage ?? "")
            }
        }
    }
}

// MARK: - Company Profile Edit

struct CompanyProfileEditView: View {
    @StateObject private var viewModel = CompanyProfileViewModel()
    @State private var showingSaved = false
    @State private var showSavedBanner = false
    @State private var hasAttemptedSave = false
    @State private var selectedLogoItem: PhotosPickerItem?
    @State private var selectedLogoImage: UIImage?
    @State private var isUploadingLogo = false
    @State private var logoUploadError: String?

    // バリデーション
    private var businessNameError: String? {
        guard hasAttemptedSave else { return nil }
        if viewModel.businessName.trimmingCharacters(in: .whitespaces).isEmpty {
            return "会社名は必須です"
        }
        return nil
    }

    private var prefectureError: String? {
        guard hasAttemptedSave else { return nil }
        if viewModel.prefecture.isEmpty {
            return "都道府県を選択してください"
        }
        return nil
    }

    private var cityError: String? {
        guard hasAttemptedSave else { return nil }
        if viewModel.city.trimmingCharacters(in: .whitespaces).isEmpty {
            return "市区町村は必須です"
        }
        return nil
    }

    private var contactPhoneError: String? {
        guard hasAttemptedSave else { return nil }
        if viewModel.contactPhone.trimmingCharacters(in: .whitespaces).isEmpty {
            return "電話番号は必須です"
        }
        return ValidationHelper.phoneError(viewModel.contactPhone)
    }

    private var contactEmailError: String? {
        guard hasAttemptedSave else { return nil }
        if viewModel.contactEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            return "メールアドレスは必須です"
        }
        return ValidationHelper.emailError(viewModel.contactEmail)
    }

    private var hasValidationErrors: Bool {
        businessNameError != nil || prefectureError != nil || cityError != nil ||
        contactPhoneError != nil || contactEmailError != nil
    }

    var body: some View {
        ZStack(alignment: .top) {
        Form {
            Section("会社ロゴ") {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        if let image = selectedLogoImage {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 80, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else if let logoUrl = viewModel.logoUrl, let url = URL(string: logoUrl) {
                            CachedAsyncImage(url: url) {
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color.blue.opacity(0.1))
                                    .frame(width: 80, height: 80)
                                    .overlay(
                                        Image(systemName: "building.2.fill")
                                            .font(.title)
                                            .foregroundColor(.blue)
                                    )
                            }
                            .scaledToFill()
                            .frame(width: 80, height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.blue.opacity(0.1))
                                .frame(width: 80, height: 80)
                                .overlay(
                                    Image(systemName: "building.2.fill")
                                        .font(.title)
                                        .foregroundColor(.blue)
                                )
                        }

                        if isUploadingLogo {
                            ProgressView("アップロード中...")
                                .font(.caption)
                        } else {
                            PhotosPicker(
                                selection: $selectedLogoItem,
                                matching: .images
                            ) {
                                Text("ロゴを変更")
                                    .font(.caption)
                                    .foregroundColor(.blue)
                            }
                        }

                        if let error = logoUploadError {
                            Text(error)
                                .font(.caption2)
                                .foregroundColor(.red)
                        }
                    }
                    Spacer()
                }
            }
            .onChange(of: selectedLogoItem) { _, newItem in
                guard let newItem = newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let uiImage = UIImage(data: data) {
                        selectedLogoImage = uiImage
                        await uploadLogo(image: uiImage)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("会社名 *", text: $viewModel.businessName)
                        .submitLabel(.done)
                    if let err = businessNameError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("会社紹介").font(.caption).foregroundColor(.secondary)
                    TextEditor(text: $viewModel.description)
                        .frame(height: 100)
                }
            } header: {
                Text("基本情報")
            } footer: {
                Text("* は必須項目です").font(.caption2).foregroundColor(.secondary)
            }

            Section("所在地") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("都道府県 *", selection: $viewModel.prefecture) {
                        Text("選択してください").tag("")
                        ForEach(Prefecture.all) { pref in
                            Text(pref.name).tag(pref.name)
                        }
                    }
                    if let err = prefectureError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("市区町村 *", text: $viewModel.city)
                        .textContentType(.addressCity)
                        .submitLabel(.done)
                    if let err = cityError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }
                TextField("詳細住所", text: $viewModel.address)
                    .textContentType(.streetAddressLine1)
                    .submitLabel(.done)
            }

            Section("連絡先") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("電話番号 *", text: $viewModel.contactPhone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    if let err = contactPhoneError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    TextField("メールアドレス *", text: $viewModel.contactEmail)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .submitLabel(.done)
                    if let err = contactEmailError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }
            }

            if let error = viewModel.errorMessage {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.red)
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }
            }

            Section {
                Button(action: {
                    hasAttemptedSave = true
                    guard !hasValidationErrors else { return }
                    Task {
                        await viewModel.save()
                        if viewModel.errorMessage == nil {
                            showSavedBanner = true
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            // 3秒後に自動で非表示
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                                withAnimation { showSavedBanner = false }
                            }
                        }
                    }
                }) {
                    if viewModel.isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("保存中...")
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text("保存")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(viewModel.isLoading)
            }
        }
        .scrollDismissesKeyboard(.interactively)

            // 保存完了バナー
            if showSavedBanner {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.white)
                    Text("保存完了")
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color.green)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(1)
            }
        }
        .animation(.spring(response: 0.4), value: showSavedBanner)
        .navigationTitle("会社プロフィール")
        .task {
            await viewModel.loadData()
        }
    }

    private func uploadLogo(image: UIImage) async {
        guard let imageData = image.jpegData(compressionQuality: 0.8) else {
            logoUploadError = "画像の処理に失敗しました"
            return
        }

        let maxSize = 10 * 1024 * 1024
        guard imageData.count <= maxSize else {
            logoUploadError = "画像サイズが大きすぎます（最大10MB）"
            return
        }

        isUploadingLogo = true
        logoUploadError = nil

        do {
            _ = try await APIClient.shared.uploadEmployerLogo(imageData: imageData)
            await viewModel.loadData()
        } catch {
            logoUploadError = "アップロードに失敗しました"
        }

        isUploadingLogo = false
    }
}

@MainActor
class CompanyProfileViewModel: ObservableObject {
    @Published var businessName = ""
    @Published var description = ""
    @Published var prefecture = ""
    @Published var city = ""
    @Published var address = ""
    @Published var contactPhone = ""
    @Published var contactEmail = ""
    @Published var logoUrl: String?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        do {
            let profile = try await api.getEmployerProfile()
            applyProfile(profile)
            CacheService.shared.save(profile, forKey: "employer_profile")
        } catch {
            // オフライン時は永続キャッシュからロード（TTLなし）
            if let cached = CacheService.shared.loadPermanent(EmployerProfile.self, forKey: "employer_profile") {
                applyProfile(cached)
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    private func applyProfile(_ profile: EmployerProfile) {
        businessName = profile.displayName ?? ""
        description = profile.description ?? ""
        prefecture = profile.prefecture ?? ""
        city = profile.city ?? ""
        address = profile.address ?? ""
        contactPhone = profile.displayPhone ?? ""
        contactEmail = profile.displayEmail ?? ""
        logoUrl = profile.logoUrl
    }

    func save() async {
        // 必須項目チェック
        let trimmedName = businessName.trimmingCharacters(in: .whitespaces)
        let trimmedCity = city.trimmingCharacters(in: .whitespaces)
        let trimmedPhone = contactPhone.trimmingCharacters(in: .whitespaces)
        let trimmedEmail = contactEmail.trimmingCharacters(in: .whitespaces)

        if trimmedName.isEmpty || prefecture.isEmpty || trimmedCity.isEmpty ||
           trimmedPhone.isEmpty || trimmedEmail.isEmpty {
            errorMessage = "必須項目を入力してください"
            return
        }

        isLoading = true
        errorMessage = nil
        do {
            let updatedProfile = try await api.updateEmployerProfile(
                businessName: businessName.isEmpty ? nil : businessName,
                description: description.isEmpty ? nil : description,
                prefecture: prefecture.isEmpty ? nil : prefecture,
                city: city.isEmpty ? nil : city,
                address: address.isEmpty ? nil : address,
                contactPhone: contactPhone.isEmpty ? nil : contactPhone,
                contactEmail: contactEmail.isEmpty ? nil : contactEmail
            )
            // キャッシュを更新して再起動後も最新データを保持
            CacheService.shared.save(updatedProfile, forKey: "employer_profile")
            applyProfile(updatedProfile)
            AnalyticsService.shared.track(AnalyticsService.eventProfileUpdated)
        } catch let apiError as APIError {
            errorMessage = apiError.localizedDescription
        } catch {
            errorMessage = "プロフィールの保存に失敗しました。通信状況を確認してもう一度お試しください。"
        }
        isLoading = false
    }
}

// MARK: - Payment Methods

struct PaymentMethodsView: View {
    @StateObject private var viewModel = PaymentMethodsViewModel()
    @State private var showAddCard = false
    @State private var showErrorAlert = false

    var body: some View {
        List {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if viewModel.methods.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "creditcard")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text("カードが登録されていません")
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                ForEach(viewModel.methods) { method in
                    HStack {
                        Image(systemName: cardIcon(for: method.brand))
                            .font(.title2)
                            .foregroundColor(cardColor(for: method.brand))
                            .frame(width: 40)

                        VStack(alignment: .leading) {
                            Text(method.displayText)
                                .font(.headline)
                            Text("有効期限: \(method.expiryDisplay)")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }

                        Spacer()

                        if method.isDefault == true {
                            Text("デフォルト")
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.1))
                                .foregroundColor(.blue)
                                .clipShape(Capsule())
                        }
                    }
                    .swipeActions {
                        if method.isDefault != true {
                            Button("デフォルトに設定") {
                                Task {
                                    await viewModel.setDefault(method: method)
                                }
                            }
                            .tint(.blue)
                        }
                    }
                }
                .onDelete { indexSet in
                    Task {
                        await viewModel.deleteMethod(at: indexSet)
                    }
                }
            }

            if !StripeConfig.isConfigured {
                Section {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("決済機能が現在利用できません。しばらくしてからお試しください。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                Section {
                    Button(action: { showAddCard = true }) {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                                .foregroundColor(.blue)
                            Text("カードを追加")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("クレジットカード")
        .sheet(isPresented: $showAddCard) {
            AddCardView(onSuccess: {
                showAddCard = false
                Task {
                    await viewModel.loadData()
                }
            })
        }
        .task {
            await viewModel.loadData()
        }
        .onChange(of: viewModel.errorMessage) { _, newValue in
            showErrorAlert = newValue != nil
        }
        .alert("エラー", isPresented: $showErrorAlert) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func cardIcon(for brand: String) -> String {
        switch brand.lowercased() {
        case "visa": return "creditcard.fill"
        case "mastercard": return "creditcard.fill"
        case "amex": return "creditcard.fill"
        case "jcb": return "creditcard.fill"
        default: return "creditcard"
        }
    }

    private func cardColor(for brand: String) -> Color {
        switch brand.lowercased() {
        case "visa": return .blue
        case "mastercard": return .orange
        case "amex": return .green
        case "jcb": return .red
        default: return .gray
        }
    }
}

@MainActor
class PaymentMethodsViewModel: ObservableObject {
    @Published var methods: [PaymentMethod] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        do {
            methods = try await api.getPaymentMethods()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func deleteMethod(at indexSet: IndexSet) async {
        let methodsToDelete = indexSet.map { methods[$0] }
        for method in methodsToDelete {
            do {
                _ = try await api.deletePaymentMethod(paymentMethodId: method.id)
            } catch {
                errorMessage = "カードの削除に失敗しました"
                await loadData()
                return
            }
        }
        methods.removeAll { deleted in methodsToDelete.contains { $0.id == deleted.id } }
    }

    func setDefault(method: PaymentMethod) async {
        do {
            _ = try await api.setDefaultPaymentMethod(paymentMethodId: method.id)
            await loadData()
        } catch {
            errorMessage = "デフォルト設定に失敗しました"
        }
    }
}

// MARK: - Add Card View

struct AddCardView: View {
    let onSuccess: () -> Void
    @Environment(\.dismiss) var dismiss

    @State private var isLoading = false
    @State private var errorMessage: String?

    private let stripeService = StripeService.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if StripeConfig.isTestMode {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("テストモード - 実際の課金は発生しません")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }

                VStack(spacing: 12) {
                    Image(systemName: "creditcard.fill")
                        .font(.system(size: 44))
                        .foregroundColor(.blue)
                    Text("お支払い用カードを登録")
                        .font(.headline)
                    Text("カード情報はStripeの安全な画面で入力されます。アプリがカード番号を保持することはありません。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 24)

                if let error = errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }

                Button(action: addCard) {
                    HStack {
                        if isLoading { ProgressView().padding(.trailing, 4) }
                        Text("カードを追加")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isLoading)

                Spacer()
            }
            .padding()
            .navigationTitle("カード追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }

    private func addCard() {
        guard stripeService.isConfigured else {
            errorMessage = "決済システムが現在利用できません。しばらくしてからお試しください。"
            return
        }

        isLoading = true
        errorMessage = nil

        Task {
            do {
                // 1) バックエンドで SetupIntent を作成（customer 紐付き）
                let setupIntent = try await APIClient.shared.createSetupIntent()
                // 2) Stripe PaymentSheet でカードを安全に入力・保存（生カードを自前で扱わない）
                let ok = try await stripeService.presentCardSetupSheet(
                    setupIntentClientSecret: setupIntent.clientSecret
                )
                if ok {
                    onSuccess()
                    dismiss()
                }
            } catch let error as StripeError {
                if case .cancelled = error {
                    // ユーザーがキャンセル: エラー表示不要
                } else {
                    errorMessage = error.errorDescription
                }
            } catch {
                errorMessage = "カードの追加に失敗しました: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }
}

// MARK: - Payment History

struct PaymentHistoryView: View {
    @StateObject private var viewModel = PaymentHistoryViewModel()

    var body: some View {
        List {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if viewModel.transactions.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text("支払い履歴はありません")
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                ForEach(viewModel.transactions) { transaction in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(transaction.description ?? "支払い")
                                .font(.headline)
                            if let date = transaction.createdAt {
                                Text(formatDate(date))
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                        }

                        Spacer()

                        Text("¥\(transaction.amount.formatted())")
                            .font(.headline)
                            .foregroundColor(.red)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("請求・支払管理")
        .refreshable {
            await viewModel.loadData()
        }
        .task {
            await viewModel.loadData()
        }
    }

    private func formatDate(_ dateString: String) -> String {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "yyyy/MM/dd HH:mm"
            return displayFormatter.string(from: date)
        }
        return dateString
    }
}

@MainActor
class PaymentHistoryViewModel: ObservableObject {
    @Published var transactions: [Transaction] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        do {
            // Filter for payment-type transactions only
            let allTransactions = try await api.getTransactions()
            transactions = allTransactions.filter { $0.type == "payment" || $0.type == "charge" }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// Note: NotificationSettingsView is defined in MyPageView.swift

// MARK: - Finance Report View

struct EmployerFinanceReportView: View {
    @StateObject private var viewModel = EmployerFinanceViewModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Summary Cards
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        FinanceStatCard(
                            title: "今月の支払い",
                            value: "¥\(viewModel.thisMonthTotal.formatted())",
                            icon: "yensign.circle.fill",
                            color: .blue
                        )
                        FinanceStatCard(
                            title: "今月の雇用数",
                            value: "\(viewModel.thisMonthHires)",
                            icon: "person.2.fill",
                            color: .green
                        )
                    }

                    HStack(spacing: 12) {
                        FinanceStatCard(
                            title: "手数料合計",
                            value: "¥\(viewModel.totalFees.formatted())",
                            icon: "percent",
                            color: .orange
                        )
                        FinanceStatCard(
                            title: "累計支払い",
                            value: "¥\(viewModel.totalPayments.formatted())",
                            icon: "chart.bar.fill",
                            color: .purple
                        )
                    }
                }
                .padding(.horizontal)

                // Monthly Chart
                VStack(alignment: .leading, spacing: 12) {
                    Text("月別支払い推移")
                        .font(.headline)

                    HStack(alignment: .bottom, spacing: 8) {
                        ForEach(viewModel.monthlyData) { month in
                            VStack(spacing: 4) {
                                if month.amount > 0 {
                                    Text("¥\(month.amount / 10000)万")
                                        .font(.caption2)
                                        .foregroundColor(.gray)
                                }

                                RoundedRectangle(cornerRadius: 4)
                                    .fill(month.isCurrentMonth ? Color.blue : Color.blue.opacity(0.3))
                                    .frame(height: barHeight(for: month.amount))

                                Text(month.label)
                                    .font(.caption2)
                                    .foregroundColor(month.isCurrentMonth ? .blue : .gray)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 150)
                    .padding(.top, 20)
                }
                .padding()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                // Recent Transactions
                VStack(alignment: .leading, spacing: 12) {
                    Text("最近の取引")
                        .font(.headline)
                        .padding(.horizontal)

                    if viewModel.recentTransactions.isEmpty {
                        Text("まだ取引がありません")
                            .foregroundColor(.gray)
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else {
                        ForEach(viewModel.recentTransactions) { transaction in
                            FinanceTransactionRow(transaction: transaction)
                        }
                    }
                }
                .padding(.vertical)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("収支レポート")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadData()
        }
        .refreshable {
            await viewModel.loadData()
        }
    }

    private func barHeight(for amount: Int) -> CGFloat {
        let maxAmount = viewModel.monthlyData.map { $0.amount }.max() ?? 1
        guard maxAmount > 0 else { return 10 }
        let ratio = CGFloat(amount) / CGFloat(maxAmount)
        return max(ratio * 100, 10)
    }
}

struct FinanceStatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(color)
                Spacer()
            }

            Text(title)
                .font(.caption)
                .foregroundColor(.gray)

            Text(value)
                .font(.title3)
                .fontWeight(.bold)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

struct FinanceTransactionRow: View {
    let transaction: EmployerTransaction

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(transaction.description)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(transaction.date)
                    .font(.caption)
                    .foregroundColor(.gray)
            }

            Spacer()

            Text("-¥\(transaction.amount.formatted())")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(.red)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

struct MonthlyFinanceData: Identifiable {
    let id = UUID()
    let label: String
    let amount: Int
    let isCurrentMonth: Bool
}

struct EmployerTransaction: Identifiable {
    let id: String
    let description: String
    let amount: Int
    let date: String
    let type: String
}

@MainActor
class EmployerFinanceViewModel: ObservableObject {
    @Published var thisMonthTotal: Int = 0
    @Published var thisMonthHires: Int = 0
    @Published var totalFees: Int = 0
    @Published var totalPayments: Int = 0
    @Published var monthlyData: [MonthlyFinanceData] = []
    @Published var recentTransactions: [EmployerTransaction] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true

        // Initialize monthly labels with calendar-based data
        let calendar = Calendar.current
        let now = Date()
        var data: [MonthlyFinanceData] = []

        for i in (0..<6).reversed() {
            if let date = calendar.date(byAdding: .month, value: -i, to: now) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "ja_JP")
                formatter.dateFormat = "M月"
                let label = formatter.string(from: date)

                data.append(MonthlyFinanceData(
                    label: label,
                    amount: 0,
                    isCurrentMonth: i == 0
                ))
            }
        }
        monthlyData = data

        // Load data from API
        do {
            let stats = try await api.getEmployerFinanceStats()
            thisMonthTotal = stats.thisMonthTotal ?? 0
            thisMonthHires = stats.thisMonthHires ?? 0
            totalFees = stats.totalFees ?? 0
            totalPayments = stats.totalPayments ?? 0

            // Update monthly data with actual values
            let breakdown = stats.monthlyBreakdown ?? []
            if !breakdown.isEmpty {
                monthlyData = breakdown.suffix(6).enumerated().map { index, item in
                    MonthlyFinanceData(
                        label: item.month ?? "-",
                        amount: item.amount ?? 0,
                        isCurrentMonth: index == breakdown.count - 1
                    )
                }
            }

            recentTransactions = (stats.recentTransactions ?? []).map { tx in
                EmployerTransaction(
                    id: tx.id,
                    description: tx.description ?? "",
                    amount: tx.amount ?? 0,
                    date: tx.date ?? "-",
                    type: tx.type ?? ""
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}

// MARK: - Timesheet Management View

/// 応募からチャットルームを作成/取得してから ChatRoomView を表示するローダー。
/// 事業者の「メッセージ」導線で合成ID("app-…")による 404 を避けるために使用する。
struct EmployerChatLoaderView: View {
    let application: Application
    @State private var room: ChatRoom?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let room = room {
                ChatRoomView(roomId: room.id, room: room)
            } else if isLoading {
                ProgressView("チャットを準備中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.bubble")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text(errorMessage ?? "チャットを開けませんでした")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                    Button("再試行") { Task { await load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if room == nil { await load() }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            room = try await APIClient.shared.createChatRoom(
                applicationId: application.id,
                jobId: application.jobId,
                workerId: application.applicantId
            )
        } catch {
            errorMessage = "チャットを開けませんでした: \(error.localizedDescription)"
        }
        isLoading = false
    }
}

struct EmployerTimesheetView: View {
    @StateObject private var viewModel = EmployerTimesheetViewModel()

    var body: some View {
        Group {
            if viewModel.isLoading {
                ProgressView("読み込み中...")
            } else if viewModel.timesheets.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("承認待ちの勤怠はありません")
                        .foregroundColor(.gray)
                }
            } else {
                List {
                    ForEach(viewModel.timesheets) { timesheet in
                        TimesheetRow(timesheet: timesheet) { approved in
                            Task {
                                await viewModel.updateTimesheet(id: timesheet.id, approved: approved)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("勤怠一括承認")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadTimesheets()
        }
        .refreshable {
            await viewModel.loadTimesheets()
        }
    }
}

struct TimesheetRow: View {
    let timesheet: TimesheetEntry
    let onAction: (Bool) -> Void
    @State private var showReviewSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(timesheet.workerName)
                        .font(.headline)
                    Text(timesheet.jobTitle)
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }

                Spacer()

                Text(timesheet.statusDisplay)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(timesheet.statusColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(timesheet.statusColor.opacity(0.1))
                    .clipShape(Capsule())
            }

            HStack(spacing: 8) {
                Text(timesheet.isManualPayment ? "実績精算" : "自動支払い")
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundColor(timesheet.isManualPayment ? .orange : .blue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(timesheet.isManualPayment ? Color.orange.opacity(0.1) : Color.blue.opacity(0.1))
                    .clipShape(Capsule())

                Spacer()
            }

            HStack(spacing: 16) {
                Label(timesheet.date, systemImage: "calendar")
                    .font(.caption)
                    .foregroundColor(.gray)

                Label("\(timesheet.checkIn) - \(timesheet.checkOut)", systemImage: "clock")
                    .font(.caption)
                    .foregroundColor(.gray)

                Spacer()

                Text("¥\(timesheet.amount.formatted())")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.green)
            }

            if timesheet.status == "pending" {
                HStack(spacing: 12) {
                    Button(action: { onAction(true) }) {
                        Text("承認")
                            .font(.caption)
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(BorderlessButtonStyle())

                    Button(action: { onAction(false) }) {
                        Text("修正依頼")
                            .font(.caption)
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
            }

            // review_pending: 手動精算の求人 と 自動決済に失敗した勤怠 が到達する精算待ち状態。
            // approved と同様に精算導線を出す（これが無いとワーカーが永久に未払いになる）。
            if timesheet.status == "approved" || timesheet.status == "review_pending" {
                if timesheet.isManualPayment {
                    NavigationLink(destination: ManualPaymentView(timesheet: timesheet)) {
                        Label("実績精算する", systemImage: "pencil.and.list.clipboard")
                            .font(.caption)
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(BorderlessButtonStyle())
                } else {
                    NavigationLink(destination: EmployerCheckoutPaymentView(timesheet: timesheet)) {
                        Label("決済する", systemImage: "creditcard.fill")
                            .font(.caption)
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
            }

            if timesheet.status == "completed" || timesheet.status == "paid" {
                Button(action: { showReviewSheet = true }) {
                    Label("レビューを書く", systemImage: "star.bubble")
                        .font(.caption)
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(BorderlessButtonStyle())
            }
        }
        .padding(.vertical, 8)
        .sheet(isPresented: $showReviewSheet) {
            NavigationStack {
                EmployerWriteReviewView(
                    workerId: timesheet.workerId,
                    workerName: timesheet.workerName,
                    jobId: timesheet.jobId,
                    jobTitle: timesheet.jobTitle,
                    onComplete: { showReviewSheet = false }
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("閉じる") { showReviewSheet = false }
                    }
                }
            }
        }
    }
}

struct TimesheetEntry: Identifiable {
    let id: String
    let workerId: String
    let jobId: String
    let workerName: String
    let jobTitle: String
    let date: String
    let checkIn: String
    let checkOut: String
    let amount: Int
    let status: String
    let paymentType: String
    let hourlyWage: Int

    var isManualPayment: Bool { paymentType == "manual" }

    var calculatedWorkedHours: Double {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        guard let start = formatter.date(from: checkIn),
              let end = formatter.date(from: checkOut) else { return 0 }
        return max(0, end.timeIntervalSince(start) / 3600.0)
    }

    var statusDisplay: String {
        switch status {
        case "pending": return "承認待ち"
        case "approved": return "承認済み"
        case "review_pending": return "精算待ち"
        case "working": return "勤務中"
        case "paid", "completed": return "精算済み"
        case "rejected": return "差戻し"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "pending": return .orange
        case "approved": return .green
        case "review_pending": return .orange
        case "working": return .blue
        case "paid", "completed": return .gray
        case "rejected": return .red
        default: return .gray
        }
    }
}

@MainActor
class EmployerTimesheetViewModel: ObservableObject {
    @Published var timesheets: [TimesheetEntry] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadTimesheets() async {
        isLoading = true
        do {
            let data = try await api.getEmployerTimesheets()
            timesheets = data.map { ts in
                TimesheetEntry(
                    id: ts.id,
                    workerId: ts.workerId ?? "",
                    jobId: ts.jobId ?? "",
                    workerName: ts.workerName ?? "不明",
                    jobTitle: ts.jobTitle ?? "不明",
                    date: ts.date ?? "-",
                    checkIn: ts.checkIn ?? "--:--",
                    checkOut: ts.checkOut ?? "--:--",
                    amount: ts.amount ?? 0,
                    status: ts.status ?? "pending",
                    paymentType: ts.paymentType ?? "auto",
                    hourlyWage: ts.hourlyWage ?? 0
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func updateTimesheet(id: String, approved: Bool) async {
        do {
            _ = try await api.updateTimesheet(timesheetId: id, approved: approved)
            await loadTimesheets()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Premium Detailed Analytics View

struct EmployerDetailedAnalyticsView: View {
    @StateObject private var viewModel = EmployerFinanceViewModel()
    @State private var selectedPeriod = "month"
    @State private var analytics: EmployerDetailedAnalytics?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Period Selector
                Picker("期間", selection: $selectedPeriod) {
                    Text("今月").tag("month")
                    Text("3ヶ月").tag("quarter")
                    Text("年間").tag("year")
                }
                .pickerStyle(SegmentedPickerStyle())
                .padding(.horizontal)

                // Summary Cards (実データ)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    AnalyticsCard(title: "総応募数", value: "\(analytics?.totalApplications ?? 0)", icon: "person.2.fill", color: .blue)
                    AnalyticsCard(title: "採用率", value: "\(analytics?.hireRate ?? 0)%", icon: "checkmark.circle.fill", color: .green)
                    AnalyticsCard(title: "採用数", value: "\(analytics?.totalHires ?? 0)", icon: "person.badge.plus", color: .orange)
                    AnalyticsCard(title: "リピート率", value: "\(analytics?.repeatWorkerRate ?? 0)%", icon: "arrow.clockwise", color: .purple)
                }
                .padding(.horizontal)

                // Cost Analysis
                VStack(alignment: .leading, spacing: 12) {
                    Text("コスト分析")
                        .font(.headline)

                    VStack(spacing: 8) {
                        HStack {
                            Text("人件費")
                                .font(.subheadline)
                            Spacer()
                            Text("¥\(viewModel.thisMonthTotal.formatted())")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        }
                        ProgressView(value: 0.7)
                            .tint(.blue)

                        HStack {
                            Text("手数料")
                                .font(.subheadline)
                            Spacer()
                            Text("¥\(viewModel.totalFees.formatted())")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        }
                        ProgressView(value: 0.15)
                            .tint(.orange)
                    }
                }
                .padding()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                // Worker Performance (実データ)
                VStack(alignment: .leading, spacing: 12) {
                    Text("採用サマリー")
                        .font(.headline)

                    VStack(spacing: 10) {
                        PerformanceRow(label: "稼働ワーカー数", value: "\(analytics?.uniqueWorkers ?? 0)名", color: .green)
                        PerformanceRow(label: "完了ジョブ数", value: "\(analytics?.completedJobs ?? 0)件", color: .blue)
                        PerformanceRow(label: "平均採用単価", value: "¥\((analytics?.averageCostPerHire ?? 0).formatted())", color: .orange)
                        PerformanceRow(label: "リピート応募率", value: "\(analytics?.repeatWorkerRate ?? 0)%", color: .purple)
                    }
                }
                .padding()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                // Monthly Trend
                VStack(alignment: .leading, spacing: 12) {
                    Text("月別推移")
                        .font(.headline)

                    HStack(alignment: .bottom, spacing: 8) {
                        ForEach(viewModel.monthlyData) { month in
                            VStack(spacing: 4) {
                                if month.amount > 0 {
                                    Text("¥\(month.amount / 10000)万")
                                        .font(.caption2)
                                        .foregroundColor(.gray)
                                }
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(month.isCurrentMonth ? Color.blue : Color.blue.opacity(0.3))
                                    .frame(height: max(10, CGFloat(month.amount) / CGFloat(max(1, viewModel.totalPayments)) * 100))
                                Text(month.label)
                                    .font(.caption2)
                                    .foregroundColor(month.isCurrentMonth ? .blue : .gray)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 120)
                }
                .padding()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .navigationTitle("詳細分析")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadData()
            analytics = try? await APIClient.shared.getEmployerDetailedAnalytics()
        }
    }
}

struct AnalyticsCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    var trend: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(color)
                Spacer()
                if !trend.isEmpty {
                    Text(trend)
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(trend.hasPrefix("+") ? .green : trend.hasPrefix("-") ? .red : .gray)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((trend.hasPrefix("+") ? Color.green : trend.hasPrefix("-") ? Color.red : Color.gray).opacity(0.1))
                        .clipShape(Capsule())
                }
            }
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
            Text(title)
                .font(.caption)
                .foregroundColor(.gray)
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct PerformanceRow: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(color)
        }
    }
}

// MARK: - Employer Plan Management View

struct EmployerPlanView: View {
    @StateObject private var viewModel = EmployerPlanViewModel()
    @State private var showUpgradeSheet = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                if viewModel.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if let plan = viewModel.currentPlan {
                    // Current Plan Card
                    VStack(spacing: 16) {
                        HStack {
                            Image(systemName: "crown.fill")
                                .font(.title2)
                                .foregroundColor(plan.planId == "premium" ? .yellow : .blue)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.planName)
                                    .font(.headline)

                                if plan.isActive {
                                    Text("アクティブ")
                                        .font(.caption)
                                        .foregroundColor(.green)
                                } else {
                                    Text("無効")
                                        .font(.caption)
                                        .foregroundColor(.red)
                                }
                            }

                            Spacer()

                            if let price = plan.monthlyPrice, price > 0 {
                                VStack(alignment: .trailing) {
                                    Text("¥\(price.formatted())")
                                        .font(.headline)
                                    Text("/月")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                }
                            }
                        }

                        if let expires = plan.expiresAt {
                            HStack {
                                Image(systemName: "calendar")
                                    .foregroundColor(.gray)
                                Text("有効期限: \(formatDate(expires))")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                        }

                        Divider()

                        // Features
                        VStack(alignment: .leading, spacing: 8) {
                            Text("含まれる機能")
                                .font(.subheadline)
                                .fontWeight(.medium)

                            ForEach(plan.features, id: \.self) { feature in
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                        .font(.caption)
                                    Text(feature)
                                        .font(.caption)
                                }
                            }

                            if let maxJobs = plan.maxJobPostings {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.text.fill")
                                        .foregroundColor(.blue)
                                        .font(.caption)
                                    Text("最大\(maxJobs)件の求人掲載")
                                        .font(.caption)
                                }
                            }

                            if let maxApps = plan.maxApplicationsPerJob {
                                HStack(spacing: 8) {
                                    Image(systemName: "person.3.fill")
                                        .foregroundColor(.purple)
                                        .font(.caption)
                                    Text("1求人あたり最大\(maxApps)件の応募受付")
                                        .font(.caption)
                                }
                            }
                        }
                    }
                    .padding()
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 4)
                    .padding(.horizontal)

                    // NOTE: App Store ガイドライン 3.1.1（デジタル課金は IAP 必須）に抵触するため、
                    // アプリ内のプラン購入/アップグレード導線は撤去した。プラン比較は情報表示として残す。
                } else {
                    // No plan info
                    VStack(spacing: 12) {
                        Image(systemName: "crown")
                            .font(.largeTitle)
                            .foregroundColor(.gray)
                        Text("プラン情報が見つかりません")
                            .foregroundColor(.gray)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                }

                // Plan Comparison
                VStack(alignment: .leading, spacing: 16) {
                    Text("プラン比較")
                        .font(.headline)
                        .padding(.horizontal)

                    VStack(spacing: 12) {
                        PlanComparisonRow(
                            planName: "フリー",
                            price: "無料",
                            features: ["月3件まで求人掲載", "基本機能", "CSV出力", "テンプレート"],
                            isHighlighted: viewModel.currentPlan?.planId == "free"
                        )

                        PlanComparisonRow(
                            planName: "スタンダード",
                            price: "¥9,800/月",
                            features: ["月10件まで求人掲載", "一括メッセージ", "優先サポート", "応募者分析", "CSV出力", "テンプレート"],
                            isHighlighted: viewModel.currentPlan?.planId == "standard"
                        )

                        PlanComparisonRow(
                            planName: "プレミアム",
                            price: "¥29,800/月",
                            features: ["無制限の求人掲載", "近隣地域でトップ優先表示", "詳細分析ダッシュボード", "専任サポート", "一括メッセージ", "CSV出力", "テンプレート"],
                            isHighlighted: viewModel.currentPlan?.planId == "premium"
                        )
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("プラン管理")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadPlan()
        }
        .refreshable {
            await viewModel.loadPlan()
        }
        .alert("エラー", isPresented: .init(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func formatDate(_ dateString: String) -> String {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "yyyy年MM月dd日"
            return displayFormatter.string(from: date)
        }
        return dateString
    }
}

struct PlanComparisonRow: View {
    let planName: String
    let price: String
    let features: [String]
    let isHighlighted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(planName)
                    .font(.subheadline)
                    .fontWeight(.semibold)

                Spacer()

                Text(price)
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .foregroundColor(.blue)
            }

            ForEach(features, id: \.self) { feature in
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.caption2)
                        .foregroundColor(.green)
                    Text(feature)
                        .font(.caption)
                        .foregroundColor(.gray)
                }
            }
        }
        .padding()
        .background(isHighlighted ? Color.blue.opacity(0.1) : Color(.systemBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isHighlighted ? Color.blue : Color.clear, lineWidth: 2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct UpgradePlanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPlan = "standard"

    let onUpgrade: (String) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("アップグレード先を選択")
                    .font(.headline)

                VStack(spacing: 16) {
                    PlanSelectionCard(
                        planName: "スタンダード",
                        price: "¥9,800/月",
                        description: "中規模事業者向け",
                        isSelected: selectedPlan == "standard"
                    ) {
                        selectedPlan = "standard"
                    }

                    PlanSelectionCard(
                        planName: "プレミアム",
                        price: "¥29,800/月",
                        description: "大規模事業者向け",
                        isSelected: selectedPlan == "premium"
                    ) {
                        selectedPlan = "premium"
                    }
                }
                .padding(.horizontal)

                Spacer()

                Button(action: { onUpgrade(selectedPlan) }) {
                    Text("アップグレードする")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)
            }
            .padding(.vertical)
            .navigationTitle("プランのアップグレード")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }
}

struct PlanSelectionCard: View {
    let planName: String
    let price: String
    let description: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(planName)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(description)
                        .font(.caption)
                        .foregroundColor(.gray)
                }

                Spacer()

                Text(price)
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .foregroundColor(.blue)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .blue : .gray)
            }
            .padding()
            .background(isSelected ? Color.blue.opacity(0.1) : Color(.systemBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color.blue : Color.gray.opacity(0.3), lineWidth: isSelected ? 2 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

@MainActor
class EmployerPlanViewModel: ObservableObject {
    @Published var currentPlan: EmployerPlanInfo?
    @Published var isLoading = true
    @Published var errorMessage: String?

    private let api = APIClient.shared

    func loadPlan() async {
        isLoading = true
        do {
            currentPlan = try await api.getEmployerPlan()
            // PlanManagerも同期
            PlanManager.shared.currentPlan = currentPlan
        } catch {
            // フリープランとして表示
            currentPlan = EmployerPlanInfo.freePlan
            PlanManager.shared.currentPlan = currentPlan
        }
        isLoading = false
    }

    func upgradePlan(planId: String) async {
        do {
            let methods = try await api.getPaymentMethods()
            let defaultMethod = methods.first(where: { $0.isDefault == true }) ?? methods.first
            currentPlan = try await api.upgradeEmployerPlan(planId: planId, paymentMethodId: defaultMethod?.id)
            // PlanManager更新 → 全画面に反映
            PlanManager.shared.currentPlan = currentPlan
        } catch {
            errorMessage = "アップグレードに失敗しました。クレジットカードを登録してください。"
        }
    }

    func cancelPlan() async {
        do {
            _ = try await api.cancelEmployerPlan()
            await loadPlan()
            // 解約後はフリープランに戻る → 機能制限が自動適用
        } catch {
            errorMessage = "解約に失敗しました"
        }
    }
}

// MARK: - Job Templates View

struct JobTemplatesView: View {
    @StateObject private var viewModel = JobTemplatesViewModel()
    @State private var showCreateFromTemplate = false
    @State private var selectedTemplate: JobTemplate?
    @State private var showDeleteConfirm = false
    @State private var templateToDelete: JobTemplate?
    @State private var searchText = ""

    private var filteredTemplates: [JobTemplate] {
        if searchText.isEmpty {
            return viewModel.templates
        }
        return viewModel.templates.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.title.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading {
                Spacer()
                ProgressView("読み込み中...")
                Spacer()
            } else if viewModel.templates.isEmpty {
                Spacer()
                VStack(spacing: 20) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 56))
                        .foregroundColor(.gray.opacity(0.5))
                    Text("テンプレートがありません")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(.gray)
                    Text("求人作成時に「テンプレートとして保存」を\n選択するとここに保存されます")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)

                    NavigationLink(destination: JobCreateView()) {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                            Text("求人を作成する")
                        }
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.blue)
                        .clipShape(Capsule())
                    }
                    .padding(.top, 8)
                }
                .padding()
                Spacer()
            } else {
                // Search bar for templates
                if viewModel.templates.count > 3 {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.gray)
                        TextField("テンプレートを検索", text: $searchText)
                            .textFieldStyle(PlainTextFieldStyle())
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.gray.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
                    .padding(.top, 8)
                }

                // Template count header
                HStack {
                    Text("\(filteredTemplates.count)件のテンプレート")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 4)

                List {
                    ForEach(filteredTemplates) { template in
                        TemplateRow(template: template)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedTemplate = template
                                showCreateFromTemplate = true
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    templateToDelete = template
                                    showDeleteConfirm = true
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                            .accessibilityLabel("テンプレート: \(template.name)")
                            .accessibilityHint("タップしてこのテンプレートから求人を作成")
                    }
                }
                .listStyle(.insetGrouped)
            }

            // Error display
            if let error = viewModel.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                    Spacer()
                    Button("再試行") {
                        Task { await viewModel.loadData() }
                    }
                    .font(.caption)
                    .fontWeight(.medium)
                }
                .padding()
                .background(Color.orange.opacity(0.1))
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("求人テンプレート")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink(destination: JobCreateView()) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新しい求人を作成")
            }
        }
        .refreshable {
            await viewModel.loadData()
        }
        .sheet(isPresented: $showCreateFromTemplate) {
            if let template = selectedTemplate {
                CreateFromTemplateSheet(template: template) {
                    Task { await viewModel.loadData() }
                }
            }
        }
        .alert("テンプレートを削除", isPresented: $showDeleteConfirm) {
            Button("キャンセル", role: .cancel) {
                templateToDelete = nil
            }
            Button("削除", role: .destructive) {
                if let template = templateToDelete {
                    Task { await viewModel.deleteTemplate(id: template.id) }
                }
                templateToDelete = nil
            }
        } message: {
            Text("「\(templateToDelete?.name ?? "")」を削除しますか？この操作は元に戻せません。")
        }
        .task {
            await viewModel.loadData()
        }
    }
}

struct TemplateRow: View {
    let template: JobTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "doc.on.doc.fill")
                    .foregroundColor(.purple)
                Text(template.name)
                    .font(.headline)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.gray)
            }
            Text(template.title)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(2)

            HStack(spacing: 12) {
                if let wage = template.hourlyWage {
                    Label("¥\(wage.formatted())/時", systemImage: "yensign.circle")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                if let pref = template.prefecture {
                    Label(pref, systemImage: "mappin")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                if let time = template.startTime, let end = template.endTime {
                    Label("\(time)〜\(end)", systemImage: "clock")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                if let people = template.requiredPeople {
                    Label("\(people)名", systemImage: "person.2")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
            }

            // Categories tags
            if let categories = template.categories, !categories.isEmpty {
                HStack(spacing: 6) {
                    ForEach(categories.prefix(3), id: \.self) { category in
                        Text(category)
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.purple.opacity(0.1))
                            .foregroundColor(.purple)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
}

struct CreateFromTemplateSheet: View {
    let template: JobTemplate
    let onSuccess: () -> Void
    @Environment(\.dismiss) var dismiss

    @State private var workDate = Date()
    @State private var requiredPeople = 1
    @State private var isCreating = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("テンプレート情報") {
                    LabeledContent("タイトル", value: template.title)
                    if let wage = template.hourlyWage {
                        LabeledContent("時給", value: "¥\(wage.formatted())")
                    }
                    if let pref = template.prefecture {
                        LabeledContent("場所", value: pref)
                    }
                }

                Section("新しい求人の設定") {
                    DatePicker("勤務日", selection: $workDate, displayedComponents: .date)
                    Stepper("募集人数: \(requiredPeople)名", value: $requiredPeople, in: 1...50)
                }

                if let error = errorMessage {
                    Section {
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("テンプレートから作成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("作成") {
                        createJob()
                    }
                    .disabled(isCreating)
                }
            }
        }
    }

    private func createJob() {
        isCreating = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateString = formatter.string(from: workDate)

        Task {
            do {
                let createdJob = try await APIClient.shared.createJobFromTemplate(
                    templateId: template.id,
                    workDate: dateString,
                    requiredPeople: requiredPeople
                )
                // テンプレートから作成後も自動公開
                _ = try? await APIClient.shared.publishJob(jobId: createdJob.id)
                onSuccess()
                dismiss()
            } catch {
                errorMessage = "作成に失敗しました"
            }
            isCreating = false
        }
    }
}

@MainActor
class JobTemplatesViewModel: ObservableObject {
    @Published var templates: [JobTemplate] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    func loadData() async {
        isLoading = true
        errorMessage = nil
        do {
            templates = try await APIClient.shared.getJobTemplates()
        } catch {
            errorMessage = "テンプレートの読み込みに失敗しました"
        }
        isLoading = false
    }

    func deleteTemplate(id: String) async {
        do {
            _ = try await APIClient.shared.deleteJobTemplate(templateId: id)
            withAnimation {
                templates.removeAll { $0.id == id }
            }
        } catch {
            errorMessage = "テンプレートの削除に失敗しました"
        }
    }
}

// MARK: - Timesheet Bulk Approval View

struct TimesheetBulkApprovalView: View {
    @StateObject private var viewModel = TimesheetBulkApprovalViewModel()
    @State private var selectedIds: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.timesheets.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 48))
                        .foregroundColor(.green)
                    Text("承認待ちのタイムシートはありません")
                        .font(.headline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Select All / Actions Bar
                HStack {
                    Button(action: toggleSelectAll) {
                        HStack(spacing: 6) {
                            Image(systemName: selectedIds.count == pendingTimesheets.count ? "checkmark.square.fill" : "square")
                                .foregroundColor(.blue)
                            Text("すべて選択 (\(pendingTimesheets.count)件)")
                                .font(.subheadline)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if !selectedIds.isEmpty {
                        Button(action: {
                            Task { await viewModel.bulkApprove(ids: Array(selectedIds)) }
                            selectedIds.removeAll()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("\(selectedIds.count)件を一括承認")
                            }
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.green)
                            .clipShape(Capsule())
                        }
                    }
                }
                .padding()
                .background(Color(.systemBackground))

                Divider()

                // Timesheet List
                List {
                    ForEach(viewModel.timesheets) { timesheet in
                        TimesheetApprovalRow(
                            timesheet: timesheet,
                            isSelected: selectedIds.contains(timesheet.id),
                            onToggle: { toggleSelection(timesheet.id) },
                            onApprove: {
                                Task { await viewModel.approveTimesheet(id: timesheet.id) }
                            },
                            onReject: {
                                Task { await viewModel.rejectTimesheet(id: timesheet.id) }
                            }
                        )
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("勤怠一括承認")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.loadData()
        }
        .task {
            await viewModel.loadData()
        }
        .alert("エラー", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("完了", isPresented: Binding(
            get: { viewModel.successMessage != nil },
            set: { if !$0 { viewModel.successMessage = nil } }
        )) {
            Button("OK") { viewModel.successMessage = nil }
        } message: {
            Text(viewModel.successMessage ?? "")
        }
    }

    private var pendingTimesheets: [TimesheetData] {
        viewModel.timesheets.filter { ($0.status ?? "") == "pending" }
    }

    private func toggleSelectAll() {
        if selectedIds.count == pendingTimesheets.count {
            selectedIds.removeAll()
        } else {
            selectedIds = Set(pendingTimesheets.map { $0.id })
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }
}

struct TimesheetApprovalRow: View {
    let timesheet: TimesheetData
    let isSelected: Bool
    let onToggle: () -> Void
    let onApprove: () -> Void
    let onReject: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if (timesheet.status ?? "") == "pending" {
                Button(action: onToggle) {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundColor(.blue)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(timesheet.workerName ?? "不明")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(timesheet.jobTitle ?? "不明")
                    .font(.caption)
                    .foregroundColor(.gray)
                HStack(spacing: 8) {
                    Label(timesheet.date ?? "-", systemImage: "calendar")
                        .font(.caption2)
                    Label("\(timesheet.checkIn ?? "--:--") 〜 \(timesheet.checkOut ?? "--:--")", systemImage: "clock")
                        .font(.caption2)
                }
                .foregroundColor(.gray)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text("¥\((timesheet.amount ?? 0).formatted())")
                    .font(.subheadline)
                    .fontWeight(.bold)

                if (timesheet.status ?? "") == "pending" {
                    HStack(spacing: 8) {
                        Button(action: onApprove) {
                            Image(systemName: "checkmark")
                                .font(.caption)
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.green)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Button(action: onReject) {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.red)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text((timesheet.status ?? "") == "approved" ? "承認済" : "却下")
                        .font(.caption2)
                        .foregroundColor((timesheet.status ?? "") == "approved" ? .green : .red)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

@MainActor
class TimesheetBulkApprovalViewModel: ObservableObject {
    @Published var timesheets: [TimesheetData] = []
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var successMessage: String?

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        do {
            timesheets = try await api.getEmployerTimesheets()
        } catch {
            errorMessage = "タイムシートの読み込みに失敗しました"
        }
        isLoading = false
    }

    func approveTimesheet(id: String) async {
        do {
            _ = try await api.updateTimesheet(timesheetId: id, approved: true)
            if let index = timesheets.firstIndex(where: { $0.id == id }) {
                timesheets.remove(at: index)
            }
        } catch {
            // カード未登録(400)などサーバーの理由をそのまま表示する
            errorMessage = "承認に失敗しました：\(error.localizedDescription)"
        }
    }

    func rejectTimesheet(id: String) async {
        do {
            _ = try await api.updateTimesheet(timesheetId: id, approved: false)
            if let index = timesheets.firstIndex(where: { $0.id == id }) {
                timesheets.remove(at: index)
            }
        } catch {
            errorMessage = "却下に失敗しました：\(error.localizedDescription)"
        }
    }

    func bulkApprove(ids: [String]) async {
        // /employer/timesheets/bulk-approve はステータスを approved にするだけで精算(支払い)を行わず、
        // その後 approve-and-pay も「承認済み」扱いで支払われなくなるため、1件ずつ承認＋精算する。
        var approvedIds: [String] = []
        var lastError: String?
        for id in ids {
            do {
                _ = try await api.updateTimesheet(timesheetId: id, approved: true)
                approvedIds.append(id)
            } catch {
                lastError = error.localizedDescription
            }
        }
        timesheets.removeAll { approvedIds.contains($0.id) }
        if !approvedIds.isEmpty {
            successMessage = "\(approvedIds.count)件のタイムシートを承認しました"
        }
        if let lastError {
            errorMessage = "\(ids.count - approvedIds.count)件の承認に失敗しました：\(lastError)"
        }
    }
}

// MARK: - Reliable Workers View

struct ReliableWorkersView: View {
    @StateObject private var viewModel = ReliableWorkersViewModel()
    @State private var selectedWorkerForReinvite: ReliableWorker?

    var body: some View {
        List {
            if viewModel.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if viewModel.workers.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "person.2")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("まだ信頼できるワーカーがいません")
                        .font(.headline)
                        .foregroundColor(.gray)
                    Text("お仕事が完了したワーカーがここに表示されます")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .listRowSeparator(.hidden)
            } else {
                ForEach(viewModel.workers) { worker in
                    ReliableWorkerRow(worker: worker, onReinvite: {
                        selectedWorkerForReinvite = worker
                    })
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("信頼できるワーカー")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.loadData()
        }
        .task {
            await viewModel.loadData()
        }
        .sheet(item: $selectedWorkerForReinvite) { worker in
            NavigationStack {
                ReinviteWorkerSheet(worker: worker)
            }
        }
    }
}

struct ReliableWorkerRow: View {
    let worker: ReliableWorker
    var onReinvite: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.blue.opacity(0.2))
                .frame(width: 44, height: 44)
                .overlay(
                    Image(systemName: "person.fill")
                        .foregroundColor(.blue)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(worker.name)
                    .font(.subheadline)
                    .fontWeight(.medium)

                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Image(systemName: "briefcase.fill")
                            .font(.system(size: 10))
                        Text("\(worker.completedJobs)件")
                            .font(.caption)
                    }
                    .foregroundColor(.blue)

                    HStack(spacing: 3) {
                        Image(systemName: "hand.thumbsup.fill")
                            .font(.system(size: 10))
                        Text("\(worker.goodRate)%")
                            .font(.caption)
                    }
                    .foregroundColor(worker.goodRate >= 80 ? .green : .orange)
                }

                if let categories = worker.categories, !categories.isEmpty {
                    Text(categories.prefix(3).joined(separator: " / "))
                        .font(.caption2)
                        .foregroundColor(.gray)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                if let lastWorked = worker.lastWorkedAt {
                    Text(lastWorked.prefix(10).replacingOccurrences(of: "-", with: "/"))
                        .font(.caption2)
                        .foregroundColor(.gray)
                }
                if let onReinvite = onReinvite {
                    Button(action: onReinvite) {
                        Label("招待", systemImage: "envelope.fill")
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
            }
        }
    }
}

@MainActor
class ReliableWorkersViewModel: ObservableObject {
    @Published var workers: [ReliableWorker] = []
    @Published var isLoading = true
    @Published var errorMessage: String?

    func loadData() async {
        isLoading = true
        do {
            workers = try await APIClient.shared.getReliableWorkers()
        } catch {
            errorMessage = "データの読み込みに失敗しました"
        }
        isLoading = false
    }
}

// MARK: - Reinvite Worker Sheet

struct ReinviteWorkerSheet: View {
    let worker: ReliableWorker
    @State private var jobs: [Job] = []
    @State private var isLoading = true
    @State private var isSending = false
    @State private var successMessage: String?
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color.blue.opacity(0.2))
                        .frame(width: 44, height: 44)
                        .overlay(
                            Image(systemName: "person.fill")
                                .foregroundColor(.blue)
                        )
                    VStack(alignment: .leading) {
                        Text(worker.name)
                            .font(.headline)
                        Text("\(worker.completedJobs)件完了")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                }
            } header: {
                Text("ワーカー")
            }

            Section {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if jobs.isEmpty {
                    Text("招待できる求人がありません")
                        .foregroundColor(.gray)
                } else {
                    ForEach(jobs) { job in
                        Button(action: { reinvite(jobId: job.id) }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(job.title)
                                        .font(.subheadline)
                                        .foregroundColor(.primary)
                                    if let date = job.workDate {
                                        Text(date)
                                            .font(.caption)
                                            .foregroundColor(.gray)
                                    }
                                }
                                Spacer()
                                if isSending {
                                    ProgressView()
                                } else {
                                    Image(systemName: "paperplane.fill")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                        .disabled(isSending)
                    }
                }
            } header: {
                Text("招待する求人を選択")
            }

            if let msg = successMessage {
                Section {
                    Label(msg, systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                }
            }
            if let err = errorMessage {
                Section {
                    Text(err).foregroundColor(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("ワーカーを招待")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { dismiss() }
            }
        }
        .task {
            do {
                let allJobs = try await APIClient.shared.getEmployerJobs()
                jobs = allJobs.filter { $0.status == "active" || $0.status == "recruiting" }
            } catch {
                errorMessage = "求人情報の取得に失敗しました"
            }
            isLoading = false
        }
    }

    private func reinvite(jobId: String) {
        isSending = true
        errorMessage = nil
        Task {
            do {
                _ = try await APIClient.shared.reinviteWorker(workerId: worker.id, jobId: jobId)
                successMessage = "\(worker.name)さんに招待を送信しました"
            } catch {
                errorMessage = "招待の送信に失敗しました"
            }
            isSending = false
        }
    }
}

// MARK: - Employer Write Review View

struct EmployerWriteReviewView: View {
    let workerId: String
    let workerName: String
    let jobId: String
    let jobTitle: String
    let onComplete: () -> Void

    @State private var ratingType: String? = nil
    @State private var comment = ""
    @State private var selectedTags: Set<String> = []
    @State private var isSubmitting = false
    @State private var showSuccess = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    private let goodTags = ["時間通り", "真面目", "また依頼したい", "スキルが高い", "コミュニケーション良好"]
    private let badTags = ["遅刻", "無断欠勤", "態度が悪い", "スキル不足", "連絡が取れない"]

    var body: some View {
        Form {
            Section {
                VStack(alignment: .center, spacing: 16) {
                    Text(jobTitle)
                        .font(.title3)
                        .fontWeight(.bold)
                    Text(workerName)
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding()
            }

            Section("このワーカーはどうでしたか？") {
                HStack(spacing: 24) {
                    Spacer()
                    Button(action: { ratingType = "good"; selectedTags = [] }) {
                        VStack(spacing: 8) {
                            Image(systemName: ratingType == "good" ? "hand.thumbsup.fill" : "hand.thumbsup")
                                .font(.system(size: 40))
                                .foregroundColor(ratingType == "good" ? .green : .gray)
                            Text("良い")
                                .font(.headline)
                                .foregroundColor(ratingType == "good" ? .green : .gray)
                        }
                    }
                    .buttonStyle(BorderlessButtonStyle())

                    Button(action: { ratingType = "bad"; selectedTags = [] }) {
                        VStack(spacing: 8) {
                            Image(systemName: ratingType == "bad" ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                .font(.system(size: 40))
                                .foregroundColor(ratingType == "bad" ? .red : .gray)
                            Text("悪い")
                                .font(.headline)
                                .foregroundColor(ratingType == "bad" ? .red : .gray)
                        }
                    }
                    .buttonStyle(BorderlessButtonStyle())
                    Spacer()
                }
                .padding(.vertical, 12)
            }

            if let type = ratingType {
                Section("タグを選択（任意）") {
                    let tags = type == "good" ? goodTags : badTags
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                        ForEach(tags, id: \.self) { tag in
                            Button(action: {
                                if selectedTags.contains(tag) {
                                    selectedTags.remove(tag)
                                } else {
                                    selectedTags.insert(tag)
                                }
                            }) {
                                Text(tag)
                                    .font(.caption)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(selectedTags.contains(tag) ? (type == "good" ? Color.green.opacity(0.2) : Color.red.opacity(0.2)) : Color.gray.opacity(0.1))
                                    .foregroundColor(selectedTags.contains(tag) ? (type == "good" ? .green : .red) : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }
                    }
                }
            }

            Section("コメント（任意）") {
                TextEditor(text: $comment)
                    .frame(height: 100)
            }

            if let error = errorMessage {
                Section { Text(error).foregroundColor(.red) }
            }

            Section {
                Button(action: submitReview) {
                    if isSubmitting {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("レビューを投稿")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(isSubmitting || ratingType == nil)
            }
        }
        .navigationTitle("レビューを書く")
        .navigationBarTitleDisplayMode(.inline)
        .alert("レビューを投稿しました！", isPresented: $showSuccess) {
            Button("OK") {
                onComplete()
                dismiss()
            }
        }
    }

    private func submitReview() {
        guard let type = ratingType else { return }
        isSubmitting = true
        errorMessage = nil

        let fullComment: String? = {
            var parts: [String] = []
            if !selectedTags.isEmpty { parts.append(selectedTags.joined(separator: ", ")) }
            if !comment.isEmpty { parts.append(comment) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }()

        Task {
            do {
                _ = try await APIClient.shared.submitReview(
                    jobId: jobId,
                    revieweeId: workerId,
                    revieweeType: "job_seeker",
                    rating: type == "good" ? 5 : 1,
                    comment: fullComment
                )
                showSuccess = true
            } catch {
                errorMessage = "レビューの投稿に失敗しました"
            }
            isSubmitting = false
        }
    }
}

// MARK: - Employer Checkout Payment View

struct EmployerCheckoutPaymentView: View {
    let timesheet: TimesheetEntry
    @State private var quote: PaymentQuoteResponse?
    @State private var paymentMethods: [PaymentMethod] = []
    @State private var selectedMethodId: String?
    @State private var isLoading = true
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var paymentSuccess = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if isLoading {
                ProgressView("決済情報を取得中...")
            } else if paymentSuccess {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 60))
                        .foregroundColor(.green)
                    Text("決済が完了しました")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("ワーカーへの支払いが処理されました")
                        .foregroundColor(.secondary)
                    Button("閉じる") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else {
                Form {
                    if let error = errorMessage {
                        Section {
                            Text(error)
                                .foregroundColor(.red)
                                .font(.caption)
                        }
                    }

                    Section("勤務詳細") {
                        LabeledContent("ワーカー", value: timesheet.workerName)
                        LabeledContent("求人", value: timesheet.jobTitle)
                        LabeledContent("勤務日", value: timesheet.date)
                        LabeledContent("勤務時間", value: "\(timesheet.checkIn) - \(timesheet.checkOut)")
                    }

                    if let quote = quote {
                        Section("金額") {
                            LabeledContent("ワーカーへの報酬", value: "¥\(quote.amount.formatted())")
                            LabeledContent("プラットフォーム手数料", value: "¥\(quote.fee.formatted())")
                                .foregroundColor(.orange)
                            HStack {
                                Text("お支払い総額")
                                    .fontWeight(.bold)
                                Spacer()
                                Text("¥\(quote.total.formatted())")
                                    .fontWeight(.bold)
                                    .foregroundColor(.blue)
                            }
                            Text("※ プラットフォーム手数料 + Stripe決済手数料3.6%が含まれます")
                                .font(.caption2)
                                .foregroundColor(.gray)
                        }
                    }

                    Section("お支払い方法") {
                        if paymentMethods.isEmpty {
                            Text("登録済みのカードがありません")
                                .foregroundColor(.secondary)
                            NavigationLink("カードを追加する", destination: PaymentMethodsView())
                        } else {
                            ForEach(paymentMethods) { method in
                                HStack {
                                    Image(systemName: "creditcard.fill")
                                        .foregroundColor(.blue)
                                    Text(method.displayText)
                                    Spacer()
                                    if selectedMethodId == method.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.blue)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedMethodId = method.id
                                }
                            }
                        }
                    }

                    Section {
                        Button(action: processPayment) {
                            if isProcessing {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("決済を実行する")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(selectedMethodId == nil || isProcessing || quote == nil)
                    }
                }
            }
        }
        .navigationTitle("決済")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadPaymentInfo()
        }
    }

    private func loadPaymentInfo() async {
        isLoading = true
        errorMessage = nil
        do {
            async let quoteResult = APIClient.shared.getPaymentQuote(
                jobId: timesheet.jobId,
                workerId: timesheet.workerId,
                hours: timesheet.calculatedWorkedHours
            )
            async let methodsResult = APIClient.shared.getPaymentMethods()

            quote = try await quoteResult
            paymentMethods = try await methodsResult

            if let defaultMethod = paymentMethods.first(where: { $0.isDefault == true }) {
                selectedMethodId = defaultMethod.id
            } else {
                selectedMethodId = paymentMethods.first?.id
            }
        } catch {
            errorMessage = "決済情報の取得に失敗しました"
        }
        isLoading = false
    }

    private func processPayment() {
        guard let methodId = selectedMethodId, let quote = quote else { return }
        isProcessing = true
        errorMessage = nil
        Task {
            do {
                // 実績精算APIで勤怠単位に精算する（本人の勤怠か検証・支払済み記録・二重払い防止）。
                // total_amount はワーカー報酬（手数料は含めない。サーバーが手数料を上乗せする）。
                let wage = Int(timesheet.calculatedWorkedHours * Double(timesheet.hourlyWage))
                let result = try await APIClient.shared.submitManualPayment(
                    timesheetId: timesheet.id,
                    basePay: wage,
                    transportationFee: 0,
                    overtimeMinutes: 0,
                    overtimePay: 0,
                    totalAmount: wage,
                    paymentMethodId: methodId,
                    idempotencyKey: "checkout-\(timesheet.id)-\(methodId)"
                )
                _ = quote
                if result.ok {
                    paymentSuccess = true
                } else if result.requiresAction == true, let secret = result.clientSecret {
                    // 3D Secure: trigger SCA and re-confirm
                    do {
                        let confirmed = try await StripeService.shared.confirmPaymentIntent(
                            clientSecret: secret,
                            paymentMethodId: methodId
                        )
                        paymentSuccess = confirmed
                        if !confirmed {
                            errorMessage = "追加認証に失敗しました"
                        }
                    } catch let stripeError as StripeError {
                        errorMessage = stripeError.errorDescription
                    } catch {
                        errorMessage = "3Dセキュア認証に失敗しました: \(error.localizedDescription)"
                    }
                } else {
                    errorMessage = result.message ?? "決済に失敗しました"
                }
            } catch {
                errorMessage = "決済に失敗しました: \(error.localizedDescription)"
            }
            isProcessing = false
        }
    }
}

// MARK: - Manual Payment View

struct ManualPaymentView: View {
    let timesheet: TimesheetEntry
    @State private var transportationFee = ""
    @State private var overtimeMinutes = ""
    @State private var paymentMethods: [PaymentMethod] = []
    @State private var selectedMethodId: String?
    @State private var isLoading = true
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var paymentSuccess = false
    @State private var platformFeePercent: Double = 18.0
    @Environment(\.dismiss) private var dismiss

    private var workedHours: Double { timesheet.calculatedWorkedHours }
    private var basePay: Int { Int(workedHours * Double(timesheet.hourlyWage)) }
    private var transportationFeeInt: Int { Int(transportationFee) ?? 0 }
    private var overtimeMinutesInt: Int { Int(overtimeMinutes) ?? 0 }
    private var overtimePay: Int {
        guard overtimeMinutesInt > 0, timesheet.hourlyWage > 0 else { return 0 }
        return Int(Double(timesheet.hourlyWage) * 1.25 * Double(overtimeMinutesInt) / 60.0)
    }
    private var totalAmount: Int { basePay + transportationFeeInt + overtimePay }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("情報を取得中...")
            } else if paymentSuccess {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 60))
                        .foregroundColor(.green)
                    Text("精算が完了しました")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("ワーカーへの支払いが処理されました")
                        .foregroundColor(.secondary)
                    Button("閉じる") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else {
                Form {
                    if let error = errorMessage {
                        Section {
                            Text(error)
                                .foregroundColor(.red)
                                .font(.caption)
                        }
                    }

                    Section("勤務詳細") {
                        LabeledContent("ワーカー", value: timesheet.workerName)
                        LabeledContent("求人", value: timesheet.jobTitle)
                        LabeledContent("勤務日", value: timesheet.date)
                        LabeledContent("勤務時間", value: "\(timesheet.checkIn) - \(timesheet.checkOut)")
                        LabeledContent("実働時間", value: String(format: "%.1f時間", workedHours))
                        LabeledContent("時給", value: "¥\(timesheet.hourlyWage.formatted())")
                    }

                    Section("基本報酬") {
                        HStack {
                            Text("実働時間 × 時給")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("¥\(basePay.formatted())")
                                .fontWeight(.semibold)
                        }
                    }

                    Section("交通費") {
                        TextField("交通費（円）", text: $transportationFee)
                            .keyboardType(.numberPad)
                    }

                    Section("残業代") {
                        TextField("残業分数", text: $overtimeMinutes)
                            .keyboardType(.numberPad)
                        if overtimeMinutesInt > 0 {
                            HStack {
                                Text("残業代（時給×125%）")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("¥\(overtimePay.formatted())")
                                    .font(.caption)
                                    .fontWeight(.medium)
                            }
                        }
                    }

                    Section("合計金額") {
                        if basePay > 0 {
                            LabeledContent("基本給", value: "¥\(basePay.formatted())")
                        }
                        if transportationFeeInt > 0 {
                            LabeledContent("交通費", value: "¥\(transportationFeeInt.formatted())")
                        }
                        if overtimePay > 0 {
                            LabeledContent("残業代", value: "¥\(overtimePay.formatted())")
                        }
                        HStack {
                            Text("ワーカーへの支払い")
                                .fontWeight(.semibold)
                            Spacer()
                            Text("¥\(totalAmount.formatted())")
                                .fontWeight(.semibold)
                        }

                        let feeRate = platformFeePercent / 100.0
                        let platformFee = Int(Double(totalAmount) * feeRate)
                        let grandTotal = totalAmount + platformFee
                        let feeDisplay = platformFeePercent.truncatingRemainder(dividingBy: 1) == 0
                            ? String(format: "%.0f", platformFeePercent)
                            : String(format: "%.1f", platformFeePercent)

                        LabeledContent("手数料（\(feeDisplay)%）", value: "¥\(platformFee.formatted())")
                            .foregroundColor(.orange)

                        HStack {
                            Text("お支払い総額")
                                .fontWeight(.bold)
                            Spacer()
                            Text("¥\(grandTotal.formatted())")
                                .fontWeight(.bold)
                                .foregroundColor(.blue)
                        }

                        Text("※ プラットフォーム手数料\(feeDisplay)% + Stripe決済手数料3.6%が含まれます")
                            .font(.caption2)
                            .foregroundColor(.gray)
                    }

                    Section("お支払い方法") {
                        if paymentMethods.isEmpty {
                            Text("登録済みのカードがありません")
                                .foregroundColor(.secondary)
                            NavigationLink("カードを追加する", destination: PaymentMethodsView())
                        } else {
                            ForEach(paymentMethods) { method in
                                HStack {
                                    Image(systemName: "creditcard.fill")
                                        .foregroundColor(.blue)
                                    Text(method.displayText)
                                    Spacer()
                                    if selectedMethodId == method.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.blue)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedMethodId = method.id
                                }
                            }
                        }
                    }

                    Section {
                        Button(action: processManualPayment) {
                            if isProcessing {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("精算を実行する")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(selectedMethodId == nil || isProcessing || totalAmount <= 0)
                    }
                }
            }
        }
        .navigationTitle("実績精算")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadPaymentMethods()
        }
    }

    private func loadPaymentMethods() async {
        isLoading = true
        do {
            async let methodsResult = APIClient.shared.getPaymentMethods()
            async let feeResult = APIClient.shared.getPlatformFeePercent()

            paymentMethods = try await methodsResult
            if let response = try? await feeResult {
                platformFeePercent = response.platformFeePercent
            }

            if let defaultMethod = paymentMethods.first(where: { $0.isDefault == true }) {
                selectedMethodId = defaultMethod.id
            } else {
                selectedMethodId = paymentMethods.first?.id
            }
        } catch {
            errorMessage = "支払い方法の取得に失敗しました"
        }
        isLoading = false
    }

    private func processManualPayment() {
        guard let methodId = selectedMethodId else { return }
        isProcessing = true
        errorMessage = nil
        Task {
            do {
                let result = try await APIClient.shared.submitManualPayment(
                    timesheetId: timesheet.id,
                    basePay: basePay,
                    transportationFee: transportationFeeInt,
                    overtimeMinutes: overtimeMinutesInt,
                    overtimePay: overtimePay,
                    totalAmount: totalAmount,
                    paymentMethodId: methodId,
                    idempotencyKey: "manual-\(timesheet.id)-\(totalAmount)-\(methodId)"
                )
                if result.ok {
                    paymentSuccess = true
                } else if result.requiresAction == true, let secret = result.clientSecret {
                    // 3D Secure: trigger SCA and re-confirm
                    do {
                        let confirmed = try await StripeService.shared.confirmPaymentIntent(
                            clientSecret: secret,
                            paymentMethodId: methodId
                        )
                        paymentSuccess = confirmed
                        if !confirmed {
                            errorMessage = "追加認証に失敗しました"
                        }
                    } catch let stripeError as StripeError {
                        errorMessage = stripeError.errorDescription
                    } catch {
                        errorMessage = "3Dセキュア認証に失敗しました: \(error.localizedDescription)"
                    }
                } else {
                    errorMessage = result.message ?? "精算に失敗しました"
                }
            } catch {
                errorMessage = "精算に失敗しました: \(error.localizedDescription)"
            }
            isProcessing = false
        }
    }
}

// MARK: - Employer My Reviews View

struct EmployerMyReviewsView: View {
    @State private var reviews: [Review] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("読み込み中...")
            } else if let error = errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("再試行") { Task { await loadReviews() } }
                        .buttonStyle(.bordered)
                }
            } else if reviews.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "star.bubble")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("レビューはまだありません")
                        .font(.headline)
                        .foregroundColor(.gray)
                    Text("ワーカーにレビューを書くと、ここに表示されます")
                        .font(.subheadline)
                        .foregroundColor(.gray.opacity(0.8))
                }
                .padding()
            } else {
                List(reviews) { review in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            HStack(spacing: 2) {
                                ForEach(1...5, id: \.self) { star in
                                    Image(systemName: star <= review.rating ? "star.fill" : "star")
                                        .foregroundColor(.orange)
                                        .font(.caption)
                                }
                            }

                            Spacer()

                            if let date = review.createdAt {
                                Text(formatDate(date))
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                            }
                        }

                        if let name = review.reviewerName {
                            Text("投稿者: \(name)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if let comment = review.comment, !comment.isEmpty {
                            Text(comment)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("レビュー一覧")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadReviews()
        }
        .refreshable {
            await loadReviews()
        }
    }

    private func loadReviews() async {
        isLoading = true
        errorMessage = nil
        do {
            reviews = try await APIClient.shared.getMyReviews()
        } catch {
            errorMessage = "レビューの読み込みに失敗しました"
        }
        isLoading = false
    }

    private func formatDate(_ dateString: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "yyyy年M月d日"
            return displayFormatter.string(from: date)
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: dateString) {
            let displayFormatter = DateFormatter()
            displayFormatter.locale = Locale(identifier: "ja_JP")
            displayFormatter.dateFormat = "yyyy年M月d日"
            return displayFormatter.string(from: date)
        }
        return dateString
    }
}

// MARK: - Employer Invoice / Billing View

struct EmployerInvoiceView: View {
    @StateObject private var viewModel = EmployerInvoiceViewModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Monthly Summary Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("月間サマリー")
                        .font(.headline)

                    HStack(spacing: 12) {
                        FinanceStatCard(
                            title: "今月の請求額",
                            value: "¥\(viewModel.monthlySummary.totalAmount.formatted())",
                            icon: "yensign.circle.fill",
                            color: .blue
                        )
                        FinanceStatCard(
                            title: "支払件数",
                            value: "\(viewModel.monthlySummary.invoiceCount)件",
                            icon: "doc.text.fill",
                            color: .green
                        )
                    }

                    HStack(spacing: 12) {
                        FinanceStatCard(
                            title: "雇用ワーカー数",
                            value: "\(viewModel.monthlySummary.workerCount)名",
                            icon: "person.2.fill",
                            color: .purple
                        )
                        FinanceStatCard(
                            title: "未払い",
                            value: "¥\(viewModel.monthlySummary.unpaidAmount.formatted())",
                            icon: "exclamationmark.circle.fill",
                            color: .orange
                        )
                    }
                }
                .padding(.horizontal)

                // PDF Export Button (直近の請求の領収書PDF)
                Button(action: {
                    if let latest = viewModel.invoices.first {
                        Task { await viewModel.downloadReceipt(refId: latest.refId) }
                    } else {
                        viewModel.errorMessage = "請求データがありません"
                    }
                }) {
                    HStack {
                        if viewModel.isDownloadingPDF {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        } else {
                            Image(systemName: "arrow.down.doc.fill")
                        }
                        Text("最新の領収書をPDF出力")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(viewModel.isDownloadingPDF)
                .padding(.horizontal)

                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .padding(.horizontal)
                }

                // Invoice List
                VStack(alignment: .leading, spacing: 12) {
                    Text("請求一覧")
                        .font(.headline)
                        .padding(.horizontal)

                    if viewModel.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else if viewModel.invoices.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 40))
                                .foregroundColor(.gray)
                            Text("請求データはありません")
                                .foregroundColor(.gray)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else {
                        ForEach(viewModel.invoices) { invoice in
                            Button(action: {
                                Task { await viewModel.downloadReceipt(refId: invoice.refId) }
                            }) {
                                InvoiceRow(invoice: invoice)
                                    .padding(.horizontal)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("請求・支払管理")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $viewModel.showShareSheet) {
            if let url = viewModel.pdfURL {
                ShareSheet(items: [url])
            }
        }
        .task {
            await viewModel.loadData()
        }
        .refreshable {
            await viewModel.loadData()
        }
    }
}

struct InvoiceItem: Identifiable {
    let id: String
    let date: String
    let jobTitle: String
    let workerCount: Int
    let totalAmount: Int
    let status: String
    var refId: String = ""

    var statusDisplay: String {
        switch status {
        case "paid": return "支払済"
        case "pending": return "未払い"
        case "overdue": return "期限超過"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "paid": return .green
        case "pending": return .orange
        case "overdue": return .red
        default: return .gray
        }
    }
}

struct InvoiceMonthlySummary {
    var totalAmount: Int = 0
    var invoiceCount: Int = 0
    var workerCount: Int = 0
    var unpaidAmount: Int = 0
}

struct InvoiceRow: View {
    let invoice: InvoiceItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(invoice.jobTitle)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer()
                Text(invoice.statusDisplay)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(invoice.statusColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(invoice.statusColor.opacity(0.1))
                    .clipShape(Capsule())
            }

            HStack(spacing: 16) {
                Label(invoice.date, systemImage: "calendar")
                    .font(.caption)
                    .foregroundColor(.gray)

                Label("\(invoice.workerCount)名", systemImage: "person.2")
                    .font(.caption)
                    .foregroundColor(.gray)

                Spacer()

                Text("¥\(invoice.totalAmount.formatted())")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
            }
        }
        .padding(.vertical, 8)
    }
}

@MainActor
class EmployerInvoiceViewModel: ObservableObject {
    @Published var invoices: [InvoiceItem] = []
    @Published var monthlySummary = InvoiceMonthlySummary()
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var pdfURL: URL?
    @Published var showShareSheet = false
    @Published var isDownloadingPDF = false

    private let api = APIClient.shared

    /// 領収書PDFをダウンロードして共有シートを表示する
    func downloadReceipt(refId: String) async {
        guard !refId.isEmpty else {
            errorMessage = "この請求には領収書データがありません"
            return
        }
        isDownloadingPDF = true
        errorMessage = nil
        do {
            let data = try await api.downloadReceiptPDF(refId: refId)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("receipt_\(refId).pdf")
            try data.write(to: url)
            pdfURL = url
            showShareSheet = true
        } catch {
            errorMessage = "領収書PDFの取得に失敗しました"
            #if DEBUG
            print("Receipt PDF error: \(error)")
            #endif
        }
        isDownloadingPDF = false
    }

    func loadData() async {
        isLoading = true

        do {
            // Build invoice items from timesheet data
            let timesheets = try await api.getEmployerTimesheets()

            // Group timesheets by jobTitle + date to create invoice items
            var grouped: [String: (date: String, jobTitle: String, workerCount: Int, totalAmount: Int, hasPending: Bool, refId: String)] = [:]

            for ts in timesheets {
                let tsDate = ts.date ?? "-"
                let tsTitle = ts.jobTitle ?? "不明"
                let tsAmount = ts.amount ?? 0
                let tsStatus = ts.status ?? ""
                let key = "\(tsTitle)_\(tsDate)"
                if var existing = grouped[key] {
                    existing.workerCount += 1
                    existing.totalAmount += tsAmount
                    if tsStatus == "pending" || tsStatus == "approved" {
                        existing.hasPending = true
                    }
                    grouped[key] = existing
                } else {
                    grouped[key] = (
                        date: tsDate,
                        jobTitle: tsTitle,
                        workerCount: 1,
                        totalAmount: tsAmount,
                        hasPending: tsStatus == "pending" || tsStatus == "approved",
                        refId: ts.id
                    )
                }
            }

            invoices = grouped.map { (key, value) in
                InvoiceItem(
                    id: key,
                    date: value.date,
                    jobTitle: value.jobTitle,
                    workerCount: value.workerCount,
                    totalAmount: value.totalAmount,
                    status: value.hasPending ? "pending" : "paid",
                    refId: value.refId
                )
            }
            .sorted { $0.date > $1.date }

            // Calculate monthly summary
            let calendar = Calendar.current
            let now = Date()
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"

            let thisMonthInvoices = invoices.filter { invoice in
                if let date = dateFormatter.date(from: invoice.date) {
                    return calendar.isDate(date, equalTo: now, toGranularity: .month)
                }
                return false
            }

            var uniqueWorkerIds = Set<String>()
            for ts in timesheets {
                if let tsDateStr = ts.date, let date = dateFormatter.date(from: tsDateStr),
                   calendar.isDate(date, equalTo: now, toGranularity: .month) {
                    if let workerId = ts.workerId {
                        uniqueWorkerIds.insert(workerId)
                    }
                }
            }

            monthlySummary = InvoiceMonthlySummary(
                totalAmount: thisMonthInvoices.reduce(0) { $0 + $1.totalAmount },
                invoiceCount: thisMonthInvoices.count,
                workerCount: uniqueWorkerIds.count,
                unpaidAmount: thisMonthInvoices.filter { $0.status == "pending" }.reduce(0) { $0 + $1.totalAmount }
            )
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}

// MARK: - Employer Attendance Dashboard View

struct EmployerAttendanceDashboardView: View {
    @StateObject private var viewModel = EmployerAttendanceDashboardViewModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Today's Date
                VStack(spacing: 4) {
                    Text(viewModel.todayDateString)
                        .font(.title)
                        .fontWeight(.bold)

                    Text(viewModel.todayWeekdayString)
                        .font(.headline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                // Summary Stats
                HStack(spacing: 12) {
                    AttendanceStatCard(
                        title: "出勤予定",
                        value: "\(viewModel.totalExpected)",
                        icon: "person.2.fill",
                        color: .blue
                    )
                    AttendanceStatCard(
                        title: "出勤済",
                        value: "\(viewModel.checkedInCount)",
                        icon: "checkmark.circle.fill",
                        color: .green
                    )
                    AttendanceStatCard(
                        title: "退勤済",
                        value: "\(viewModel.completedCount)",
                        icon: "flag.checkered",
                        color: .blue
                    )
                }
                .padding(.horizontal)

                // Worker List
                VStack(alignment: .leading, spacing: 12) {
                    Text("本日のワーカー")
                        .font(.headline)
                        .padding(.horizontal)

                    if viewModel.isLoading {
                        ProgressView("読み込み中...")
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else if viewModel.workers.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.questionmark")
                                .font(.system(size: 40))
                                .foregroundColor(.gray)
                            Text("本日の出勤予定者はいません")
                                .foregroundColor(.gray)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else {
                        ForEach(viewModel.workers) { worker in
                            AttendanceWorkerRow(worker: worker)
                                .padding(.horizontal)
                        }
                    }
                }
                .padding(.vertical)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("出勤ダッシュボード")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadData()
        }
        .refreshable {
            await viewModel.loadData()
        }
    }
}

struct AttendanceWorkerInfo: Identifiable {
    let id: String
    let name: String
    let jobTitle: String
    let checkInStatus: AttendanceStatus
    let checkInTime: String?
    let checkOutTime: String?

    enum AttendanceStatus: String {
        case notYet = "not_yet"
        case checkedIn = "checked_in"
        case completed = "completed"

        var display: String {
            switch self {
            case .notYet: return "未出勤"
            case .checkedIn: return "出勤済"
            case .completed: return "退勤済"
            }
        }

        var color: Color {
            switch self {
            case .notYet: return .gray
            case .checkedIn: return .green
            case .completed: return .blue
            }
        }
    }
}

struct AttendanceStatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)

            Text(value)
                .font(.title2)
                .fontWeight(.bold)

            Text(title)
                .font(.caption)
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

struct AttendanceWorkerRow: View {
    let worker: AttendanceWorkerInfo

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(worker.checkInStatus.color.opacity(0.2))
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: statusIcon)
                        .foregroundColor(worker.checkInStatus.color)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(worker.name)
                    .font(.subheadline)
                    .fontWeight(.medium)

                Text(worker.jobTitle)
                    .font(.caption)
                    .foregroundColor(.gray)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(worker.checkInStatus.display)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(worker.checkInStatus.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(worker.checkInStatus.color.opacity(0.1))
                    .clipShape(Capsule())

                if let checkIn = worker.checkInTime {
                    Text(checkIn)
                        .font(.caption2)
                        .foregroundColor(.gray)
                }

                if let checkOut = worker.checkOutTime {
                    Text("~ \(checkOut)")
                        .font(.caption2)
                        .foregroundColor(.gray)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var statusIcon: String {
        switch worker.checkInStatus {
        case .notYet: return "clock"
        case .checkedIn: return "checkmark"
        case .completed: return "flag.checkered"
        }
    }
}

@MainActor
class EmployerAttendanceDashboardViewModel: ObservableObject {
    @Published var workers: [AttendanceWorkerInfo] = []
    @Published var totalExpected: Int = 0
    @Published var checkedInCount: Int = 0
    @Published var completedCount: Int = 0
    @Published var isLoading = true
    @Published var errorMessage: String?

    var todayDateString: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter.string(from: Date())
    }

    var todayWeekdayString: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "EEEE"
        return formatter.string(from: Date())
    }

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        errorMessage = nil

        let todayFormatter = DateFormatter()
        todayFormatter.dateFormat = "yyyy-MM-dd"
        let todayStr = todayFormatter.string(from: Date())

        do {
            // Load applications and timesheets in parallel
            async let applicationsTask = api.getEmployerApplications()
            async let timesheetsTask = api.getEmployerTimesheets()

            let applications: [Application]
            var timesheets: [TimesheetData] = []

            // アプリケーションは必須、タイムシートは部分失敗許容
            applications = try await applicationsTask
            do {
                timesheets = try await timesheetsTask
            } catch {
                // タイムシート取得失敗でもアプリケーションだけで表示
            }

            // Filter accepted/confirmed applications for today
            let todayApplications = applications.filter { app in
                (app.status == "accepted" || app.status == "confirmed" || app.status == "working" || app.status == "completed") &&
                app.workDate == todayStr
            }

            // Build a lookup from timesheets for today
            var timesheetByWorker: [String: TimesheetData] = [:]
            for ts in timesheets where (ts.date ?? "") == todayStr {
                if let workerId = ts.workerId {
                    timesheetByWorker[workerId] = ts
                }
            }

            // Build worker attendance info
            var workerList: [AttendanceWorkerInfo] = []
            for app in todayApplications {
                let ts = timesheetByWorker[app.applicantId]

                let status: AttendanceWorkerInfo.AttendanceStatus
                let checkIn: String?
                let checkOut: String?

                if let tsData = ts {
                    let tsCheckOut = tsData.checkOut ?? ""
                    let tsCheckIn = tsData.checkIn ?? ""
                    if !tsCheckOut.isEmpty && tsCheckOut != "--:--" {
                        status = .completed
                        checkIn = tsData.checkIn
                        checkOut = tsData.checkOut
                    } else if !tsCheckIn.isEmpty && tsCheckIn != "--:--" {
                        status = .checkedIn
                        checkIn = tsData.checkIn
                        checkOut = nil
                    } else {
                        status = .notYet
                        checkIn = nil
                        checkOut = nil
                    }
                } else if let appCheckOut = app.checkOutTime, !appCheckOut.isEmpty {
                    status = .completed
                    checkIn = app.checkInTime
                    checkOut = appCheckOut
                } else if let appCheckIn = app.checkInTime, !appCheckIn.isEmpty {
                    status = .checkedIn
                    checkIn = appCheckIn
                    checkOut = nil
                } else {
                    status = .notYet
                    checkIn = nil
                    checkOut = nil
                }

                workerList.append(AttendanceWorkerInfo(
                    id: app.id,
                    name: app.applicantName ?? "ワーカー",
                    jobTitle: app.jobTitle ?? "求人",
                    checkInStatus: status,
                    checkInTime: checkIn,
                    checkOutTime: checkOut
                ))
            }

            // Sort: notYet first, then checkedIn, then completed
            workers = workerList.sorted { a, b in
                let order: [AttendanceWorkerInfo.AttendanceStatus] = [.notYet, .checkedIn, .completed]
                let aIndex = order.firstIndex(of: a.checkInStatus) ?? 0
                let bIndex = order.firstIndex(of: b.checkInStatus) ?? 0
                return aIndex < bIndex
            }

            totalExpected = workers.count
            checkedInCount = workers.filter { $0.checkInStatus == .checkedIn }.count
            completedCount = workers.filter { $0.checkInStatus == .completed }.count
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}

#Preview {
    EmployerDashboardView()
        .environmentObject(AuthManager.shared)
}
