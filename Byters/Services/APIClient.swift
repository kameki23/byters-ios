import Foundation

private extension Data {
    mutating func appendString(_ string: String) {
        if let data = string.data(using: .utf8) {
            append(data)
        }
    }
}

enum APIError: Error, LocalizedError {
    case invalidURL
    case noData
    case decodingError
    case serverError(String)
    case unauthorized
    case networkError(Error)
    case offline
    case rateLimited
    case maintenance
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "無効なURLです"
        case .noData: return "データがありません"
        case .decodingError: return "データの処理に失敗しました。しばらくしてから再度お試しください。"
        case .serverError(let message): return message
        case .unauthorized: return "ログインの有効期限が切れました。再度ログインしてください。"
        case .networkError: return "通信エラーが発生しました。電波状況を確認して、もう一度お試しください。"
        case .offline: return "インターネットに接続されていません。Wi-Fiまたはモバイルデータ通信をオンにしてください。"
        case .rateLimited: return "リクエストが集中しています。1分ほどお待ちいただき、再度お試しください。"
        case .maintenance: return "ただいまメンテナンス中です。終了までしばらくお待ちください。"
        case .timeout: return "サーバーからの応答がありません。しばらくしてからもう一度お試しください。"
        }
    }

    /// ユーザーが取れるアクション
    var recoverySuggestion: String? {
        switch self {
        case .unauthorized: return "ログイン画面に戻ります"
        case .networkError, .offline: return "接続を確認してリトライしてください"
        case .rateLimited: return "しばらくお待ちください"
        case .timeout: return "リトライボタンを押してください"
        case .decodingError: return "App Storeで最新版を確認してください"
        default: return nil
        }
    }

    /// リトライ可能かどうか
    var isRetryable: Bool {
        switch self {
        case .networkError, .offline, .rateLimited, .timeout, .serverError:
            return true
        case .invalidURL, .noData, .decodingError, .unauthorized, .maintenance:
            return false
        }
    }
}

/// カスタムCodingKey（_id→id変換用）
struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    init(key: String) { self.stringValue = key; self.intValue = nil }
}

class APIClient {
    static let shared = APIClient()

    private let baseURL: String = StripeConfig.apiBaseURL
    private let maxRetries = 1
    private let session: URLSession

    /// Cached auth token to avoid repeated Keychain reads (IPC overhead)
    private var _cachedToken: String?
    private var _tokenCacheTime: Date?

    private var token: String? {
        // Re-read from Keychain at most every 5 minutes
        if let cached = _cachedToken, let cacheTime = _tokenCacheTime,
           Date().timeIntervalSince(cacheTime) < 300 {
            return cached
        }
        let loaded = KeychainHelper.load(key: "auth_token")
        _cachedToken = loaded
        _tokenCacheTime = Date()
        return loaded
    }

    /// Call this when the token changes (login/logout) to invalidate cache
    func invalidateTokenCache() {
        _cachedToken = nil
        _tokenCacheTime = nil
    }

