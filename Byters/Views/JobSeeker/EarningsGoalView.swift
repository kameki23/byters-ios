import SwiftUI

// MARK: - Earnings Goal View

struct EarningsGoalView: View {
    @StateObject private var viewModel = EarningsGoalViewModel()
    @State private var showSetGoalSheet = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                if viewModel.isLoading {
                    ProgressView("読み込み中...")
                        .padding(.top, 40)
                }

                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal)
                }

                // Current Goal Progress
                GoalProgressCard(
                    currentAmount: viewModel.currentEarnings,
                    goalAmount: viewModel.goalAmount,
                    period: viewModel.goalPeriod
                )

                // Quick Stats
                HStack(spacing: 12) {
                    EarningsStatCard(
                        title: "今月の収入",
                        value: "¥\(viewModel.thisMonthEarnings.formatted())",
                        icon: "calendar",
                        color: .blue
                    )

                    EarningsStatCard(
                        title: "残り日数",
                        value: "\(viewModel.remainingDays)日",
                        icon: "clock",
                        color: .orange
                    )
                }

                // Daily Target
                if viewModel.goalAmount > 0 {
                    DailyTargetCard(
                        dailyTarget: viewModel.dailyTarget,
                        remainingAmount: viewModel.remainingAmount,
                        remainingDays: viewModel.remainingDays
                    )
                }

                // Earnings History Chart
                EarningsChartView(weeklyData: viewModel.weeklyEarnings)

                // Recent Earnings
                RecentEarningsSection(earnings: viewModel.recentEarnings)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("収入目標")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { showSetGoalSheet = true }) {
                    Image(systemName: "target")
                }
                .accessibilityLabel("収入目標を設定")
            }
        }
        .sheet(isPresented: $showSetGoalSheet) {
            SetGoalSheet(
                currentGoal: viewModel.goalAmount,
                currentPeriod: viewModel.goalPeriod
            ) { newGoal, period in
                Task { await viewModel.setGoal(amount: newGoal, period: period) }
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

struct GoalProgressCard: View {
    let currentAmount: Int
    let goalAmount: Int
    let period: String

    var progress: Double {
        guard goalAmount > 0 else { return 0 }
        return min(Double(currentAmount) / Double(goalAmount), 1.0)
    }

    private var remainingAmount: Int {
        max(goalAmount - currentAmount, 0)
    }

    var body: some View {
        VStack(spacing: 20) {
            // Period label
            Text(periodText)
                .font(.subheadline)
                .foregroundColor(.gray)

            if goalAmount > 0 {
                // Circular Progress Ring
                ZStack {
                    // Background ring
                    Circle()
                        .stroke(Color.gray.opacity(0.15), lineWidth: 16)
                        .frame(width: 180, height: 180)

                    // Progress ring
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            AngularGradient(
                                gradient: Gradient(colors: [progressColor.opacity(0.7), progressColor]),
                                center: .center,
                                startAngle: .degrees(0),
                                endAngle: .degrees(360 * progress)
                            ),
                            style: StrokeStyle(lineWidth: 16, lineCap: .round)
                        )
                        .frame(width: 180, height: 180)
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 1.0), value: progress)

                    // Center content
                    VStack(spacing: 6) {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundColor(progressColor)

                        Text("達成")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.gray)
                    }
                }
                .accessibilityLabel("目標達成率: \(Int(progress * 100))パーセント")

                // Amount details
                HStack(spacing: 0) {
                    // Current earnings
                    VStack(spacing: 4) {
                        Text("現在の収入")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text("¥\(currentAmount.formatted())")
                            .font(.title3)
                            .fontWeight(.bold)
                    }
                    .frame(maxWidth: .infinity)

                    // Divider
                    Rectangle()
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 1, height: 40)

                    // Goal amount
                    VStack(spacing: 4) {
                        Text("目標金額")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text("¥\(goalAmount.formatted())")
                            .font(.title3)
                            .fontWeight(.bold)
                            .foregroundColor(.blue)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.top, 4)

                // Remaining amount
                if currentAmount < goalAmount {
                    HStack(spacing: 6) {
                        Image(systemName: "flag.fill")
                            .font(.caption)
                            .foregroundColor(progressColor)
                        Text("あと ¥\(remainingAmount.formatted()) で目標達成")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(progressColor.opacity(0.1))
                    .clipShape(Capsule())
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("目標達成おめでとうございます!")
                            .font(.subheadline)
                            .fontWeight(.bold)
                            .foregroundColor(.green)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.green.opacity(0.1))
                    .clipShape(Capsule())
                }
            } else {
                // No goal set state
                VStack(spacing: 12) {
                    Image(systemName: "target")
                        .font(.system(size: 40))
                        .foregroundColor(.gray.opacity(0.4))

                    Text("¥\(currentAmount.formatted())")
                        .font(.largeTitle)
                        .fontWeight(.bold)

                    Text("目標を設定してモチベーションを高めよう!")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 8)
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }

    private var periodText: String {
        switch period {
        case "monthly": return "今月の収入"
        case "weekly": return "今週の収入"
        default: return "収入"
        }
    }

    private var progressColor: Color {
        if progress >= 1.0 { return .green }
        if progress >= 0.75 { return .blue }
        if progress >= 0.5 { return .orange }
        return .red
    }
}

