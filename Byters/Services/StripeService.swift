import Foundation
import UIKit
import Stripe
import StripePaymentSheet

// MARK: - Stripe Service

/// Stripe API configuration
struct StripeConfig {
    /// Returns whether Stripe is properly configured
    static var isConfigured: Bool {
        let key = publishableKey
        return !key.isEmpty && (key.hasPrefix("pk_test_") || key.hasPrefix("pk_live_"))
    }

    /// Returns true if using Stripe test mode
    static var isTestMode: Bool {
        publishableKey.hasPrefix("pk_test_")
    }

    /// Stripe publishable key from Info.plist or environment
    static var publishableKey: String {
        // First try to get from Info.plist
        if let key = Bundle.main.object(forInfoDictionaryKey: "StripePublishableKey") as? String,
           !key.isEmpty, !key.hasPrefix("$(") {
            return key
        }

        // Fallback to environment variable
        if let envKey = ProcessInfo.processInfo.environment["STRIPE_PUBLISHABLE_KEY"],
           !envKey.isEmpty {
            return envKey
        }

        // Return empty string if not configured - app should check isConfigured before using
        return ""
    }

    /// Backend API base URL
    static var apiBaseURL: String {
        if let url = Bundle.main.object(forInfoDictionaryKey: "APIBaseURL") as? String,
           !url.isEmpty, !url.hasPrefix("$(") {
            return url
        }
        if let envURL = ProcessInfo.processInfo.environment["API_BASE_URL"],
           !envURL.isEmpty {
            return envURL
        }
        return "https://byters.jp/api"
    }
}

/// Stripe Service for handling payment operations
@MainActor
class StripeService: NSObject, ObservableObject {
    static let shared = StripeService()

    private let authContext = StripeAuthenticationContext()

    @Published var isConfigured = false
    @Published var lastError: String?

    private override init() {
        super.init()
        configure()
    }

    /// Configure Stripe SDK with publishable key
    func configure() {
        guard StripeConfig.isConfigured else {
            isConfigured = false
            lastError = "Stripe公開鍵が設定されていません"
            #if DEBUG
            print("[StripeService] Warning: Stripe publishable key not configured")
            #endif
            return
        }

        StripeAPI.defaultPublishableKey = StripeConfig.publishableKey
        isConfigured = true
        #if DEBUG
        print("[StripeService] Configured successfully")
        #endif
    }

    // MARK: - Card Token Creation

    /// Create a payment method token from card details
    /// - Parameters:
    ///   - cardNumber: The card number (without spaces)
    ///   - expMonth: Expiration month (1-12)
    ///   - expYear: Expiration year (2-digit)
    ///   - cvc: Card verification code
    /// - Returns: Payment method ID if successful
    func createPaymentMethod(
        cardNumber: String,
        expMonth: UInt,
        expYear: UInt,
        cvc: String
    ) async throws -> String {
        guard isConfigured else {
            throw StripeError.notConfigured
        }

        let cardParams = STPCardParams()
        cardParams.number = cardNumber.replacingOccurrences(of: " ", with: "")
        cardParams.expMonth = expMonth
        cardParams.expYear = expYear + 2000  // Convert 2-digit to 4-digit
        cardParams.cvc = cvc

        // Validate card params
        guard STPCardValidator.validationState(forNumber: cardParams.number ?? "", validatingCardBrand: true) == .valid else {
            throw StripeError.invalidCard
        }

        let paymentMethodParams = STPPaymentMethodParams(
            card: STPPaymentMethodCardParams(cardSourceParams: cardParams),
            billingDetails: nil,
            metadata: nil
        )

        return try await withCheckedThrowingContinuation { continuation in
            STPAPIClient.shared.createPaymentMethod(with: paymentMethodParams) { paymentMethod, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let paymentMethod = paymentMethod {
                    continuation.resume(returning: paymentMethod.stripeId)
                } else {
                    continuation.resume(throwing: StripeError.unknownError)
                }
            }
        }
    }