    /// Reusable decoder to avoid repeated allocation
    /// snake_case → camelCase + MongoDB _id → id 対応
    private let snakeCaseDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { codingPath in
            guard let lastKey = codingPath.last else {
                return AnyCodingKey(key: "")
            }
            let key = lastKey.stringValue

            // MongoDB _id → id マッピング
            if key == "_id" {
                return AnyCodingKey(key: "id")
            }

            // snake_case → camelCase 変換。
            // アンダースコアを含まないキー（すでに camelCase、または単一語）は
            // 先頭文字のみ小文字化する。これにより `job_title`→`jobTitle` の変換は
            // 保持したまま、バックエンドが camelCase を返す一部エンドポイント
            // （`userId`/`isRead`/`clientSecret`/`jobTitle`/`workedHours` 等）も
            // 正しくデコードできる（旧実装は `jobTitle`→`jobtitle` と潰していた）。
            let components = key.split(separator: "_")
            if components.count <= 1 {
                let first = key.prefix(1).lowercased()
                return AnyCodingKey(key: first + key.dropFirst())
            }
            let camelCase = components[0].lowercased() + components.dropFirst().map { $0.capitalized }.joined()
            return AnyCodingKey(key: camelCase)
        }
        return decoder
    }()

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8  // 15→8秒に短縮（レスポンス速度向上）
        config.timeoutIntervalForResource = 20 // 30→20秒に短縮
        config.urlCache = URLCache(memoryCapacity: 50 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024) // キャッシュ拡大
        config.requestCachePolicy = .useProtocolCachePolicy
        config.waitsForConnectivity = false
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.httpMaximumConnectionsPerHost = 6 // 並列接続数を増加
        config.httpShouldUsePipelining = true // HTTPパイプライニング有効化
        session = URLSession(configuration: config)
    }

    /// ネットワークから常に最新データを取得するセッション（pull-to-refresh用）
    private lazy var freshSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// 画像・動画などの大きなボディを送るリクエスト用（通常セッションの20秒制限ではアップロードが完了しない）
    private lazy var uploadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private func notifyUnauthorized() {
        Task { @MainActor in
            AuthManager.shared.handleUnauthorized()
        }
    }

    // MARK: - Generic Request

    func request<T: Decodable>(
        endpoint: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        requiresAuth: Bool = true,
        idempotencyKey: String? = nil
    ) async throws -> T {
        guard let url = URL(string: "\(baseURL)\(endpoint)") else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // POST/PUT/DELETEはキャッシュを使わない
        if method != "GET" && method != "HEAD" {
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }

        if requiresAuth, let token = token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if let idempotencyKey = idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }

        if let body = body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        // べき等キー付きPOSTもリトライ安全とみなす
        let isSafeToRetry = method == "GET" || method == "HEAD" || idempotencyKey != nil
        var lastError: Error = APIError.noData
        var isClientError = false

        for attempt in 0...maxRetries {
            if attempt > 0 {
                let delay = UInt64(pow(2.0, Double(attempt - 1))) * 1_000_000_000
                try await Task.sleep(nanoseconds: delay)
            }

            do {
                let activeSession = (request.httpBody?.count ?? 0) > 1_000_000 ? uploadSession : session
                let (data, response) = try await activeSession.data(for: request)

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw APIError.noData
                }

                if httpResponse.statusCode == 401 {
                    // トークン期限切れ時に自動再認証を試みる
                    if endpoint != "/auth/me" && endpoint != "/auth/login" && attempt == 0 {
                        let refreshed = await AuthManager.shared.attemptTokenRefresh()
                        if refreshed {
                            // トークン更新成功 - 新しいトークンでリトライ
                            if let newToken = KeychainHelper.load(key: "auth_token") {
                                request.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
                            }
                            continue
                        }
                    }
                    if endpoint == "/auth/me" {
                        notifyUnauthorized()
                    }
                    throw APIError.unauthorized
                }

                if httpResponse.statusCode == 429 {
                    if attempt < maxRetries {
                        let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After")
                        let delay = UInt64(Double(retryAfter ?? "") ?? 3.0)
                        try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                        continue
                    }
                    throw APIError.rateLimited
                }

                if httpResponse.statusCode == 503 {
                    throw APIError.maintenance
                }

                if httpResponse.statusCode >= 500 && isSafeToRetry && attempt < maxRetries {
                    lastError = APIError.serverError("サーバーエラー: \(httpResponse.statusCode)")
                    continue
                }

                if httpResponse.statusCode == 409 {
                    isClientError = true
                    // 競合エラー（重複応募など）を専用メッセージで返す
                    if let errorResponse = try? snakeCaseDecoder.decode(ErrorResponse.self, from: data) {
                        throw APIError.serverError(errorResponse.detail)
                    }
                    throw APIError.serverError("この操作は既に処理されています")
                }

                if httpResponse.statusCode >= 400 {
                    // 4xx はリトライしても結果が変わらない（カード未登録の400等）。即座にサーバーのメッセージを返す
                    if httpResponse.statusCode < 500 { isClientError = true }
                    if let errorResponse = try? snakeCaseDecoder.decode(ErrorResponse.self, from: data) {
                        throw APIError.serverError(errorResponse.detail)
                    }
                    throw APIError.serverError("サーバーエラー: \(httpResponse.statusCode)")
                }

                do {
                    return try snakeCaseDecoder.decode(T.self, from: data)
                } catch {
                    // POST/PUT/DELETEでデコード失敗した場合、バックエンドの成功レスポンスかチェック
                    if method != "GET" && method != "HEAD" {
                        // GenericAPIResponseとして解釈を試みる（ok/messageフィールド）
                        if let simple = try? snakeCaseDecoder.decode(GenericAPIResponse.self, from: data) {
                            if simple.ok == true {
                                // バックエンドは成功。SimpleResponseとしてキャスト可能か試みる
                                if let result = SimpleResponse(ok: true, message: simple.message) as? T {
                                    return result
                                }
                                // GenericAPIResponseとしてキャスト
                                if let result = simple as? T {
                                    return result
                                }
                            }
                        }
                        // {id: "...", ...} 形式でもokフィールドがないだけの可能性
                        // JSONに"id"があれば作成/更新成功とみなす
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           json["id"] != nil || json["ok"] != nil || json["success"] != nil {
                            #if DEBUG
                            print("[API] Backend returned non-matching type for \(T.self) but response looks successful. Throwing decodingError for caller fallback.")
                            #endif
                        }
                    }
                    #if DEBUG
                    let preview = String(data: data.prefix(500), encoding: .utf8) ?? "(binary)"
                    print("[API] Decoding \(T.self) failed: \(error)\nResponse: \(preview)")
                    #endif
                    throw APIError.decodingError
                }
            } catch let error as APIError {
                if case .unauthorized = error { throw error }
                if case .maintenance = error { throw error }
                lastError = error
                if isClientError || !isSafeToRetry || attempt >= maxRetries { throw error }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Check if truly offline at time of failure
                let isOffline = await !NetworkMonitor.shared.isConnected
                let apiError: APIError = isOffline ? .offline : .networkError(error)
                lastError = apiError
                if !isSafeToRetry || attempt >= maxRetries {
                    // オフライン時のPOST/PUT/DELETE操作を自動キューイング
                    if isOffline && (method == "POST" || method == "PUT" || method == "DELETE") {
                        let bodyData = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                        await OfflineQueueManager.shared.enqueue(
                            endpoint: endpoint,
                            method: method,
                            body: bodyData,
                            idempotencyKey: idempotencyKey
                        )
                    }
                    throw apiError
                }
            }
        }

        throw lastError
    }

    // Multipart form-data helper: sends fields + files and decodes T.
    func requestMultipart<T: Decodable>(
        endpoint: String,
        method: String = "POST",
        fields: [String: String] = [:],
        files: [(field: String, filename: String, mime: String, data: Data)] = []
    ) async throws -> T {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        let line: (String) -> Data = { ($0 + "\r\n").data(using: .utf8) ?? Data() }

        for (k, v) in fields {
            body.append(line("--\(boundary)"))
            body.append(line("Content-Disposition: form-data; name=\"\(k)\""))
            body.append(line(""))
            body.append(line(v))
        }
        for f in files {
            body.append(line("--\(boundary)"))
            body.append(line("Content-Disposition: form-data; name=\"\(f.field)\"; filename=\"\(f.filename)\""))
            body.append(line("Content-Type: \(f.mime)"))
            body.append(line(""))
            body.append(f.data)
            body.append(line(""))
        }
        body.append(line("--\(boundary)--"))

        guard let url = URL(string: "\(baseURL)\(endpoint)") else { throw APIError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let token = token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = body

        // 本人確認書類などの画像は数MBになるため、大きいボディはタイムアウトの長いセッションで送る
        let activeSession = body.count > 1_000_000 ? uploadSession : session
        let (data, response) = try await activeSession.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.noData }
        if http.statusCode == 401 { throw APIError.unauthorized }
        if http.statusCode == 503 { throw APIError.maintenance }
        if http.statusCode >= 400 {
            if let err = try? snakeCaseDecoder.decode(ErrorResponse.self, from: data) {
                throw APIError.serverError(err.detail)
            }
            throw APIError.serverError("アップロードに失敗しました: \(http.statusCode)")
        }
        return try snakeCaseDecoder.decode(T.self, from: data)
    }

    // Request that returns raw Data (for file uploads)
    func requestData(
        endpoint: String,
        method: String = "POST",
        formData: Data,
        contentType: String
    ) async throws -> SimpleResponse {
        guard let url = URL(string: "\(baseURL)\(endpoint)") else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")

        if let token = token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        request.httpBody = formData

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.noData
        }

        if httpResponse.statusCode == 401 {
            // Don't force-logout from file upload 401s
            throw APIError.unauthorized
        }

        if httpResponse.statusCode == 503 {
            throw APIError.maintenance
        }

        if httpResponse.statusCode >= 400 {
            if let errorResponse = try? snakeCaseDecoder.decode(ErrorResponse.self, from: data) {
                throw APIError.serverError(errorResponse.detail)
            }
            throw APIError.serverError("アップロードに失敗しました: \(httpResponse.statusCode)")
        }

        return try snakeCaseDecoder.decode(SimpleResponse.self, from: data)
    }

    // MARK: - Auth Endpoints

    func login(email: String, password: String) async throws -> LoginResponse {
        return try await request(
            endpoint: "/auth/login",
            method: "POST",
            body: ["email": email, "password": password],
            requiresAuth: false
        )
    }

    func adminLogin(adminId: String, password: String) async throws -> LoginResponse {
        return try await request(
            endpoint: "/admin/auth/login",
            method: "POST",
            body: ["admin_id": adminId, "password": password],
            requiresAuth: false
        )
    }

    func register(email: String, password: String, name: String, userType: String) async throws -> RegisterResponse {
        return try await request(
            endpoint: "/auth/register",
            method: "POST",
            body: [
                "email": email,
                "password": password,
                "name": name,
                "user_type": userType
            ],
            requiresAuth: false
        )
    }

    func getCurrentUser() async throws -> User {
        let cacheKey = "current_user"
        do {
            let user: User = try await request(endpoint: "/auth/me")
            CacheService.shared.save(user, forKey: cacheKey)
            return user
        } catch {
            if let cached = CacheService.shared.load(User.self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    // MARK: - Social Auth (Native SDK)

    func socialLoginGoogle(idToken: String, userType: String) async throws -> LoginResponse {
        return try await request(
            endpoint: "/auth/social/google",
            method: "POST",
            body: [
                "id_token": idToken,
                "user_type": userType
            ],
            requiresAuth: false
        )
    }

    func socialLoginLine(accessToken: String, idToken: String?, userType: String) async throws -> LoginResponse {
        var body: [String: Any] = [
            "access_token": accessToken,
            "user_type": userType
        ]
        if let idToken = idToken { body["id_token"] = idToken }

        return try await request(
            endpoint: "/auth/social/line",
            method: "POST",
            body: body,
            requiresAuth: false
        )
    }

    func socialLoginApple(identityToken: String, userType: String, name: String?, email: String?) async throws -> LoginResponse {
        var body: [String: Any] = [
            "identity_token": identityToken,
            "user_type": userType
        ]
        if let name = name { body["name"] = name }
        if let email = email { body["email"] = email }

        return try await request(
            endpoint: "/auth/social/apple",
            method: "POST",
            body: body,
            requiresAuth: false
        )
    }

    // MARK: - Phone (SMS) Authentication

    func sendPhoneOTP(phoneNumber: String) async throws -> GenericAPIResponse {
        return try await request(
            endpoint: "/sms/send-verification",
            method: "POST",
            body: ["phone_number": phoneNumber],
            requiresAuth: false
        )
    }

    func verifyPhoneOTP(phoneNumber: String, code: String, userType: String) async throws -> LoginResponse {
        return try await request(
            endpoint: "/sms/verify-code",
            method: "POST",
            body: [
                "phone_number": phoneNumber,
                "verification_code": code
            ],
            requiresAuth: false
        )
    }

    func updateProfile(name: String?, phone: String?, bio: String?, prefecture: String?, city: String?, birthDate: String? = nil, gender: String? = nil, sendAllFields: Bool = false) async throws -> User {
        var body: [String: Any] = [:]
        if sendAllFields {
            // 全フィールドを明示的に送信（空文字も含む）
            body["name"] = name ?? ""
            body["phone"] = phone ?? ""
            body["bio"] = bio ?? ""
            body["prefecture"] = prefecture ?? ""
            body["city"] = city ?? ""
            body["birth_date"] = birthDate ?? ""
            body["gender"] = gender ?? ""
        } else {
            if let name = name { body["name"] = name }
            if let phone = phone { body["phone"] = phone }
            if let bio = bio { body["bio"] = bio }
            if let prefecture = prefecture { body["prefecture"] = prefecture }
            if let city = city { body["city"] = city }
            if let birthDate = birthDate { body["birth_date"] = birthDate }
            if let gender = gender { body["gender"] = gender }
        }

        let user: User = try await request(
            endpoint: "/user/profile",
            method: "PUT",
            body: body
        )
        // Cache updated user locally for persistence
        CacheService.shared.save(user, forKey: "current_user")
        return user
    }

    func uploadProfileImage(imageData: Data) async throws -> SimpleResponse {
        return try await requestMultipart(
            endpoint: "/media/upload",
            method: "POST",
            files: [("files", "profile.jpg", "image/jpeg", imageData)]
        )
    }

    func uploadEmployerLogo(imageData: Data) async throws -> SimpleResponse {
        let base64Image = "data:image/jpeg;base64," + imageData.base64EncodedString()
        // Use employer profile PUT with logo_url field (no dedicated image endpoint)
        var body: [String: Any] = ["logo_url": base64Image]
        // バックエンドは body に email が無いとログイン用メールで連絡先メールを上書きするため、現在値を同送する
        if let currentEmail = (try? await getEmployerProfile())?.email, !currentEmail.isEmpty {
            body["email"] = currentEmail
        }
        let _: EmployerProfile = try await request(
            endpoint: "/employers/profile",
            method: "PUT",
            body: body
        )
        CacheService.shared.remove(forKey: "employer_profile")
        return SimpleResponse(ok: true, message: "ロゴを更新しました")
    }

    // MARK: - Jobs Endpoints

    func getJobs(search: String? = nil, prefecture: String? = nil, city: String? = nil, category: String? = nil, page: Int = 1, limit: Int = 20) async throws -> [Job] {
        let keyword = (search?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }

        var queryParams: [String] = []
        // キーワードはサーバへ送る（backendが求人title/descriptionを検索する）。
        // 併せてクライアント側でも applyKeyword で補助的に絞り込む。
        if let keyword = keyword {
            queryParams.append("search=\(keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        if let prefecture = prefecture, !prefecture.isEmpty {
            queryParams.append("prefecture=\(prefecture.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        if let city = city, !city.isEmpty {
            queryParams.append("city=\(city.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        if let category = category, !category.isEmpty {
            queryParams.append("category=\(category.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        // キーワード検索時は絞り込み対象を確保するため広めに取得する
        let effectiveLimit = keyword != nil ? max(limit, 50) : limit
        let offset = keyword != nil ? 0 : max(0, (page - 1) * limit)
        queryParams.append("offset=\(offset)")
        queryParams.append("limit=\(effectiveLimit)")

        let endpoint = "/search/jobs-enhanced?" + queryParams.joined(separator: "&")

        // For the default first page with no filters, use cache
        let isDefaultQuery = keyword == nil && prefecture == nil && city == nil && category == nil && page == 1
        let cacheKey = "jobs_page\(page)"

        func applyKeyword(_ jobs: [Job]) -> [Job] {
            guard let kw = keyword?.lowercased() else { return jobs }
            return jobs.filter { job in
                [job.title, job.description, job.employerName, job.location, job.prefecture, job.city, job.address]
                    .compactMap { $0 }
                    .contains { $0.lowercased().contains(kw) }
            }
        }

        do {
            let jobs: [Job] = try await request(endpoint: endpoint, requiresAuth: false)
            if isDefaultQuery {
                CacheService.shared.save(jobs, forKey: cacheKey)
            }
            return applyKeyword(jobs)
        } catch {
            // Fallback to cache when offline
            if isDefaultQuery, let cached = CacheService.shared.load([Job].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return applyKeyword(cached)
            }
            throw error
        }
    }

    func getJobDetail(jobId: String) async throws -> Job {
        return try await request(endpoint: "/jobs/\(jobId)", requiresAuth: false)
    }

    func applyForJob(jobId: String, message: String?) async throws -> ApplicationResponse {
        var body: [String: Any] = [:]
        if let message = message {
            body["message"] = message
        }

        let endpoint = "/jobs/\(jobId)/apply"
        let idempotencyKey = "apply-\(jobId)-\(token ?? "anon")"

        do {
            let result: ApplicationResponse = try await request(
                endpoint: endpoint,
                method: "POST",
                body: body,
                idempotencyKey: idempotencyKey
            )
            CacheService.shared.remove(forKey: "my_applications")
            return result
        } catch let error as APIError {
            // オフライン時はキューに保存して後で再送
            if case .offline = error {
                if let bodyData = try? JSONSerialization.data(withJSONObject: body) {
                    await OfflineQueueManager.shared.enqueue(
                        endpoint: endpoint,
                        method: "POST",
                        body: bodyData
                    )
                }
            }
            throw error
        }
    }

    func getCategories() async throws -> [JobCategory] {
        do {
            let categories: [JobCategory] = try await request(endpoint: "/categories", requiresAuth: false)
            CacheService.shared.save(categories, forKey: "categories")
            return categories
        } catch {
            if let cached = CacheService.shared.load([JobCategory].self, forKey: "categories", ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    // MARK: - Favorite Jobs

    func getFavoriteJobs() async throws -> [Job] {
        let cacheKey = "favorite_jobs"
        do {
            let jobs: [Job] = try await request(endpoint: "/favorites/jobs")
            CacheService.shared.save(jobs, forKey: cacheKey)
            return jobs
        } catch {
            if let cached = CacheService.shared.load([Job].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func addFavoriteJob(jobId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/favorites/jobs/\(jobId)",
            method: "POST"
        )
        CacheService.shared.remove(forKey: "favorite_jobs")
        return result
    }

    func removeFavoriteJob(jobId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/favorites/jobs/\(jobId)",
            method: "DELETE"
        )
        CacheService.shared.remove(forKey: "favorite_jobs")
        return result
    }

    func getFavoriteEmployers() async throws -> [EmployerProfile] {
        let cacheKey = "favorite_employers"
        do {
            let employers: [EmployerProfile] = try await request(endpoint: "/favorites/employers")
            CacheService.shared.save(employers, forKey: cacheKey)
            return employers
        } catch {
            if let cached = CacheService.shared.load([EmployerProfile].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func addFavoriteEmployer(employerId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/employer-favorites/\(employerId)",
            method: "POST"
        )
        CacheService.shared.remove(forKey: "favorite_employers")
        return result
    }

    func removeFavoriteEmployer(employerId: String) async throws -> SimpleResponse {
        // Backend uses toggle semantics; same POST endpoint removes if already favorited.
        let result: SimpleResponse = try await request(
            endpoint: "/employer-favorites/\(employerId)",
            method: "POST"
        )
        CacheService.shared.remove(forKey: "favorite_employers")
        return result
    }

    // MARK: - Wallet Endpoints

    func getWallet() async throws -> Wallet {
        let cacheKey = "wallet"
        do {
            let wallet: Wallet = try await request(endpoint: "/wallet")
            CacheService.shared.save(wallet, forKey: cacheKey)
            return wallet
        } catch {
            if let cached = CacheService.shared.load(Wallet.self, forKey: cacheKey, ttl: 60 * 60) {
                return cached
            }
            throw error
        }
    }

    func getTransactions() async throws -> [Transaction] {
        let cacheKey = "transactions"
        do {
            // Backend returns bare array for /wallet/transactions; legacy {"data":[]} shape kept as fallback.
            do {
                let txs: [Transaction] = try await request(endpoint: "/wallet/transactions")
                CacheService.shared.save(txs, forKey: cacheKey)
                return txs
            } catch APIError.decodingError {
                let response: TransactionsResponse = try await request(endpoint: "/wallet/transactions")
                CacheService.shared.save(response.data, forKey: cacheKey)
                return response.data
            }
        } catch {
            if let cached = CacheService.shared.load([Transaction].self, forKey: cacheKey, ttl: 60 * 60) {
                return cached
            }
            throw error
        }
    }

    // MARK: - Bank Account Endpoints

    func getBankAccounts() async throws -> [BankAccount] {
        let cacheKey = "bank_accounts"
        do {
            // Backend returns a bare array; tolerate {"data":[...]} legacy shape via fallback.
            do {
                let accounts: [BankAccount] = try await request(endpoint: "/wallet/bank-accounts")
                CacheService.shared.save(accounts, forKey: cacheKey)
                return accounts
            } catch APIError.decodingError {
                let response: BankAccountsResponse = try await request(endpoint: "/wallet/bank-accounts")
                CacheService.shared.save(response.data, forKey: cacheKey)
                return response.data
            }
        } catch {
            if let cached = CacheService.shared.load([BankAccount].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func addBankAccount(
        bankName: String,
        branchName: String,
        accountType: String,
        accountNumber: String,
        accountHolderName: String
    ) async throws -> BankAccount {
        let body: [String: Any] = [
            "bank_name": bankName,
            "branch_name": branchName,
            "account_type": accountType,
            "account_number": accountNumber,
            "account_holder_name": accountHolderName
        ]
        do {
            let account: BankAccount = try await request(
                endpoint: "/wallet/bank-accounts",
                method: "POST",
                body: body
            )
            CacheService.shared.remove(forKey: "bank_accounts")
            return account
        } catch APIError.decodingError {
            let _: SimpleResponse = try await request(
                endpoint: "/wallet/bank-accounts",
                method: "POST",
                body: body
            )
            CacheService.shared.remove(forKey: "bank_accounts")
            // 作成成功、口座一覧を再取得して最新を返す
            let accounts = try await getBankAccounts()
            return accounts.last ?? BankAccount(id: "new", bankName: bankName, bankCode: nil, branchName: branchName, branchCode: nil, accountType: accountType, accountNumber: accountNumber, accountHolderName: accountHolderName, isDefault: false, createdAt: nil)
        }
    }

    func deleteBankAccount(accountId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/wallet/bank-accounts/\(accountId)",
            method: "DELETE"
        )
        CacheService.shared.remove(forKey: "bank_accounts")
        return result
    }

    // MARK: - Withdrawal Endpoints

    func requestWithdrawal(bankAccountId: String, amount: Int, idempotencyKey: String? = nil) async throws -> WithdrawalRequest {
        // 冪等キーを送ることで、レスポンス欠損等で失敗表示 → ユーザー再試行 になっても
        // バックエンド側で二重出金を防止する（未指定時は口座+金額から安定キーを生成）。
        // 注意: 口座+金額だけの固定キーにすると、同じ口座へ同額を後日もう一度出金した際に
        // サーバが前回の結果を返して出金が実行されない。呼び出し1回ごとに一意なキーを使い、
        // request() 内の自動リトライでは同じキーが再利用されるため二重出金は防げる。
        let key = idempotencyKey ?? "withdraw-\(bankAccountId)-\(amount)-\(UUID().uuidString)"
        return try await request(
            endpoint: "/wallet/withdrawal-request",
            method: "POST",
            body: [
                "bank_account_id": bankAccountId,
                "amount": amount
            ],
            idempotencyKey: key
        )
    }

    func getWithdrawalHistory() async throws -> [WithdrawalRequest] {
        return try await request(endpoint: "/wallet/withdrawal-requests")
    }

    /// 出金情報（手数料・最低出金額・本人確認状態など）を取得。手数料表示の単一ソース。
    func getWithdrawalInfo() async throws -> WithdrawalInfo {
        return try await request(endpoint: "/wallet/withdrawal-info")
    }

    // MARK: - Stripe Connect（ワーカー報酬受取設定）

    /// 報酬受取（Stripe Connect）の設定状況を取得
    func getStripeConnectStatus() async throws -> StripeConnectStatus {
        return try await request(endpoint: "/wallet/stripe-connect")
    }

    /// ワーカーのStripe Connectオンボーディングリンクを作成し、URLを返す。
    /// 手続き完了後は return_url でアプリに戻る。
    func startWorkerPayoutOnboarding() async throws -> String {
        struct OnboardResponse: Decodable {
            let url: String?
            let onboardingUrl: String?
            let accountLink: String?
            let link: String?
            var resolved: String? { url ?? onboardingUrl ?? accountLink ?? link }
        }
        let resp: OnboardResponse = try await request(
            endpoint: "/payments/worker/onboard",
            method: "POST",
            body: [
                "refresh_url": "byters://stripe-refresh",
                "return_url": "byters://stripe-return"
            ]
        )
        guard let url = resp.resolved, !url.isEmpty else {
            throw APIError.serverError("オンボーディングURLを取得できませんでした")
        }
        return url
    }

    // MARK: - Identity Verification Endpoints

    func getIdentityVerificationStatus() async throws -> IdentityVerification {
        return try await request(endpoint: "/identity-verification/status")
    }

    func submitIdentityVerification(documentType: String, frontImageData: Data, backImageData: Data?) async throws -> SimpleResponse {
        let result: SimpleResponse = try await requestMultipart(
            endpoint: "/identity-verification",
            method: "POST",
            fields: ["document_type": documentType],
            files: [
                ("document_front_image", "front.jpg", "image/jpeg", frontImageData)
            ] + (backImageData.map { [("document_back_image", "back.jpg", "image/jpeg", $0)] } ?? [])
        )
        CacheService.shared.remove(forKey: "identity_verification_status")
        return result
    }

    // MARK: - Applications Endpoints

    func getMyApplications() async throws -> [Application] {
        let cacheKey = "my_applications"
        do {
            let apps: [Application] = try await request(endpoint: "/matching-applications/my")
            CacheService.shared.save(apps, forKey: cacheKey)
            return apps
        } catch {
            if let cached = CacheService.shared.load([Application].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func cancelApplication(applicationId: String) async throws -> SimpleResponse {
        let endpoint = "/matching-applications/\(applicationId)/cancel"
        let idempotencyKey = "cancel-\(applicationId)"

        do {
            let result: SimpleResponse = try await request(
                endpoint: endpoint,
                method: "POST",
                idempotencyKey: idempotencyKey
            )
            CacheService.shared.remove(forKey: "my_applications")
            return result
        } catch let error as APIError {
            if case .offline = error {
                await OfflineQueueManager.shared.enqueue(
                    endpoint: endpoint,
                    method: "POST"
                )
            }
            throw error
        }
    }

    // MARK: - Work History Endpoints

    func getWorkHistory() async throws -> [WorkHistory] {
        let cacheKey = "work_history"
        do {
            let history: [WorkHistory] = try await request(endpoint: "/mypage/work-history")
            CacheService.shared.save(history, forKey: cacheKey)
            return history
        } catch {
            if let cached = CacheService.shared.load([WorkHistory].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func getWorkCertificates() async throws -> [WorkCertificate] {
        let response: WorkCertificateListResponse = try await request(endpoint: "/mypage/work-certificates")
        return response.certificates
    }

    func downloadWorkCertificatePDF(certificateId: String) async throws -> Data {
        let baseURL = StripeConfig.apiBaseURL
        guard let url = URL(string: "\(baseURL)/mypage/work-certificates/\(certificateId)/pdf") else {
            throw APIError.invalidURL
        }
        var urlRequest = URLRequest(url: url)
        if let token = KeychainHelper.load(key: "auth_token") {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw APIError.serverError("PDFのダウンロードに失敗しました")
        }
        return data
    }

    func checkIn(workHistoryId: String) async throws -> WorkHistory {
        return try await request(
            endpoint: "/attendance/\(workHistoryId)/check-in",
            method: "POST"
        )
    }

    func checkOut(workHistoryId: String) async throws -> WorkHistory {
        return try await request(
            endpoint: "/attendance/\(workHistoryId)/check-out",
            method: "POST"
        )
    }

    // QR Code Check-in with location (idempotency key for duplicate prevention)
    // jobId: QRペイロード `jobId|token` から抽出した求人ID。バックエンドは応募照合に
    // job_id を必要とするため明示送信する（未指定だと該当応募が見つからず失敗する）。
    func checkInWithQR(token: String, jobId: String? = nil, latitude: Double?, longitude: Double?, deviceTime: String) async throws -> CheckInResponse {
        var body: [String: Any] = [
            "token": token,
            "device_time": deviceTime
        ]
        if let jobId = jobId, !jobId.isEmpty { body["job_id"] = jobId }
        if let lat = latitude { body["latitude"] = lat }
        if let lng = longitude { body["longitude"] = lng }

        return try await request(
            endpoint: "/attendance/qr-check-in",
            method: "POST",
            body: body,
            idempotencyKey: "checkin-\(token)-\(deviceTime)"
        )
    }

    // QR Code Check-out with location
    func checkOutWithQR(token: String, latitude: Double?, longitude: Double?, deviceTime: String, breakMinutes: Int? = nil) async throws -> CheckOutResponse {
        var body: [String: Any] = [
            "token": token,
            "device_time": deviceTime
        ]
        if let lat = latitude { body["latitude"] = lat }
        if let lng = longitude { body["longitude"] = lng }
        if let breakMin = breakMinutes { body["break_minutes"] = breakMin }

        return try await request(
            endpoint: "/attendance/qr-check-out",
            method: "POST",
            body: body,
            idempotencyKey: "checkout-qr-\(token)-\(deviceTime)"
        )
    }

    // Check-out with location (idempotency key for duplicate prevention)
    func checkOutWithLocation(applicationId: String, latitude: Double?, longitude: Double?, deviceTime: String, breakMinutes: Int? = nil) async throws -> CheckOutResponse {
        var body: [String: Any] = [
            "device_time": deviceTime
        ]
        if let lat = latitude { body["latitude"] = lat }
        if let lng = longitude { body["longitude"] = lng }
        if let breakMin = breakMinutes { body["break_minutes"] = breakMin }

        return try await request(
            endpoint: "/attendance/\(applicationId)/check-out",
            method: "POST",
            body: body,
            idempotencyKey: "checkout-\(applicationId)-\(deviceTime)"
        )
    }

    // MARK: - Break Tracking

    func startBreak(applicationId: String) async throws -> GenericAPIResponse {
        return try await request(
            endpoint: "/attendance/\(applicationId)/break/start",
            method: "POST"
        )
    }

    func endBreak(applicationId: String) async throws -> GenericAPIResponse {
        return try await request(
            endpoint: "/attendance/\(applicationId)/break/end",
            method: "POST"
        )
    }

    // MARK: - Instant Payment (Checkout → Charge → Wallet)

    func requestInstantPayment(applicationId: String) async throws -> InstantPaymentResponse {
        return try await request(
            endpoint: "/payments/instant/\(applicationId)",
            method: "POST",
            idempotencyKey: "instant-payment-\(applicationId)"
        )
    }

    // MARK: - Chat Endpoints

    func getChatRooms() async throws -> [ChatRoom] {
        return try await request(endpoint: "/chat/rooms")
    }

    /// 承認後にチャットルームを作成（既にあれば既存を返す）
    func createChatRoom(applicationId: String, jobId: String, workerId: String) async throws -> ChatRoom {
        return try await request(
            endpoint: "/chat/rooms",
            method: "POST",
            body: [
                "application_id": applicationId,
                "job_id": jobId,
                "worker_id": workerId
            ],
            idempotencyKey: "chat-room-\(applicationId)"
        )
    }

    func getChatMessages(roomId: String) async throws -> [ChatMessage] {
        return try await request(endpoint: "/chat/rooms/\(roomId)/messages")
    }

    func sendMessage(roomId: String, content: String) async throws -> ChatMessage {
        let endpoint = "/chat/rooms/\(roomId)/send"
        let body: [String: Any] = ["content": content]

        do {
            return try await request(
                endpoint: endpoint,
                method: "POST",
                body: body
            )
        } catch let error as APIError {
            // オフライン時はキューに保存して後で再送
            if case .offline = error {
                if let bodyData = try? JSONSerialization.data(withJSONObject: body) {
                    await OfflineQueueManager.shared.enqueue(
                        endpoint: endpoint,
                        method: "POST",
                        body: bodyData
                    )
                }
            }
            throw error
        }
    }

    func sendMessageWithImage(roomId: String, content: String?, imageBase64: String) async throws -> ChatMessage {
        var body: [String: Any] = [
            "message_type": "image",
            "image": imageBase64
        ]
        if let content = content {
            body["content"] = content
        }
        return try await request(
            endpoint: "/chat/rooms/\(roomId)/send",
            method: "POST",
            body: body
        )
    }

    func sendMessageWithFile(roomId: String, content: String?, fileBase64: String, fileName: String) async throws -> ChatMessage {
        var body: [String: Any] = [
            "message_type": "file",
            "file": fileBase64,
            "file_name": fileName
        ]
        if let content = content {
            body["content"] = content
        }
        return try await request(
            endpoint: "/chat/rooms/\(roomId)/send",
            method: "POST",
            body: body
        )
    }

    // MARK: - Employer Endpoints

    func getEmployerStats() async throws -> EmployerStats {
        let cacheKey = "employer_stats"
        do {
            let stats: EmployerStats = try await request(endpoint: "/employer/stats")
            CacheService.shared.save(stats, forKey: cacheKey)
            return stats
        } catch {
            if let cached = CacheService.shared.load(EmployerStats.self, forKey: cacheKey, ttl: 60 * 60) {
                return cached
            }
            throw error
        }
    }

    func getEmployerProfile() async throws -> EmployerProfile {
        let cacheKey = "employer_profile"
        do {
            let profile: EmployerProfile = try await request(endpoint: "/employers/profile")
            CacheService.shared.save(profile, forKey: cacheKey)
            return profile
        } catch {
            // 永続キャッシュ（TTLなし）: 修正するまでデータを保持
            if let cached = CacheService.shared.loadPermanent(EmployerProfile.self, forKey: cacheKey) {
                return cached
            }
            throw error
        }
    }

    func getPublicEmployerProfile(employerId: String) async throws -> EmployerProfile {
        return try await request(endpoint: "/employer-profiles/\(employerId)")
    }

    func updateEmployerProfile(
        businessName: String?,
        description: String?,
        prefecture: String?,
        city: String?,
        address: String?,
        contactPhone: String?,
        contactEmail: String?
    ) async throws -> EmployerProfile {
        var body: [String: Any] = [:]
        if let businessName = businessName { body["company_name"] = businessName }
        if let description = description { body["description"] = description }
        if let prefecture = prefecture { body["prefecture"] = prefecture }
        if let city = city { body["city"] = city }
        if let address = address { body["address"] = address }
        if let contactPhone = contactPhone { body["phone"] = contactPhone }
        if let contactEmail = contactEmail { body["email"] = contactEmail }

        do {
            let profile: EmployerProfile = try await request(
                endpoint: "/employers/profile",
                method: "PUT",
                body: body
            )
            CacheService.shared.save(profile, forKey: "employer_profile")
            return profile
        } catch APIError.decodingError {
            let _: SimpleResponse = try await request(
                endpoint: "/employers/profile",
                method: "PUT",
                body: body
            )
            CacheService.shared.remove(forKey: "employer_profile")
            return try await getEmployerProfile()
        }
    }

    func getEmployerJobs() async throws -> [Job] {
        let cacheKey = "employer_jobs"
        do {
            // まず直接配列としてデコード
            let jobs: [Job] = try await request(endpoint: "/employer/jobs")
            CacheService.shared.save(jobs, forKey: cacheKey)
            return jobs
        } catch APIError.decodingError {
            // {"data": [...]} ラッパー形式を試行
            do {
                struct WrappedJobs: Codable { let data: [Job]?; let jobs: [Job]? }
                let wrapped: WrappedJobs = try await request(endpoint: "/employer/jobs")
                let jobs = wrapped.data ?? wrapped.jobs ?? []
                CacheService.shared.save(jobs, forKey: cacheKey)
                return jobs
            } catch {
                if let cached = CacheService.shared.load([Job].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                    return cached
                }
                return []
            }
        } catch {
            if let cached = CacheService.shared.load([Job].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func invalidateEmployerJobsCache() {
        CacheService.shared.remove(forKey: "employer_jobs")
    }

    func createJob(
        title: String,
        description: String,
        prefecture: String,
        city: String,
        address: String?,
        hourlyWage: Int?,
        dailyWage: Int?,
        workDate: String?,
        workDateEnd: String? = nil,
        startTime: String,
        endTime: String,
        requiredPeople: Int,
        categories: [String]?,
        requirements: String?,
        benefits: String?,
        paymentType: String? = nil
    ) async throws -> Job {
        var body: [String: Any] = [
            "title": title,
            "description": description,
            "prefecture": prefecture,
            "city": city,
            "start_time": startTime,
            "end_time": endTime,
            // バックエンドは work_time を work_time_start/end から組み立てる（未送信だと "None-None" が保存される）
            "work_time_start": startTime,
            "work_time_end": endTime,
            "required_people": requiredPeople
        ]
        if let address = address { body["address"] = address }
        if let hourlyWage = hourlyWage { body["hourly_wage"] = hourlyWage }
        if let dailyWage = dailyWage { body["daily_wage"] = dailyWage }
        if let workDate = workDate { body["work_date"] = workDate }
        if let workDateEnd = workDateEnd { body["work_date_end"] = workDateEnd }
        if let categories = categories { body["categories"] = categories }
        if let requirements = requirements { body["requirements"] = requirements }
        if let benefits = benefits { body["benefits"] = benefits }
        if let paymentType = paymentType { body["payment_type"] = paymentType }

        let job: Job = try await request(
            endpoint: "/employer/jobs",
            method: "POST",
            body: body
        )
        invalidateEmployerJobsCache()
        CacheService.shared.remove(forKey: "jobs_page1")
        return job
    }

    func createJobWithImages(
        title: String,
        description: String,
        prefecture: String,
        city: String,
        address: String?,
        hourlyWage: Int?,
        dailyWage: Int?,
        workDate: String?,
        workDateEnd: String? = nil,
        startTime: String,
        endTime: String,
        requiredPeople: Int,
        categories: [String]?,
        requirements: String?,
        benefits: String?,
        images: [String],
        thumbnailIndex: Int,
        paymentType: String? = nil,
        videoBase64: String? = nil,
        transportationFee: Int? = nil,
        dressCode: String? = nil,
        accessInfo: String? = nil,
        itemsToBring: String? = nil,
        breakMinutes: Int? = nil,
        autoMessage: String? = nil,
        recurrenceFrequency: String? = nil,
        recurrenceEndDate: String? = nil
    ) async throws -> Job {
        var body: [String: Any] = [
            "title": title,
            "description": description,
            "prefecture": prefecture,
            "city": city,
            "start_time": startTime,
            "end_time": endTime,
            // バックエンドは work_time を work_time_start/end から組み立てる（未送信だと "None-None" が保存される）
            "work_time_start": startTime,
            "work_time_end": endTime,
            "required_people": requiredPeople
        ]
        if let address = address { body["address"] = address }
        if let hourlyWage = hourlyWage { body["hourly_wage"] = hourlyWage }
        if let dailyWage = dailyWage { body["daily_wage"] = dailyWage }
        if let workDate = workDate { body["work_date"] = workDate }
        if let workDateEnd = workDateEnd { body["work_date_end"] = workDateEnd }
        if let categories = categories { body["categories"] = categories }
        if let requirements = requirements { body["requirements"] = requirements }
        if let benefits = benefits { body["benefits"] = benefits }
        if let paymentType = paymentType { body["payment_type"] = paymentType }
        // 構造化項目（description連結に加えてサーバに個別保存し、精算・表示に利用可能にする）
        if let transportationFee = transportationFee { body["transportation_fee"] = transportationFee }
        if let dressCode = dressCode, !dressCode.isEmpty { body["dress_code"] = dressCode }
        if let accessInfo = accessInfo, !accessInfo.isEmpty { body["access_info"] = accessInfo }
        if let itemsToBring = itemsToBring, !itemsToBring.isEmpty { body["items_to_bring"] = itemsToBring }
        if let breakMinutes = breakMinutes { body["break_minutes"] = breakMinutes }
        if let autoMessage = autoMessage, !autoMessage.isEmpty { body["auto_message"] = autoMessage }
        // 定期求人: サーバーが終了日までの各勤務日に求人を作成する
        if let freq = recurrenceFrequency, let end = recurrenceEndDate {
            body["recurrence"] = ["frequency": freq, "end_date": end]
        }

        // Add images as base64
        if !images.isEmpty {
            body["images"] = images
            body["thumbnail_index"] = thumbnailIndex
        }

        // Add video as base64
        if let videoBase64 = videoBase64 {
            body["video"] = videoBase64
        }

        // プレミアムプランの場合、優先表示フラグを自動付与
        if await PlanManager.shared.isPremium {
            body["priority_listing"] = true
        }

        let job: Job = try await request(
            endpoint: "/employer/jobs",
            method: "POST",
            body: body
        )
        invalidateEmployerJobsCache()
        CacheService.shared.remove(forKey: "jobs_page1")
        return job
    }

    func updateJob(jobId: String, updates: [String: Any]) async throws -> Job {
        do {
            let job: Job = try await request(
                endpoint: "/employer/jobs/\(jobId)",
                method: "PUT",
                body: updates
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return job
        } catch APIError.decodingError {
            let _: SimpleResponse = try await request(
                endpoint: "/employer/jobs/\(jobId)",
                method: "PUT",
                body: updates
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return try await request(endpoint: "/jobs/\(jobId)")
        }
    }

    func deleteJob(jobId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/employer/jobs/\(jobId)",
            method: "DELETE"
        )
        invalidateEmployerJobsCache()
        CacheService.shared.remove(forKey: "jobs_page1")
        return result
    }

    func publishJob(jobId: String) async throws -> SimpleResponse {
        do {
            let result: SimpleResponse = try await request(
                endpoint: "/employer/jobs/\(jobId)/publish",
                method: "POST"
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return result
        } catch APIError.decodingError {
            // バックエンドがJobオブジェクトを返す場合
            let _: Job = try await request(
                endpoint: "/employer/jobs/\(jobId)/publish",
                method: "POST"
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return SimpleResponse(ok: true, message: "公開しました")
        }
    }

    func closeJob(jobId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/employer/jobs/\(jobId)/close",
            method: "PUT"
        )
        invalidateEmployerJobsCache()
        CacheService.shared.remove(forKey: "jobs_page1")
        return result
    }

    func cancelShift(jobId: String, reason: String, notifyWorkers: Bool) async throws -> SimpleResponse {
        let body: [String: Any] = [
            "reason": reason,
            "notify_workers": notifyWorkers
        ]
        let result: SimpleResponse = try await request(
            endpoint: "/employer/jobs/\(jobId)/cancel",
            method: "POST",
            body: body
        )
        invalidateEmployerJobsCache()
        CacheService.shared.remove(forKey: "jobs_page1")
        return result
    }

    func repostJob(jobId: String, workDate: String?, hourlyRate: Int?, requiredPeople: Int?) async throws -> SimpleResponse {
        var body: [String: Any] = [:]
        if let workDate = workDate { body["work_date"] = workDate }
        if let hourlyRate = hourlyRate { body["hourly_rate"] = hourlyRate }
        if let requiredPeople = requiredPeople { body["required_people"] = requiredPeople }
        do {
            let result: SimpleResponse = try await request(
                endpoint: "/employer/jobs/\(jobId)/repost",
                method: "POST",
                body: body
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return result
        } catch APIError.decodingError {
            let _: Job = try await request(
                endpoint: "/employer/jobs/\(jobId)/repost",
                method: "POST",
                body: body
            )
            invalidateEmployerJobsCache()
            CacheService.shared.remove(forKey: "jobs_page1")
            return SimpleResponse(ok: true, message: "再投稿しました")
        }
    }

    func getEmployerApplications() async throws -> [Application] {
        let cacheKey = "employer_applications"
        do {
            let apps: [Application] = try await request(endpoint: "/employer/applications")
            CacheService.shared.save(apps, forKey: cacheKey)
            return apps
        } catch APIError.decodingError {
            // {"data": [...]} ラッパー形式を試行
            do {
                struct WrappedApps: Codable { let data: [Application]?; let applications: [Application]? }
                let wrapped: WrappedApps = try await request(endpoint: "/employer/applications")
                let apps = wrapped.data ?? wrapped.applications ?? []
                CacheService.shared.save(apps, forKey: cacheKey)
                return apps
            } catch {
                if let cached = CacheService.shared.load([Application].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                    return cached
                }
                return []
            }
        } catch {
            if let cached = CacheService.shared.load([Application].self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func approveApplication(applicationId: String) async throws -> SimpleResponse {
        // バックエンドが Application or SimpleResponse を返す可能性があるため、両方に対応
        do {
            let result: SimpleResponse = try await request(
                endpoint: "/employer/applications/\(applicationId)/approve",
                method: "POST",
                idempotencyKey: "approve-\(applicationId)"
            )
            CacheService.shared.remove(forKey: "employer_applications")
            return result
        } catch APIError.decodingError {
            // SimpleResponseでデコード失敗 → Applicationとして再試行
            let _: Application = try await request(
                endpoint: "/employer/applications/\(applicationId)/approve",
                method: "POST",
                idempotencyKey: "approve-\(applicationId)-retry"
            )
            CacheService.shared.remove(forKey: "employer_applications")
            return SimpleResponse(ok: true, message: "承認しました")
        }
    }

    func rejectApplication(applicationId: String, reason: String?) async throws -> SimpleResponse {
        var body: [String: Any] = [:]
        if let reason = reason { body["reason"] = reason }
        do {
            let result: SimpleResponse = try await request(
                endpoint: "/employer/applications/\(applicationId)/reject",
                method: "POST",
                body: body,
                idempotencyKey: "reject-\(applicationId)"
            )
            CacheService.shared.remove(forKey: "employer_applications")
            return result
        } catch APIError.decodingError {
            let _: Application = try await request(
                endpoint: "/employer/applications/\(applicationId)/reject",
                method: "POST",
                body: body,
                idempotencyKey: "reject-\(applicationId)-retry"
            )
            CacheService.shared.remove(forKey: "employer_applications")
            return SimpleResponse(ok: true, message: "却下しました")
        }
    }

    func reportNoShow(applicationId: String) async throws -> SimpleResponse {
        let result: SimpleResponse = try await request(
            endpoint: "/employer/applications/\(applicationId)/no-show",
            method: "POST",
            idempotencyKey: "noshow-\(applicationId)"
        )
        CacheService.shared.remove(forKey: "employer_applications")
        return result
    }

    // MARK: - Payment Endpoints (Stripe)

    func getPaymentMethods() async throws -> [PaymentMethod] {
        return try await request(endpoint: "/payment/methods")
    }

    func createSetupIntent() async throws -> PaymentIntent {
        return try await request(
            endpoint: "/payment/setup-intent",
            method: "POST"
        )
    }

    func attachPaymentMethod(paymentMethodId: String) async throws -> PaymentMethod {
        return try await request(
            endpoint: "/payment/methods/add",
            method: "POST",
            body: ["payment_method_id": paymentMethodId]
        )
    }

    func deletePaymentMethod(paymentMethodId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/payment/methods/\(paymentMethodId)",
            method: "DELETE"
        )
    }

    func setDefaultPaymentMethod(paymentMethodId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/payment/methods/\(paymentMethodId)/default",
            method: "POST"
        )
    }

    // Get payment quote for a job/worker
    func getPaymentQuote(jobId: String, workerId: String, hours: Double) async throws -> PaymentQuoteResponse {
        return try await request(
            endpoint: "/payment/quote",
            method: "POST",
            body: [
                "job_id": jobId,
                "worker_id": workerId,
                "hours": hours
            ]
        )
    }

    // Process payment charge
    func chargePayment(
        jobId: String,
        workerId: String,
        amount: Int,
        paymentMethodId: String,
        idempotencyKey: String
    ) async throws -> PaymentChargeResponse {
        return try await request(
            endpoint: "/payment/charge",
            method: "POST",
            body: [
                "job_id": jobId,
                "worker_id": workerId,
                "amount": amount,
                "payment_method_id": paymentMethodId,
                "idempotency_key": idempotencyKey
            ]
        )
    }

    // Manual payment for manual settlement jobs
    func submitManualPayment(
        timesheetId: String,
        basePay: Int,
        transportationFee: Int,
        overtimeMinutes: Int,
        overtimePay: Int,
        totalAmount: Int,
        paymentMethodId: String,
        idempotencyKey: String
    ) async throws -> ManualPaymentResponse {
        return try await request(
            endpoint: "/payment/manual",
            method: "POST",
            body: [
                "timesheet_id": timesheetId,
                "base_pay": basePay,
                "transportation_fee": transportationFee,
                "overtime_minutes": overtimeMinutes,
                "overtime_pay": overtimePay,
                "total_amount": totalAmount,
                "payment_method_id": paymentMethodId,
                "idempotency_key": idempotencyKey
            ]
        )
    }

    // MARK: - Platform Fee

    func getPlatformFeePercent() async throws -> PlatformFeeResponse {
        return try await request(endpoint: "/settings/platform-fee")
    }

    // MARK: - Notifications

    func getNotifications() async throws -> [AppNotification] {
        return try await request(endpoint: "/notifications")
    }

    func markNotificationRead(notificationId: String) async throws -> SimpleResponse {
        // "welcome" はバックエンドが通知0件時に動的に返す擬似通知でDBに存在しない（既読APIは404になる）
        if notificationId == "welcome" { return SimpleResponse(ok: true, message: nil) }
        return try await request(
            endpoint: "/notifications/\(notificationId)/read",
            method: "POST"
        )
    }

    func markAllNotificationsRead() async throws -> SimpleResponse {
        return try await request(
            endpoint: "/notifications/read-all",
            method: "POST"
        )
    }

    // MARK: - Support / Contact

    func submitContactForm(category: String, subject: String, message: String, email: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/support/messages",
            method: "POST",
            body: [
                "category": category,
                "subject": subject,
                "message": message,
                "email": email
            ]
        )
    }

    // MARK: - Reviews

    func getMyReviews() async throws -> [Review] {
        return try await request(endpoint: "/reviews/my")
    }

    func submitReview(jobId: String, revieweeId: String, revieweeType: String = "employer", rating: Int, comment: String?) async throws -> SimpleResponse {
        // Backend requires: target_id, rating_type ("employer"|"job_seeker"), job_id
        let normalizedType = revieweeType.lowercased() == "employer" ? "employer" : "job_seeker"
        var body: [String: Any] = [
            "job_id": jobId,
            "target_id": revieweeId,
            "rating_type": normalizedType,
            "rating": rating
        ]
        if let comment = comment { body["comment"] = comment }

        do {
            let result: SimpleResponse = try await request(
                endpoint: "/reviews",
                method: "POST",
                body: body
            )
            return result
        } catch APIError.decodingError {
            let _: Review = try await request(
                endpoint: "/reviews",
                method: "POST",
                body: body
            )
            return SimpleResponse(ok: true, message: "レビューを送信しました")
        }
    }

    // MARK: - QR Code Endpoints

    func getJobQRCode(jobId: String, regenerate: Bool = false) async throws -> QRCodeResponse {
        // 通常は既存QRを使い回す。再生成ボタンのときだけ regenerate=true で新規発行
        return try await request(endpoint: "/employer/jobs/\(jobId)/qr-token" + (regenerate ? "?regenerate=true" : ""))
    }

    func regenerateJobQRCode(jobId: String) async throws -> QRCodeResponse {
        return try await request(
            endpoint: "/employer/jobs/\(jobId)/qr-token",
            method: "POST"
        )
    }

    // MARK: - Review Endpoints (Extended)

    func getJobReviews(jobId: String) async throws -> [Review] {
        return try await request(endpoint: "/reviews/job/\(jobId)")
    }

    func getPendingReviews() async throws -> [PendingReview] {
        return try await request(endpoint: "/reviews/pending")
    }

    // MARK: - Eligibility Check

    func checkApplicationEligibility(jobId: String) async throws -> EligibilityResponse {
        return try await request(endpoint: "/jobs/\(jobId)/eligibility")
    }

    // MARK: - Admin Endpoints

    func getAdminDashboardStats() async throws -> AdminDashboardStats {
        return try await request(endpoint: "/admin/dashboard/stats")
    }

    func getAdminRecentActivity() async throws -> [AdminActivity] {
        return try await request(endpoint: "/admin/dashboard/activity")
    }

    func getAdminUsers(
        search: String? = nil,
        userType: String? = nil,
        page: Int = 1,
        limit: Int = 20
    ) async throws -> [AdminUser] {
        var queryParams: [String] = ["page=\(page)", "limit=\(limit)"]
        if let search = search, !search.isEmpty {
            queryParams.append("search=\(search.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        if let userType = userType, userType != "all" {
            queryParams.append("user_type=\(userType)")
            queryParams.append("type=\(userType)")  // バックエンドの絞り込みパラメータ名は type
        }
        // バックエンドはページングに未対応で常に先頭100件を返すため、2ページ目以降は重複追加を防ぐため空にする
        if page > 1 { return [] }
        let endpoint = "/admin/users?" + queryParams.joined(separator: "&")
        return try await request(endpoint: endpoint)
    }

    func getAdminUserDetail(userId: String) async throws -> AdminUser {
        return try await request(endpoint: "/admin/users/\(userId)")
    }

    func banUser(userId: String, reason: String?) async throws -> SimpleResponse {
        var query = "status=banned"
        var body: [String: Any] = ["status": "banned"]
        if let reason = reason {
            body["reason"] = reason
            if let enc = reason.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                query += "&reason=\(enc)"
            }
        }
        return try await request(
            endpoint: "/admin/users/\(userId)/status?\(query)",
            method: "PUT",
            body: body
        )
    }

    func unbanUser(userId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/users/\(userId)/status?status=active",
            method: "PUT",
            body: ["status": "active"]
        )
    }

    func deleteUser(userId: String) async throws -> SimpleResponse {
        // Backend has no DELETE for users — soft-delete via status update.
        return try await request(
            endpoint: "/admin/users/\(userId)/status?status=deleted",
            method: "PUT",
            body: ["status": "deleted"]
        )
    }

    func getAdminJobs(
        search: String? = nil,
        status: String? = nil,
        page: Int = 1,
        limit: Int = 20
    ) async throws -> [AdminJob] {
        var queryParams: [String] = ["page=\(page)", "limit=\(limit)"]
        if let search = search, !search.isEmpty {
            queryParams.append("search=\(search.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
        }
        if let status = status, status != "all" {
            queryParams.append("status=\(status)")
        }
        // バックエンドはページングに未対応で常に先頭100件を返すため、2ページ目以降は重複追加を防ぐため空にする
        if page > 1 { return [] }
        let endpoint = "/admin/jobs?" + queryParams.joined(separator: "&")
        return try await request(endpoint: endpoint)
    }

    func approveJob(jobId: String) async throws -> SimpleResponse {
        return try await request(
            // 公開一覧は active/recruiting/open のみ表示するため、"approved" にすると求人が見えなくなる
            endpoint: "/admin/jobs/\(jobId)/status?status=active",
            method: "PUT",
            body: ["status": "active"]
        )
    }

    func suspendJob(jobId: String, reason: String?) async throws -> SimpleResponse {
        var query = "status=suspended"
        var body: [String: Any] = ["status": "suspended"]
        if let reason = reason {
            body["reason"] = reason
            body["admin_note"] = reason  // バックエンドは admin_note を保存する
            if let enc = reason.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                query += "&reason=\(enc)"
            }
        }
        return try await request(
            endpoint: "/admin/jobs/\(jobId)/status?\(query)",
            method: "PUT",
            body: body
        )
    }

    func flagJob(jobId: String, reason: String) async throws -> SimpleResponse {
        let enc = reason.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return try await request(
            endpoint: "/admin/jobs/\(jobId)/status?status=flagged&reason=\(enc)",
            method: "PUT",
            body: ["status": "flagged", "reason": reason, "admin_note": reason]
        )
    }

    func getAdminWithdrawals(status: String? = nil) async throws -> [AdminWithdrawalRequest] {
        var endpoint = "/admin/withdrawals"
        if let status = status, status != "all" {
            endpoint += "?status=\(status)"
        }
        return try await request(endpoint: endpoint)
    }

    func approveWithdrawal(withdrawalId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/withdrawals/\(withdrawalId)/approve",
            method: "POST"
        )
    }

    func rejectWithdrawal(withdrawalId: String, reason: String?) async throws -> SimpleResponse {
        var body: [String: Any] = [:]
        if let reason = reason { body["reason"] = reason }
        return try await request(
            endpoint: "/admin/withdrawals/\(withdrawalId)/reject",
            method: "POST",
            body: body
        )
    }

    func getAdminIdentityVerifications(status: String? = nil) async throws -> [AdminIdentityVerification] {
        var endpoint = "/admin/identity-verifications"
        if let status = status, status != "all" {
            endpoint += "?status=\(status)"
        }
        return try await request(endpoint: endpoint)
    }

    func approveIdentityVerification(verificationId: String) async throws -> SimpleResponse {
        // Use PUT /admin/identity-verifications/{id} {status: "approved"} — the
        // POST .../approve route looks up by verification_id and 404s on case_id;
        // PUT works with case_id and is the canonical update path.
        return try await request(
            endpoint: "/admin/identity-verifications/\(verificationId)",
            method: "PUT",
            body: ["status": "approved"]
        )
    }

    func rejectIdentityVerification(verificationId: String, reason: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/identity-verifications/\(verificationId)",
            method: "PUT",
            body: ["status": "rejected", "admin_comment": reason]
        )
    }

    func getAdminBanners() async throws -> [AdminBanner] {
        return try await request(endpoint: "/admin/banners")
    }

    func createBanner(
        title: String,
        imageUrl: String,
        linkUrl: String?,
        isActive: Bool,
        startDate: String?,
        endDate: String?
    ) async throws -> SimpleResponse {
        // POST /admin/banners は {"ok": true} のみを返す（AdminBanner として受けると保存済みでも失敗扱いになる）
        var body: [String: Any] = [
            "title": title,
            "image_url": imageUrl,
            "is_active": isActive
        ]
        if let linkUrl = linkUrl { body["link_url"] = linkUrl }
        if let startDate = startDate { body["start_date"] = startDate }
        if let endDate = endDate { body["end_date"] = endDate }

        return try await request(
            endpoint: "/admin/banners",
            method: "POST",
            body: body
        )
    }

    func updateBanner(bannerId: String, updates: [String: Any]) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/banners/\(bannerId)",
            method: "PUT",
            body: updates
        )
    }

    func deleteBanner(bannerId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/banners/\(bannerId)",
            method: "DELETE"
        )
    }

    func getAdminSystemSettings() async throws -> AdminSystemSettings {
        return try await request(endpoint: "/admin/system-settings")
    }

    func updateAdminSystemSettings(settings: [String: Any]) async throws -> AdminSystemSettings {
        return try await request(
            endpoint: "/admin/system-settings",
            method: "PUT",
            body: settings
        )
    }

    func updateAdminSystemSettings(key: String, value: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/settings/\(key)",
            method: "PUT",
            body: ["value": value]
        )
    }

    // MARK: - KYC Settings

    func getKycSettings() async throws -> KycSettings {
        return try await request(endpoint: "/admin/settings/kyc")
    }

    func updateKycSettings(approvalMode: String) async throws -> KycSettings {
        return try await request(
            endpoint: "/admin/settings/kyc",
            method: "PUT",
            body: ["approval_mode": approvalMode]
        )
    }

    // MARK: - Favorites

    func getFavorites() async throws -> [FavoriteJob] {
        return try await request(endpoint: "/favorites")
    }

    func isFavorite(jobId: String) async throws -> Bool {
        struct FavoriteStatus: Codable { let isFavorite: Bool }
        let result: FavoriteStatus = try await request(endpoint: "/favorites/\(jobId)/status")
        return result.isFavorite
    }

    // MARK: - Qualifications

    func getQualifications() async throws -> [Qualification] {
        return try await request(endpoint: "/qualifications")
    }

    func addQualification(type: String, name: String, expiryDate: String?, imageData: Data) async throws -> SimpleResponse {
        let base64Image = imageData.base64EncodedString()
        let todayDate: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: Date())
        }()
        // バックエンドの `QualificationCreate` は `qualification_name`/`qualification_image`/
        // `obtained_date` を必須とする。旧フィールド名も互換のため併送する。
        var body: [String: Any] = [
            "qualification_name": name,
            "qualification_type": type,
            "qualification_image": base64Image,
            "obtained_date": todayDate,
            // legacy compatibility
            "type": type,
            "name": name,
            "image": base64Image
        ]
        if let expiry = expiryDate {
            body["expiry_date"] = expiry
            body["expiration_date"] = expiry
        }

        return try await request(
            endpoint: "/qualifications",
            method: "POST",
            body: body
        )
    }

    // MARK: - Badges

    func getBadges() async throws -> [Badge] {
        return try await request(endpoint: "/badges")
    }

    // MARK: - Earnings Goal

    func getEarningsGoal() async throws -> EarningsGoalData {
        return try await request(endpoint: "/earnings/goal")
    }

    func setEarningsGoal(amount: Int, period: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/earnings/goal",
            method: "POST",
            body: [
                "goal_amount": amount,
                "period": period
            ]
        )
    }

    func getRecentEarnings() async throws -> [EarningRecord] {
        return try await request(endpoint: "/earnings/recent")
    }

    func getEarningsStats() async throws -> EarningsStats {
        return try await request(endpoint: "/earnings/stats")
    }

    // MARK: - Employer Finance

    func getEmployerFinanceStats() async throws -> EmployerFinanceStats {
        return try await request(endpoint: "/employer/finance/stats")
    }

    // MARK: - Employer Timesheets

    func getEmployerTimesheets() async throws -> [TimesheetData] {
        return try await request(endpoint: "/employer/timesheets")
    }

    func updateTimesheet(timesheetId: String, approved: Bool) async throws -> SimpleResponse {
        if approved {
            // 承認＝精算。approve-and-pay はワーカーへ報酬を確定しウォレットへ反映する
            // （Stripe設定時はカード課金＝自動精算、未設定/カード無しは手動精算でウォレット反映）。
            return try await request(
                endpoint: "/employer/timesheets/\(timesheetId)/approve-and-pay",
                method: "POST"
            )
        }
        // PUT /employer/timesheets/{id} は旧 work_records コレクションを更新するため常に404になる。
        // timesheets を更新する POST /employer/timesheets/{id}/reject を使う。
        return try await request(
            endpoint: "/employer/timesheets/\(timesheetId)/reject",
            method: "POST"
        )
    }
}

// MARK: - KYC Settings Model

struct KycSettings: Codable {
    let approvalMode: String
}

// MARK: - Earnings Stats Model

struct EarningsStats: Codable {
    let totalEarnings: Int
    let thisMonthEarnings: Int
    let lastMonthEarnings: Int
    let averagePerJob: Int
}

// MARK: - Employer Finance Models

struct EmployerFinanceStats: Codable {
    let thisMonthTotal: Int?
    let thisMonthHires: Int?
    let totalFees: Int?
    let totalPayments: Int?
    let monthlyBreakdown: [MonthlyBreakdown]?
    let recentTransactions: [TransactionData]?
}

struct MonthlyBreakdown: Codable {
    let month: String?
    let amount: Int?
}

struct TransactionData: Codable {
    let id: String
    let description: String?
    let amount: Int?
    let date: String?
    let type: String?
}

// MARK: - Timesheet Model

struct TimesheetData: Codable, Identifiable {
    let id: String
    let workerId: String?
    let jobId: String?
    let workerName: String?
    let jobTitle: String?
    let date: String?
    let checkIn: String?
    let checkOut: String?
    let amount: Int?
    let status: String?
    let paymentType: String?
    let hourlyWage: Int?
    let scheduledHours: Double?
    let transportationFee: Int?
    let overtimeMinutes: Int?
    let overtimePay: Int?
}

extension TimesheetData {
    private enum LenientKeys: String, CodingKey {
        case id, workerId, jobId, workerName, jobTitle, date, checkIn, checkOut, amount, status
        case paymentType, hourlyWage, scheduledHours, transportationFee, overtimeMinutes, overtimePay
        case startTime, endTime, workDate, totalHours, totalPaid
    }

    /// ISO8601（マイクロ秒・タイムゾーン無しも許容）を Date に変換
    private static func parseISO(_ raw: String?) -> Date? {
        guard var s = raw, s.count >= 19, s.contains("T") else { return nil }
        if let dot = s.firstIndex(of: ".") {
            // 小数秒を除去（Python の isoformat はマイクロ秒6桁を返す）
            var end = s.index(after: dot)
            while end < s.endIndex, s[end].isNumber { end = s.index(after: end) }
            s.removeSubrange(dot..<end)
        }
        let tail = s.dropFirst(19)
        if !(tail.contains("Z") || tail.contains("+") || tail.contains("-")) { s += "Z" }  // utcnow() 由来はUTC
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func localString(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = format
        return f.string(from: date)
    }

    // 事業者の勤怠一覧(/employer/timesheets)はタイムシートの生ドキュメント（start_time/end_time/total_hours）を返し、
    // check_in/check_out/date/amount を含まない。表示・精算額が「--:--」「¥0」にならないよう生フィールドから補完する。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: LenientKeys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        workerId = c.lenientString(.workerId)
        jobId = c.lenientString(.jobId)
        workerName = c.lenientString(.workerName)
        jobTitle = c.lenientString(.jobTitle)
        status = c.lenientString(.status)
        paymentType = c.lenientString(.paymentType)
        hourlyWage = c.lenientInt(.hourlyWage)
        scheduledHours = c.lenientDouble(.scheduledHours)
        transportationFee = c.lenientInt(.transportationFee)
        overtimeMinutes = c.lenientInt(.overtimeMinutes)
        overtimePay = c.lenientInt(.overtimePay)

        let start = Self.parseISO(c.lenientString(.startTime))
        let end = Self.parseISO(c.lenientString(.endTime))
        checkIn = c.lenientString(.checkIn) ?? start.map { Self.localString($0, "HH:mm") }
        checkOut = c.lenientString(.checkOut) ?? end.map { Self.localString($0, "HH:mm") }
        date = c.lenientString(.date)
            ?? c.lenientString(.workDate).map { String($0.prefix(10)) }
            ?? start.map { Self.localString($0, "yyyy-MM-dd") }

        if let explicit = c.lenientInt(.amount) {
            amount = explicit
        } else if let paid = c.lenientInt(.totalPaid) {
            amount = paid
        } else if let hours = c.lenientDouble(.totalHours), let wage = hourlyWage, wage > 0 {
            amount = Int(hours * Double(wage))
        } else {
            amount = nil
        }
    }
}

// Note: ErrorResponse is defined in AuthView.swift

// MARK: - Admin Qualifications

extension APIClient {
    func getAdminQualifications(status: String? = nil) async throws -> [AdminQualification] {
        var endpoint = "/admin/qualifications"
        if let status = status, status != "all" {
            endpoint += "?status=\(status)"
        }
        return try await request(endpoint: endpoint)
    }

    func getAdminQualificationDetail(qualificationId: String) async throws -> AdminQualification {
        return try await request(endpoint: "/admin/qualifications/\(qualificationId)")
    }

    func approveQualification(qualificationId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/qualifications/\(qualificationId)",
            method: "PUT",
            body: ["status": "approved"]
        )
    }

    func rejectQualification(qualificationId: String, reason: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/qualifications/\(qualificationId)",
            method: "PUT",
            body: ["status": "rejected", "rejection_reason": reason]
        )
    }
}

// MARK: - Admin Ads/Banners Management

extension APIClient {
    func getAdminBannerSlots() async throws -> [AdminBannerSlot] {
        return try await request(endpoint: "/admin/banners/slots")
    }

    func getAdminBannerCandidates() async throws -> [AdminBannerSlot] {
        return try await request(endpoint: "/admin/banners/candidates")
    }

    func updateBannerOrder(orderedIds: [String]) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/banners/order",
            method: "PUT",
            body: ["ordered_ids": orderedIds]
        )
    }

    func createBannerWithImage(imageBase64: String, linkUrl: String, description: String, months: Int) async throws -> AdminBannerSlot {
        return try await request(
            endpoint: "/admin/banners",
            method: "POST",
            body: [
                "image_base64": imageBase64,
                "link_url": linkUrl,
                "description": description,
                "months": months
            ]
        )
    }

    func getAdminAdSettings() async throws -> AdminAdSettings {
        return try await request(endpoint: "/admin/settings")
    }

    func updateAdSetting(key: String, value: String, description: String, category: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/settings/\(key)",
            method: "POST",
            body: [
                "value": value,
                "description": description,
                "category": category
            ]
        )
    }
}

// MARK: - User Settings

extension APIClient {
    func getNotificationSettings() async throws -> NotificationSettings {
        return try await request(endpoint: "/settings/notifications")
    }

    func updateNotificationSettings(settings: [String: Any]) async throws -> NotificationSettings {
        return try await request(
            endpoint: "/settings/notifications",
            method: "PUT",
            body: settings
        )
    }

    func getEmailSettings() async throws -> EmailSettings {
        return try await request(endpoint: "/settings/email")
    }

    func updateEmailSettings(settings: [String: Bool]) async throws -> EmailSettings {
        return try await request(
            endpoint: "/settings/email",
            method: "PUT",
            body: settings
        )
    }

    func getLocationSettings() async throws -> LocationSettings {
        return try await request(endpoint: "/settings/location")
    }

    func updateLocationSettings(prefecture: String, city: String, radius: Int) async throws -> LocationSettings {
        return try await request(
            endpoint: "/settings/location",
            method: "PUT",
            body: [
                "prefecture": prefecture,
                "city": city,
                "search_radius_km": radius
            ]
        )
    }

    func getMutedEmployers() async throws -> [MutedEmployer] {
        return try await request(endpoint: "/settings/muted-employers")
    }

    func muteEmployer(employerId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/settings/muted-employers/\(employerId)",
            method: "POST"
        )
    }

    func unmuteEmployer(employerId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/settings/muted-employers/\(employerId)",
            method: "DELETE"
        )
    }
}

// MARK: - Timesheet Adjustments

extension APIClient {
    func requestTimesheetAdjustment(
        applicationId: String,
        requestedCheckIn: String?,
        requestedCheckOut: String?,
        reason: String
    ) async throws -> SimpleResponse {
        var body: [String: Any] = ["reason": reason]
        if let checkIn = requestedCheckIn { body["requested_check_in"] = checkIn }
        if let checkOut = requestedCheckOut { body["requested_check_out"] = checkOut }

        return try await request(
            endpoint: "/timesheet/\(applicationId)/adjustment-request",
            method: "POST",
            body: body
        )
    }

    func getMyTimesheetAdjustments() async throws -> [TimesheetAdjustment] {
        return try await request(endpoint: "/timesheet/adjustment-requests")
    }
}

// MARK: - Admin Models

struct AdminQualification: Codable, Identifiable {
    let id: String
    let userId: String
    let userName: String?
    let userEmail: String?
    let qualificationName: String
    let qualificationType: String?
    let obtainedDate: String?
    let qualificationImage: String?
    let status: String
    let rejectionReason: String?
    let submittedAt: String?
    let reviewedAt: String?

    var statusDisplay: String {
        switch status {
        case "pending": return "確認中"
        case "approved": return "承認済"
        case "rejected": return "再提出要"
        default: return status
        }
    }
}

struct AdminBannerSlot: Codable, Identifiable {
    let id: String
    let imageUrl: String?
    let linkUrl: String
    let description: String?
    let expiresAt: String?
    let orderIndex: Int?
    let isActive: Bool?
}

struct AdminAdSettings: Codable {
    let bannerPriceMonthly: Int?
    let promotionPriceDaily: Int?
}

// MARK: - User Settings Models

struct NotificationSettings: Codable {
    var jobMatches: Bool
    var applicationUpdates: Bool
    var chatMessages: Bool
    var reminders: Bool
    var marketing: Bool
    var quietHoursEnabled: Bool?
    var quietHoursStart: Double?
    var quietHoursEnd: Double?
}

struct EmailSettings: Codable {
    var weeklyDigest: Bool
    var applicationAlerts: Bool
    var paymentReceipts: Bool
    var promotions: Bool
}

struct LocationSettings: Codable {
    var prefecture: String
    var city: String
    var searchRadiusKm: Int
}

struct MutedEmployer: Codable, Identifiable {
    let id: String
    let employerId: String
    let employerName: String
    let mutedAt: String
}

struct TimesheetAdjustment: Codable, Identifiable {
    let id: String
    let applicationId: String?
    let jobTitle: String?
    let originalCheckIn: String?
    let originalCheckOut: String?
    let requestedCheckIn: String?
    let requestedCheckOut: String?
    let reason: String?
    let status: String?
    let requestedAt: String?
    let reviewedAt: String?
}

// MARK: - Admin Mass Notifications

extension APIClient {
    func sendMassNotification(
        title: String,
        message: String,
        targetUserType: String?,
        targetUserIds: [String]?
    ) async throws -> MassNotificationResponse {
        var body: [String: Any] = [
            "title": title,
            "message": message
        ]
        if let userType = targetUserType {
            body["target_user_type"] = userType
        }
        if let userIds = targetUserIds {
            body["target_user_ids"] = userIds
        }

        return try await request(
            endpoint: "/admin/notifications/send",
            method: "POST",
            body: body
        )
    }

    func getAdminNotificationHistory() async throws -> [AdminNotificationRecord] {
        return try await request(endpoint: "/admin/notifications/history")
    }
}

// MARK: - Admin Data Export

extension APIClient {
    func exportUsersData(format: String = "json") async throws -> DataExportResponse {
        return try await request(
            endpoint: "/admin/export/users?format=\(format)"
        )
    }

    func exportJobsData(format: String = "json") async throws -> DataExportResponse {
        return try await request(
            endpoint: "/admin/export/jobs?format=\(format)"
        )
    }

    func exportTransactionsData(
        startDate: String?,
        endDate: String?,
        format: String = "json"
    ) async throws -> DataExportResponse {
        var endpoint = "/admin/export/transactions?format=\(format)"
        if let start = startDate {
            endpoint += "&start_date=\(start)"
        }
        if let end = endDate {
            endpoint += "&end_date=\(end)"
        }
        return try await request(endpoint: endpoint)
    }
}

// MARK: - Admin Analytics

extension APIClient {
    func getAdminAnalytics(period: String = "month") async throws -> AdminAnalytics {
        return try await request(endpoint: "/admin/analytics?period=\(period)")
    }

    func getAdminRevenueStats(period: String = "month") async throws -> AdminRevenueStats {
        return try await request(endpoint: "/admin/analytics/revenue?period=\(period)")
    }

    func getAdminUserGrowth(period: String = "month") async throws -> AdminUserGrowth {
        return try await request(endpoint: "/admin/analytics/user-growth?period=\(period)")
    }
}

// MARK: - Admin Wallet

extension APIClient {
    func getAdminWallet() async throws -> Wallet {
        return try await request(endpoint: "/admin/wallet")
    }

    func getAdminTransactions() async throws -> [Transaction] {
        let response: TransactionsResponse = try await request(endpoint: "/admin/wallet/transactions")
        return response.data
    }

    func getAdminBankAccounts() async throws -> [BankAccount] {
        let response: BankAccountsResponse = try await request(endpoint: "/admin/wallet/bank-accounts")
        return response.data
    }

    func addAdminBankAccount(
        bankName: String,
        branchName: String,
        accountType: String,
        accountNumber: String,
        accountHolderName: String
    ) async throws -> BankAccount {
        return try await request(
            endpoint: "/admin/wallet/bank-accounts",
            method: "POST",
            body: [
                "bank_name": bankName,
                "branch_name": branchName,
                "account_type": accountType,
                "account_number": accountNumber,
                "account_holder_name": accountHolderName
            ]
        )
    }

    func deleteAdminBankAccount(accountId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/wallet/bank-accounts/\(accountId)",
            method: "DELETE"
        )
    }

    func requestAdminWithdrawal(bankAccountId: String, amount: Int) async throws -> WithdrawalRequest {
        return try await request(
            endpoint: "/admin/wallet/withdrawal-request",
            method: "POST",
            body: [
                "bank_account_id": bankAccountId,
                "amount": amount
            ]
        )
    }

    func getAdminWithdrawalHistory() async throws -> [WithdrawalRequest] {
        return try await request(endpoint: "/admin/wallet/withdrawal-requests")
    }
}

// MARK: - Admin Category Management

extension APIClient {
    func getAdminCategories() async throws -> [AdminCategory] {
        return try await request(endpoint: "/admin/categories")
    }

    func createAdminCategory(name: String, label: String, description: String, icon: String, displayOrder: Int) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/categories", method: "POST", body: [
            "name": name, "label": label, "description": description, "icon": icon, "display_order": displayOrder
        ] as [String: Any])
    }

    func updateAdminCategory(categoryId: String, name: String, label: String, description: String, icon: String, displayOrder: Int) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/categories/\(categoryId)", method: "PUT", body: [
            "name": name, "label": label, "description": description, "icon": icon, "display_order": displayOrder
        ] as [String: Any])
    }

    func deleteAdminCategory(categoryId: String) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/categories/\(categoryId)", method: "DELETE")
    }
}

// MARK: - Admin Reports Management

extension APIClient {
    func getAdminReports(status: String? = nil) async throws -> [AdminReport] {
        var endpoint = "/admin/reports"
        if let s = status { endpoint += "?status=\(s)" }
        return try await request(endpoint: endpoint)
    }

    func updateAdminReport(reportId: String, status: String, adminNote: String?) async throws -> SimpleResponse {
        var body: [String: Any] = ["status": status]
        if let note = adminNote { body["admin_note"] = note }
        return try await request(endpoint: "/admin/reports/\(reportId)", method: "PUT", body: body)
    }

    func getAdminReportStats() async throws -> AdminReportStats {
        return try await request(endpoint: "/admin/reports/stats")
    }

    // MARK: - Admin Disputes (backed by /admin/reports on the backend)

    func getAdminDisputes(status: String? = nil) async throws -> [Dispute] {
        var endpoint = "/admin/reports"
        if let s = status { endpoint += "?status=\(s)" }
        return try await request(endpoint: endpoint)
    }

    func updateAdminDispute(disputeId: String, status: String, resolution: String?, adminNote: String?, resolvedAmount: Int?) async throws -> SimpleResponse {
        var query = "status=\(status.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? status)"
        var body: [String: Any] = ["status": status]
        if let note = adminNote {
            body["admin_note"] = note
            if let enc = note.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                query += "&admin_note=\(enc)"
            }
        }
        if let resolution = resolution { body["resolution"] = resolution }
        if let amount = resolvedAmount { body["resolved_amount"] = amount }
        _ = query
        // /admin/reports/{id}/status は "id" で検索し（一覧は _id を返す）、ステータスも列挙値のみのため404/422になる。
        // 一覧と同じIDで検索し自由なステータスを受け付ける PUT /admin/reports/{id} を使う。
        return try await request(
            endpoint: "/admin/reports/\(disputeId)",
            method: "PUT",
            body: body
        )
    }

    func escalateDispute(disputeId: String, note: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/admin/reports/\(disputeId)",
            method: "PUT",
            body: ["status": "escalated", "admin_note": note]
        )
    }
}