struct EarningsStatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(color)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.gray)
            }

            Text(value)
                .font(.title2)
                .fontWeight(.bold)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

struct DailyTargetCard: View {
    let dailyTarget: Int
    let remainingAmount: Int
    let remainingDays: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("目標達成のために")
                .font(.subheadline)
                .foregroundColor(.gray)

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1日あたり")
                        .font(.caption)
                        .foregroundColor(.gray)
                    Text("¥\(dailyTarget.formatted())")
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundColor(.blue)
                }

                Spacer()

                if remainingDays > 0 {
                    Text("稼ぐ必要があります")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
            }
        }
        .padding()
        .background(Color.blue.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct EarningsChartView: View {
    let weeklyData: [DayEarnings]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("週間推移")
                .font(.headline)

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(weeklyData) { day in
                    VStack(spacing: 4) {
                        if day.amount > 0 {
                            Text("¥\(day.amount / 1000)k")
                                .font(.caption2)
                                .foregroundColor(.gray)
                        }

                        RoundedRectangle(cornerRadius: 4)
                            .fill(day.isToday ? Color.blue : Color.blue.opacity(0.3))
                            .frame(width: 30, height: barHeight(for: day.amount))

                        Text(day.dayLabel)
                            .font(.caption)
                            .foregroundColor(day.isToday ? .blue : .gray)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .padding(.top, 20)
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }

    private func barHeight(for amount: Int) -> CGFloat {
        let maxAmount = weeklyData.map { $0.amount }.max() ?? 1
        guard maxAmount > 0 else { return 10 }
        let ratio = CGFloat(amount) / CGFloat(maxAmount)
        return max(ratio * 100, 10)
    }
}

struct RecentEarningsSection: View {
    let earnings: [EarningRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近の収入")
                .font(.headline)

            if earnings.isEmpty {
                Text("まだ収入記録がありません")
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .padding(.vertical)
            } else {
                ForEach(earnings) { earning in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(earning.jobTitle)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(earning.date)
                                .font(.caption)
                                .foregroundColor(.gray)
                        }

                        Spacer()

                        Text("+¥\(earning.amount.formatted())")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.green)
                    }
                    .padding(.vertical, 8)

                    if earning.id != earnings.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

// MARK: - Set Goal Sheet

struct SetGoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var goalAmount: String
    @State private var selectedPeriod: String
    let onSave: (Int, String) async -> Void

    init(currentGoal: Int, currentPeriod: String, onSave: @escaping (Int, String) async -> Void) {
        _goalAmount = State(initialValue: currentGoal > 0 ? String(currentGoal) : "")
        _selectedPeriod = State(initialValue: currentPeriod.isEmpty ? "monthly" : currentPeriod)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("目標金額") {
                    HStack {
                        Text("¥")
                        TextField("目標金額を入力", text: $goalAmount)
                            .keyboardType(.numberPad)
                            .accessibilityLabel("目標金額を円で入力")
                    }
                }

                Section("期間") {
                    Picker("期間", selection: $selectedPeriod) {
                        Text("月間").tag("monthly")
                        Text("週間").tag("weekly")
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("おすすめ目標")
                            .font(.caption)
                            .foregroundColor(.gray)

                        HStack(spacing: 12) {
                            GoalPresetButton(amount: 50000) { goalAmount = "50000" }
                            GoalPresetButton(amount: 100000) { goalAmount = "100000" }
                            GoalPresetButton(amount: 150000) { goalAmount = "150000" }
                        }
                    }
                }
            }
            .navigationTitle("目標を設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            await onSave(Int(goalAmount) ?? 0, selectedPeriod)
                            dismiss()
                        }
                    }
                    .disabled(goalAmount.isEmpty)
                }
            }
        }
    }
}

struct GoalPresetButton: View {
    let amount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("¥\(amount / 10000)万")
                .font(.caption)
                .fontWeight(.medium)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.1))
                .foregroundColor(.blue)
                .clipShape(Capsule())
        }
    }
}

// MARK: - ViewModel