    // MARK: - Setup Intent Confirmation

    /// Confirm a SetupIntent with the payment method
    /// - Parameters:
    ///   - clientSecret: The SetupIntent client secret from backend
    ///   - paymentMethodId: The payment method ID to attach
    /// - Returns: True if successful
    func confirmSetupIntent(clientSecret: String, paymentMethodId: String) async throws -> Bool {
        guard isConfigured else {
            throw StripeError.notConfigured
        }

        let setupIntentParams = STPSetupIntentConfirmParams(clientSecret: clientSecret)
        setupIntentParams.paymentMethodID = paymentMethodId

        return try await withCheckedThrowingContinuation { continuation in
            STPPaymentHandler.shared().confirmSetupIntent(setupIntentParams, with: self.authContext) { status, _, error in
                switch status {
                case .succeeded:
                    continuation.resume(returning: true)
                case .canceled:
                    continuation.resume(throwing: StripeError.cancelled)
                case .failed:
                    continuation.resume(throwing: error ?? StripeError.unknownError)
                @unknown default:
                    continuation.resume(throwing: StripeError.unknownError)
                }
            }
        }
    }

    // MARK: - PaymentSheet（カード保存）

    /// Stripe PaymentSheet を SetupIntent モードで表示し、カードを安全に保存する。
    /// 生カード番号を自前で扱わないため raw-card-data 制約を受けず、PCI的にも安全。
    /// - Parameter setupIntentClientSecret: バックエンドが発行した SetupIntent の client_secret
    ///   （その SetupIntent は customer 紐付きで作成されるため、確定したカードはその顧客に保存される）
    /// - Returns: 保存に成功したら true（キャンセルは StripeError.cancelled を throw）
    func presentCardSetupSheet(setupIntentClientSecret: String) async throws -> Bool {
        guard isConfigured else { throw StripeError.notConfigured }

        var configuration = PaymentSheet.Configuration()
        configuration.merchantDisplayName = "Byters"
        configuration.allowsDelayedPaymentMethods = false

        let paymentSheet = PaymentSheet(
            setupIntentClientSecret: setupIntentClientSecret,
            configuration: configuration
        )

        let presentingVC = authContext.authenticationPresentingViewController()

        return try await withCheckedThrowingContinuation { continuation in
            // paymentSheet を completion にキャプチャして表示中の解放を防ぐ
            paymentSheet.present(from: presentingVC) { [paymentSheet] result in
                _ = paymentSheet
                switch result {
                case .completed:
                    continuation.resume(returning: true)
                case .canceled:
                    continuation.resume(throwing: StripeError.cancelled)
                case .failed(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Payment Intent (for charges)

    /// Confirm a PaymentIntent to charge the customer
    /// - Parameters:
    ///   - clientSecret: The PaymentIntent client secret from backend
    ///   - paymentMethodId: The payment method ID to use
    /// - Returns: True if successful
    func confirmPaymentIntent(clientSecret: String, paymentMethodId: String) async throws -> Bool {
        guard isConfigured else {
            throw StripeError.notConfigured
        }

        let paymentIntentParams = STPPaymentIntentParams(clientSecret: clientSecret)
        paymentIntentParams.paymentMethodId = paymentMethodId

        return try await withCheckedThrowingContinuation { continuation in
            STPPaymentHandler.shared().confirmPayment(paymentIntentParams, with: self.authContext) { status, _, error in
                switch status {
                case .succeeded:
                    continuation.resume(returning: true)
                case .canceled:
                    continuation.resume(throwing: StripeError.cancelled)
                case .failed:
                    continuation.resume(throwing: error ?? StripeError.unknownError)
                @unknown default:
                    continuation.resume(throwing: StripeError.unknownError)
                }
            }
        }
    }

}

// MARK: - Stripe Authentication Context Helper

class StripeAuthenticationContext: NSObject, STPAuthenticationContext {
    func authenticationPresentingViewController() -> UIViewController {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else {
            return UIViewController()
        }

        var topVC = rootVC
        while let presentedVC = topVC.presentedViewController {
            topVC = presentedVC
        }
        return topVC
    }
}

// MARK: - Stripe Errors

enum StripeError: LocalizedError {
    case notConfigured
    case invalidURL
    case invalidCard
    case serverError
    case cancelled
    case unknownError
    case insufficientFunds
    case expiredCard
    case incorrectCvc
    case cardDeclined
    case processingError
    case authenticationRequired
    case networkError

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Stripe SDKが設定されていません"
        case .invalidURL:
            return "無効なURLです"
        case .invalidCard:
            return "カード情報が無効です"
        case .serverError:
            return "サーバーエラーが発生しました"
        case .cancelled:
            return "キャンセルされました"
        case .unknownError:
            return "不明なエラーが発生しました"
        case .insufficientFunds:
            return "カードの残高が不足しています。別のカードをお試しください。"
        case .expiredCard:
            return "カードの有効期限が切れています。カード情報を更新してください。"
        case .incorrectCvc:
            return "セキュリティコードが正しくありません。"
        case .cardDeclined:
            return "カードが拒否されました。カード会社にお問い合わせください。"
        case .processingError:
            return "決済処理中にエラーが発生しました。しばらくしてから再度お試しください。"
        case .authenticationRequired:
            return "追加認証が必要です。"
        case .networkError:
            return "ネットワークに接続できません。接続状況を確認してから再度お試しください。"
        }
    }

    /// Whether this error is transient and can be retried
    var isRetryable: Bool {
        switch self {
        case .processingError, .networkError, .serverError:
            return true
        default:
            return false
        }
    }

    /// Whether this error requires the user to change their payment method
    var requiresCardChange: Bool {
        switch self {
        case .insufficientFunds, .expiredCard, .incorrectCvc, .cardDeclined:
            return true
        default:
            return false
        }
    }

    /// Map a Stripe SDK error or backend error to a specific StripeError case
    static func from(_ error: Error) -> StripeError {
        let nsError = error as NSError

        // Check for network-level errors
        if nsError.domain == NSURLErrorDomain {
            return .networkError
        }

        // Check Stripe SDK error codes (STPErrorCode domain)
        if nsError.domain == STPError.stripeDomain {
            switch nsError.code {
            case STPErrorCode.connectionError.rawValue:
                return .networkError
            case STPErrorCode.apiError.rawValue:
                return .processingError
            case STPErrorCode.invalidRequestError.rawValue:
                return .invalidCard
            case STPErrorCode.cardError.rawValue:
                return .cardDeclined
            case STPErrorCode.cancellationError.rawValue:
                return .cancelled
            default:
                break
            }
        }

        // Check the Stripe decline code from userInfo
        if let declineCode = nsError.userInfo[STPError.stripeDeclineCodeKey] as? String {
            switch declineCode {
            case "insufficient_funds":
                return .insufficientFunds
            case "expired_card":
                return .expiredCard
            case "incorrect_cvc":
                return .incorrectCvc
            case "card_declined", "generic_decline", "do_not_honor":
                return .cardDeclined
            case "processing_error":
                return .processingError
            case "authentication_required":
                return .authenticationRequired
            default:
                return .cardDeclined
            }
        }

        // Check error code string in userInfo or localizedDescription for backend responses
        let description = error.localizedDescription.lowercased()
        if description.contains("insufficient_funds") || description.contains("残高") {
            return .insufficientFunds
        } else if description.contains("expired_card") || description.contains("有効期限") {
            return .expiredCard
        } else if description.contains("incorrect_cvc") || description.contains("cvc") {
            return .incorrectCvc
        } else if description.contains("card_declined") || description.contains("declined") {
            return .cardDeclined
        } else if description.contains("authentication_required") {
            return .authenticationRequired
        }

        // If already a StripeError, return as-is
        if let stripeError = error as? StripeError {
            return stripeError
        }

        return .unknownError
    }
}