// MARK: - Admin CMS Content

extension APIClient {
    func getAdminContent(key: String) async throws -> AdminContent {
        return try await request(endpoint: "/admin/content/\(key)")
    }

    func updateAdminContent(key: String, title: String, content: String) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/content/\(key)", method: "PUT", body: [
            "title": title, "content": content, "content_type": "page"
        ])
    }
}

// MARK: - Admin API Keys

extension APIClient {
    func getAdminAPIKeys() async throws -> [AdminAPIKey] {
        return try await request(endpoint: "/admin/api-keys")
    }

    func getAdminGlobalAPIKeys() async throws -> AdminGlobalAPIKeys {
        return try await request(endpoint: "/admin/api-keys/global")
    }

    func updateAdminGlobalAPIKeys(keys: [String: String]) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/api-keys/global", method: "PUT", body: keys)
    }

    func createAdminAPIKey(name: String, description: String, permissions: [String]) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/api-keys", method: "POST", body: [
            "name": name, "description": description, "permissions": permissions
        ] as [String: Any])
    }

    func deleteAdminAPIKey(keyId: String) async throws -> SimpleResponse {
        return try await request(endpoint: "/admin/api-keys/\(keyId)", method: "DELETE")
    }
}

// MARK: - Admin Access Logs

extension APIClient {
    func getAdminAccessLogs() async throws -> [AdminAccessLog] {
        return try await request(endpoint: "/admin/access-logs")
    }
}