@MainActor
class EarningsGoalViewModel: ObservableObject {
    @Published var currentEarnings: Int = 0
    @Published var goalAmount: Int = 0
    @Published var goalPeriod: String = "monthly"
    @Published var thisMonthEarnings: Int = 0
    @Published var remainingDays: Int = 0
    @Published var weeklyEarnings: [DayEarnings] = []
    @Published var recentEarnings: [EarningRecord] = []
    @Published var errorMessage: String?
    @Published var isLoading = false

    var remainingAmount: Int {
        max(goalAmount - currentEarnings, 0)
    }

    var dailyTarget: Int {
        guard remainingDays > 0, remainingAmount > 0 else { return 0 }
        return remainingAmount / remainingDays
    }

    private let api = APIClient.shared

    func loadData() async {
        isLoading = true
        errorMessage = nil
        // Calculate remaining days in month
        let calendar = Calendar.current
        let now = Date()
        if let range = calendar.range(of: .day, in: .month, for: now) {
            let currentDay = calendar.component(.day, from: now)
            remainingDays = range.count - currentDay
        }

        // Load earnings goal from API
        do {
            let goalData = try await api.getEarningsGoal()
            goalAmount = goalData.goalAmount
            goalPeriod = goalData.period
            currentEarnings = goalData.currentEarnings
            thisMonthEarnings = goalData.currentEarnings
        } catch {
            errorMessage = "収入目標の読み込みに失敗しました"
        }

        // Load recent earnings first, then build weekly chart from them
        do {
            recentEarnings = try await api.getRecentEarnings()
        } catch {
            errorMessage = "最近の収入の読み込みに失敗しました"
        }

        // Generate weekly chart data from recent earnings
        weeklyEarnings = generateWeeklyData(from: recentEarnings)
        isLoading = false
    }

    func setGoal(amount: Int, period: String) async {
        errorMessage = nil
        do {
            _ = try await api.setEarningsGoal(amount: amount, period: period)
            goalAmount = amount
            goalPeriod = period
        } catch {
            errorMessage = "目標の設定に失敗しました"
            AnalyticsService.shared.trackError(error, context: "setEarningsGoal")
        }
    }

    private func generateWeeklyData(from earnings: [EarningRecord]) -> [DayEarnings] {
        let calendar = Calendar.current
        let today = Date()
        var data: [DayEarnings] = []

        // Build a lookup of date string -> total amount
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "ja_JP")
        dateFormatter.dateFormat = "yyyy-MM-dd"

        var earningsByDate: [String: Int] = [:]
        for record in earnings {
            let dateKey = String(record.date.prefix(10)) // Extract "yyyy-MM-dd" portion
            earningsByDate[dateKey, default: 0] += record.amount
        }

        let dayLabelFormatter = DateFormatter()
        dayLabelFormatter.locale = Locale(identifier: "ja_JP")
        dayLabelFormatter.dateFormat = "E"

        for i in (0..<7).reversed() {
            if let date = calendar.date(byAdding: .day, value: -i, to: today) {
                let dayLabel = dayLabelFormatter.string(from: date)
                let dateKey = dateFormatter.string(from: date)
                let amount = earningsByDate[dateKey] ?? 0

                data.append(DayEarnings(
                    id: String(i),
                    dayLabel: dayLabel,
                    amount: amount,
                    isToday: i == 0
                ))
            }
        }

        return data
    }
}

// MARK: - Models

struct DayEarnings: Identifiable {
    let id: String
    let dayLabel: String
    let amount: Int
    let isToday: Bool
}

struct EarningRecord: Codable, Identifiable {
    let id: String
    let jobTitle: String
    let amount: Int
    let date: String

    enum CodingKeys: String, CodingKey { case id, jobTitle, amount, date }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        jobTitle = (try? c.decode(String.self, forKey: .jobTitle)) ?? ""
        if let i = try? c.decode(Int.self, forKey: .amount) { amount = i }
        else if let d = try? c.decode(Double.self, forKey: .amount) { amount = Int(d.rounded()) }
        else { amount = 0 }
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
    }
}

struct EarningsGoalData: Codable {
    let goalAmount: Int
    let period: String
    let currentEarnings: Int

    enum CodingKeys: String, CodingKey { case goalAmount, period, currentEarnings }

    // 目標未設定のユーザーはバックエンドが空オブジェクト/欠損を返しうるため既定値でフォールバック
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goalAmount = (try? c.decode(Int.self, forKey: .goalAmount)) ?? 0
        period = (try? c.decode(String.self, forKey: .period)) ?? "monthly"
        currentEarnings = (try? c.decode(Int.self, forKey: .currentEarnings)) ?? 0
    }
}