// MARK: - Admin Models (Additional)

struct AdminCategory: Codable, Identifiable {
    let id: String
    let name: String?
    let label: String?
    let description: String?
    let icon: String?
    let displayOrder: Int?
    let isActive: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, label, description, icon
        case displayOrder
        case isActive
    }
}

struct AdminReport: Codable, Identifiable {
    let id: String
    let reporterId: String?
    let reportedUserId: String?
    let reportedJobId: String?
    let type: String?
    let reason: String?
    let description: String?
    let status: String?
    let adminNote: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case reporterId
        case reportedUserId
        case reportedJobId
        case type, reason, description, status
        case adminNote
        case createdAt
    }

    var statusDisplay: String {
        switch status {
        case "pending": return "対応待ち"
        case "in_progress": return "対応中"
        case "resolved": return "解決済み"
        case "rejected": return "却下"
        default: return status ?? "不明"
        }
    }

    var statusColor: String {
        switch status {
        case "pending": return "orange"
        case "in_progress": return "blue"
        case "resolved": return "green"
        case "rejected": return "gray"
        default: return "gray"
        }
    }
}

struct AdminReportStats: Codable {
    let pending: Int
    let inProgress: Int?
    let resolved: Int
    let rejected: Int?
    let total: Int

    enum CodingKeys: String, CodingKey {
        case pending, resolved, rejected, total
        case inProgress
    }
}

struct AdminContent: Codable {
    let key: String?
    let title: String?
    let content: String?
    let contentType: String?

    enum CodingKeys: String, CodingKey {
        case key, title, content
        case contentType
    }
}

struct AdminAPIKey: Codable, Identifiable {
    let id: String
    let name: String?
    let description: String?
    let permissions: [String]?
    let key: String?
    let isActive: Bool?
    let usageCount: Int?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, description, permissions, key
        case isActive
        case usageCount
        case createdAt
    }
}

struct AdminGlobalAPIKeys: Codable {
    let googleMapsApiKey: String?
    let stripePk: String?
    let env: String?

    enum CodingKeys: String, CodingKey {
        case googleMapsApiKey
        case stripePk = "stripePublishableKey"
        case env
    }

    // env はバックエンドから辞書で返るため、文字列でなければ無視する（型不一致で全体が失敗していた）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleMapsApiKey = try? c.decodeIfPresent(String.self, forKey: .googleMapsApiKey)
        stripePk = try? c.decodeIfPresent(String.self, forKey: .stripePk)
        env = try? c.decodeIfPresent(String.self, forKey: .env)
    }
}

struct AdminAccessLog: Codable, Identifiable {
    var id: String { "\(timestamp ?? "")-\(action ?? "")" }
    let adminId: String?
    let adminName: String?
    let action: String?
    let timestamp: String?
    let ipAddress: String?
    let status: String?

    enum CodingKeys: String, CodingKey {
        case adminId
        case adminName
        case action, timestamp
        case ipAddress
        case status
    }
}

// MARK: - Employer Plan Management

extension APIClient {
    func getEmployerPlan() async throws -> EmployerPlanInfo {
        return try await request(endpoint: "/employer/plan")
    }

    func upgradeEmployerPlan(planId: String, paymentMethodId: String?) async throws -> EmployerPlanInfo {
        var body: [String: Any] = ["plan_id": planId]
        if let pmId = paymentMethodId {
            body["payment_method_id"] = pmId
        }
        return try await request(
            endpoint: "/employer/plan/upgrade",
            method: "POST",
            body: body
        )
    }

    func cancelEmployerPlan() async throws -> SimpleResponse {
        return try await request(
            endpoint: "/employer/plan/cancel",
            method: "POST"
        )
    }
}

// MARK: - Health Check

extension APIClient {
    func getHealthStatus() async throws -> HealthStatus {
        return try await request(endpoint: "/health", requiresAuth: false)
    }

    func getAppSettings() async throws -> AppSettings {
        return try await request(endpoint: "/settings/platform-fee", requiresAuth: false)
    }
}

// MARK: - Additional Models

struct MassNotificationResponse: Codable {
    let ok: Bool
    let sentCount: Int
    let message: String?
}

struct AdminNotificationRecord: Codable, Identifiable {
    let id: String
    let title: String
    let message: String
    let targetUserType: String?
    let sentCount: Int
    let sentAt: String
    let sentBy: String?
}

struct DataExportResponse: Codable {
    let ok: Bool
    let downloadUrl: String?
    let recordCount: Int
    let format: String
    /// format=json のとき、端末側でCSVを組み立てるための見出しと行
    let headers: [String]?
    let rows: [[String]]?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
        downloadUrl = try? c.decodeIfPresent(String.self, forKey: .downloadUrl)
        headers = try? c.decodeIfPresent([String].self, forKey: .headers)
        rows = try? c.decodeIfPresent([[String]].self, forKey: .rows)
        recordCount = (try? c.decodeIfPresent(Int.self, forKey: .recordCount)) ?? rows?.count ?? 0
        format = (try? c.decodeIfPresent(String.self, forKey: .format)) ?? "csv"
    }

    /// 見出しと行から CSV ファイル（Excel向けBOM付き）を一時フォルダに書き出してURLを返す
    func writeCSVFile(named name: String) -> URL? {
        guard let headers, let rows else { return nil }
        func esc(_ s: String) -> String {
            if s.contains(",") || s.contains("\"") || s.contains("\n") {
                return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return s
        }
        var text = "\u{FEFF}" + headers.map(esc).joined(separator: ",") + "\n"
        for r in rows { text += r.map(esc).joined(separator: ",") + "\n" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try text.data(using: .utf8)?.write(to: url); return url } catch { return nil }
    }
}

struct AppSettings: Codable {
    let minimumAppVersion: String?
    let maintenanceMode: Bool?

    enum CodingKeys: String, CodingKey {
        case minimumAppVersion
        case maintenanceMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        minimumAppVersion = try container.decodeIfPresent(String.self, forKey: .minimumAppVersion)
        maintenanceMode = try container.decodeIfPresent(Bool.self, forKey: .maintenanceMode)
    }
}

struct AdminAnalytics: Codable {
    let totalUsers: Int
    let totalJobs: Int
    let totalApplications: Int
    let totalRevenue: Int
    let activeUsers: Int
    let completedJobs: Int
    let averageRating: Double?
    let period: String
}

struct AdminRevenueStats: Codable {
    let totalRevenue: Int
    let platformFees: Int
    let payoutTotal: Int
    let pendingPayouts: Int
    let dailyBreakdown: [DailyRevenue]
}

struct DailyRevenue: Codable {
    let date: String
    let amount: Int
    let fees: Int
}

struct AdminUserGrowth: Codable {
    let totalUsers: Int
    let newUsersThisPeriod: Int
    let jobSeekerCount: Int
    let employerCount: Int
    let dailySignups: [DailySignup]
}

struct DailySignup: Codable {
    let date: String
    let count: Int
    let jobSeekers: Int
    let employers: Int
}

struct EmployerPlanInfo: Codable {
    let planId: String
    let planName: String
    let isActive: Bool
    let expiresAt: String?
    let features: [String]
    let monthlyPrice: Int?
    let maxJobPostings: Int?
    let maxApplicationsPerJob: Int?
}

struct HealthStatus: Codable {
    let status: String
    let version: String?
    let database: String?
    let timestamp: String?
    let estimatedEndTime: String?
}

// MARK: - Tax Documents

extension APIClient {
    func getTaxDocuments() async throws -> [TaxDocument] {
        return try await request(endpoint: "/tax-documents")
    }

    func downloadTaxDocument(documentId: String) async throws -> DataExportResponse {
        return try await request(endpoint: "/tax-documents/\(documentId)/download")
    }
}

struct TaxDocument: Codable, Identifiable {
    let id: String
    let year: Int
    let totalEarnings: Int
    let totalWithholding: Int
    let documentUrl: String?
    let issuedAt: String
}

// MARK: - Upcoming Work

extension APIClient {
    func getUpcomingWork() async throws -> [UpcomingWorkItem] {
        return try await request(endpoint: "/work/upcoming")
    }

    func checkIn(applicationId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/work/\(applicationId)/check-in",
            method: "POST"
        )
    }

    func checkOut(applicationId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/work/\(applicationId)/check-out",
            method: "POST"
        )
    }
}

struct UpcomingWorkItem: Codable, Identifiable {
    let id: String
    let applicationId: String
    let jobId: String
    let jobTitle: String
    let employerName: String
    let workDate: String
    let startTime: String
    let endTime: String
    let location: String
    let status: String
    let checkInTime: String?
    let checkOutTime: String?
}

// MARK: - Bug Report / Feedback

extension APIClient {
    func submitBugReport(
        category: String,
        title: String,
        description: String,
        deviceInfo: String
    ) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/feedback",
            method: "POST",
            body: [
                "category": category,
                "title": title,
                "description": description,
                "device_info": deviceInfo
            ]
        )
    }

    func getFeedbackHistory() async throws -> [FeedbackItem] {
        return try await request(endpoint: "/feedback")
    }
}

struct FeedbackItem: Codable, Identifiable {
    let id: String
    let category: String
    let title: String
    let description: String
    let status: String
    let createdAt: String
    let response: String?
}

// MARK: - Account Deletion

extension APIClient {
    func deleteMyAccount() async throws -> SimpleResponse {
        return try await request(
            endpoint: "/auth/me",
            method: "DELETE"
        )
    }
}

// MARK: - Device Token Registration

extension APIClient {
    // NOTE: Backend does not yet have an iOS APNs device-token endpoint.
    // `/push/subscribe` is Web Push only (requires browser subscription object).
    // Until the backend adds POST /auth/device-token for APNs, this call 404s
    // and is retried 3× then silently dropped in BytersApp.didRegisterForRemoteNotifications.
    // App functions normally; only server-initiated push is disabled.
    func registerDeviceToken(token: String, platform: String = "ios") async throws -> SimpleResponse {
        return try await request(
            endpoint: "/auth/device-token",
            method: "POST",
            body: ["token": token, "platform": platform]
        )
    }
}

// MARK: - Password Reset / Change

extension APIClient {
    func requestPasswordReset(email: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/auth/reset-password",
            method: "POST",
            body: ["email": email],
            requiresAuth: false
        )
    }

    func changePassword(currentPassword: String, newPassword: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/auth/change-password",
            method: "POST",
            body: [
                "current_password": currentPassword,
                "new_password": newPassword
            ]
        )
    }
}

// MARK: - Email Verification

extension APIClient {
    func resendVerificationEmail() async throws -> SimpleResponse {
        return try await request(
            endpoint: "/auth/resend-verification",
            method: "POST"
        )
    }
}

// MARK: - Distance Search

extension APIClient {
    func searchJobsByDistance(
        latitude: Double,
        longitude: Double,
        radiusKm: Int = 10,
        category: String? = nil
    ) async throws -> [Job] {
        var endpoint = "/jobs/search/nearby?lat=\(latitude)&lng=\(longitude)&radius=\(radiusKm)"
        if let cat = category {
            endpoint += "&category=\(cat.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
        }
        return try await request(endpoint: endpoint)
    }
}

// MARK: - Worker Score & Penalties

extension APIClient {
    func getWorkerScore() async throws -> WorkerScore {
        let cacheKey = "worker_score"
        do {
            let score: WorkerScore = try await request(endpoint: "/worker/score")
            CacheService.shared.save(score, forKey: cacheKey)
            return score
        } catch {
            if let cached = CacheService.shared.load(WorkerScore.self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func getPenalties() async throws -> [Penalty] {
        return try await request(endpoint: "/worker/penalties")
    }

    func getProfileCompletion() async throws -> ProfileCompletion {
        return try await request(endpoint: "/worker/profile-completion")
    }

    func getMonthlySummary(month: String? = nil) async throws -> MonthlySummary {
        var endpoint = "/worker/monthly-summary"
        if let month = month { endpoint += "?month=\(month)" }
        let cacheKey = "monthly_summary_\(month ?? "current")"
        do {
            let summary: MonthlySummary = try await request(endpoint: endpoint)
            CacheService.shared.save(summary, forKey: cacheKey)
            return summary
        } catch {
            if let cached = CacheService.shared.load(MonthlySummary.self, forKey: cacheKey, ttl: 60 * 60 * 24) {
                return cached
            }
            throw error
        }
    }

    func getMonthlySummaries() async throws -> [MonthlySummary] {
        return try await request(endpoint: "/worker/monthly-summaries")
    }
}

// MARK: - Banners

extension APIClient {
    func getHomeBanners() async throws -> [HomeBanner] {
        return try await request(endpoint: "/banners", requiresAuth: false)
    }
}

// MARK: - Job Templates

extension APIClient {
    func getJobTemplates() async throws -> [JobTemplate] {
        return try await request(endpoint: "/employer/job-templates")
    }

    func saveJobTemplate(name: String, jobData: [String: Any]) async throws -> JobTemplate {
        var body = jobData
        body["name"] = name
        return try await request(
            endpoint: "/employer/job-templates",
            method: "POST",
            body: body
        )
    }

    func deleteJobTemplate(templateId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/employer/job-templates/\(templateId)",
            method: "DELETE"
        )
    }

    func createJobFromTemplate(templateId: String, workDate: String, requiredPeople: Int?) async throws -> Job {
        var body: [String: Any] = ["work_date": workDate]
        if let people = requiredPeople { body["required_people"] = people }
        return try await request(
            endpoint: "/employer/job-templates/\(templateId)/create-job",
            method: "POST",
            body: body
        )
    }
}

// MARK: - Employer Timesheets (Bulk)

extension APIClient {
    func bulkApproveTimesheets(timesheetIds: [String]) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/employer/timesheets/bulk-approve",
            method: "POST",
            body: ["timesheet_ids": timesheetIds]
        )
    }

    func getEmployerTimesheetsByJob(jobId: String) async throws -> [TimesheetData] {
        return try await request(endpoint: "/employer/jobs/\(jobId)/timesheets")
    }
}

// MARK: - Worker Re-invite

extension APIClient {
    func reinviteWorker(workerId: String, jobId: String) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/employer/reinvite",
            method: "POST",
            body: ["worker_id": workerId, "job_id": jobId]
        )
    }

    func getReliableWorkers() async throws -> [ReliableWorker] {
        return try await request(endpoint: "/employer/reliable-workers")
    }
}

struct ReliableWorker: Codable, Identifiable {
    let id: String
    let name: String
    let completedJobs: Int
    let goodRate: Int
    let lastWorkedAt: String?
    let categories: [String]?
}

// MARK: - Bulk Message

extension APIClient {
    func sendBulkMessage(workerIds: [String], message: String, jobId: String?) async throws -> SimpleResponse {
        var body: [String: Any] = [
            "worker_ids": workerIds,
            "message": message
        ]
        if let jobId = jobId { body["job_id"] = jobId }
        return try await request(endpoint: "/employer/bulk-message", method: "POST", body: body)
    }

    func getJobWorkers(jobId: String?) async throws -> [JobWorker] {
        // バックエンドには求人別の /employer/jobs/{id}/workers が無い(404)ため、自社ワーカー一覧を使う
        _ = jobId
        return try await request(endpoint: "/employer/workers")
    }
}

struct JobWorker: Codable, Identifiable {
    let id: String
    let name: String
    let profileImageUrl: String?
}

// MARK: - CSV Export

extension APIClient {
    func requestCSVExport(type: String, dateRange: String) async throws -> CSVExportResponse {
        return try await request(
            endpoint: "/employer/export/csv",
            method: "POST",
            body: ["type": type, "date_range": dateRange]
        )
    }

    /// 事業者向け詳細分析（プレミアム・実データ集計）
    func getEmployerDetailedAnalytics() async throws -> EmployerDetailedAnalytics {
        return try await request(endpoint: "/employer/analytics/detailed")
    }

    /// 領収書/請求書PDFをダウンロード（生バイト）
    func downloadReceiptPDF(refId: String) async throws -> Data {
        let baseURL = StripeConfig.apiBaseURL
        guard let url = URL(string: "\(baseURL)/employer/receipts/\(refId)/pdf") else {
            throw APIError.invalidURL
        }
        var urlRequest = URLRequest(url: url)
        if let token = KeychainHelper.load(key: "auth_token") {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw APIError.serverError("PDFのダウンロードに失敗しました")
        }
        return data
    }
}

// MARK: - Saved Searches

extension APIClient {
    func getSavedSearches() async throws -> [SavedSearch] {
        return try await request(endpoint: "/saved-searches")
    }

    func deleteSavedSearch(searchId: String) async throws -> SimpleResponse {
        return try await request(endpoint: "/saved-searches/\(searchId)", method: "DELETE")
    }
}

// MARK: - Job Alerts

extension APIClient {
    func getJobAlerts() async throws -> JobAlertSettings {
        return try await request(endpoint: "/job-alerts")
    }

    func saveJobAlerts(_ settings: JobAlertSettings) async throws -> SimpleResponse {
        return try await request(
            endpoint: "/job-alerts",
            method: "PUT",
            body: [
                "enabled": settings.enabled,
                "keywords": settings.keywords,
                "min_hourly_wage": settings.minHourlyWage as Any,
                "preferred_areas": settings.preferredAreas,
                "preferred_categories": settings.preferredCategories
            ]
        )
    }
}

struct JobAlertSettings: Codable {
    var enabled: Bool
    var keywords: [String]
    var minHourlyWage: Int?
    var preferredAreas: [String]
    var preferredCategories: [String]
}

// MARK: - Employer Reviews

extension APIClient {
    func getEmployerReviews() async throws -> [Review] {
        return try await request(endpoint: "/reviews/my")
    }
}

