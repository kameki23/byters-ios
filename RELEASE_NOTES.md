# Byters 本番リリース準備状況

最終更新: 2026-04-25 (build 6 アップロード)

## ✅ 完了した作業（このリポジトリ・iOS）

### 1. 管理者ログインの修正
- [APIClient.swift:380](Byters/Services/APIClient.swift#L380) — `/admin/login` → `/admin/auth/login`、`email` → `admin_id`
- [AuthView.swift:118-231](Byters/Views/Auth/AuthView.swift#L118) — UIラベルを「管理者ID（メールアドレス）」に
- 実トークン取得を確認（`work@turtlefit.jp` / 200 OK）

### 2. バックエンドとのAPIエンドポイント整合化（17件）
| 機能 | iOS旧パス | iOS新パス |
|---|---|---|
| パスワードリセット | `/auth/password-reset` | `/auth/reset-password` |
| 電話OTP送信 | `/auth/phone/send-otp` | `/sms/send-verification` |
| 電話OTP検証 | `/auth/phone/verify` | `/sms/verify-code`（field: `verification_code`）|
| プロフィール画像 | `/auth/profile/image` (base64) | `/media/upload` (multipart) |
| 本人確認提出 | `/identity/submit` | `/identity-verification` (multipart) |
| 本人確認ステータス | `/identity/status` | `/identity-verification/status` |
| 事業者お気に入り | `/favorites/employers/<id>` | `/employer-favorites/<id>` (toggle) |
| 事業者公開プロフィール | `/employers/<id>/profile` | `/employer-profiles/<id>` |
| 求人承認 | POST `/admin/jobs/<id>/approve` | PUT `/admin/jobs/<id>/status?status=approved` |
| 求人停止 | POST `/admin/jobs/<id>/suspend` | PUT `/admin/jobs/<id>/status?status=suspended` |
| 求人フラグ | POST `/admin/jobs/<id>/flag` | PUT `/admin/jobs/<id>/status?status=flagged` |
| ユーザーBAN | POST `/admin/users/<id>/ban` | PUT `/admin/users/<id>/status?status=banned` |
| ユーザーBAN解除 | POST `/admin/users/<id>/unban` | PUT `/admin/users/<id>/status?status=active` |
| ユーザー削除 | DELETE `/admin/users/<id>` | PUT `/admin/users/<id>/status?status=deleted` (DELETEなし) |
| 通報詳細・更新 | `/admin/disputes/<id>` | `/admin/reports/<id>` |
| 通報エスカレート | POST `/admin/disputes/<id>/escalate` | PUT `/admin/reports/<id>/status?status=escalated` |
| 設定取得 | `/settings` | `/settings/platform-fee` |
| 事業者レビュー一覧 | `/employer/reviews` | `/reviews/my` |
| 旧 attendance check-in (デッドコード)| `/attendance/<id>/check-in` | (未使用なので未対応) |

すべて `query string + JSON body` 両対応で、バックエンドの厳密なpydanticバリデーションに合わせて実装。

### 3. multipart/form-data ヘルパー追加
- [APIClient.swift](Byters/Services/APIClient.swift) に `requestMultipart<T>` を新設。プロフィール画像と本人確認書類アップロードで使用。

### 4. ダミーデータクリーンアップ（バックエンド実DB）
- ✅ 求人 22件 → **0件**（DELETE で物理削除）
- ✅ バナー 1件 → **0件**（DELETE）
- ⚠️ ユーザー 43件 → `status=deleted` でソフトデリート（バックエンドにDELETEがないため）
  - ダッシュボードの total_users カウントは集計仕様に依存（要バックエンド側でフィルタ実装）
- ✅ 残ユーザー: 運営2 + 実ユーザー 1 (`diet23@icloud.com` / 亀田直樹さん)

### 5. ビルド番号上げ
- `CURRENT_PROJECT_VERSION` 5 → **6**
- アーカイブ・アップロード成功

### 6. Print文の本番抑制
- 77個全ての `print()` が既に `#if DEBUG` で囲まれていることを確認（追加修正不要）

---

## ⚠️ バックエンド側で必要な追加作業（このリポジトリでは対応不可・指示書）

`byters2` バックエンドリポジトリ（FastAPI）で以下の修正が必須です。

### 🔴 セキュリティ critical（リリース前必須）
1. **デバッグエンドポイントの本番無効化**
   - `POST /api/auth/dev-login-by-email` — 任意のメールでdevtoken発行
   - `POST /api/auth/dev-quick-setup` — 任意ユーザー作成
   - `POST /api/auth/dev-force-verify` — 検証強制成功
   - `GET /api/auth/debug/issue-token` — 任意トークン発行
   - `GET /api/auth/debug/email-config`, `/send-now`, `/sendgrid/suppressions`
   - `GET /api/dev/debug/identity-raw`
   - `POST /api/admin/create-sample-data`
   - `POST /api/admin/sample-data/initialize`
   - `POST /api/admin/reset-categories`
   - 修正方法: `if ENV != 'production'` ガードまたはルーター丸ごとマウント解除

2. **Railway 側 (`byters2-production.up.railway.app`) 認証挙動の修正**
   - `POST /api/auth/login` がdevtoken（`devtoken:email:type` 形式）を返す動作を停止し、本物のJWTのみ発行する

### 🟡 機能追加（リリース後でも段階対応可）
3. **iOS APNs対応**
   - 新規エンドポイント: `POST /api/auth/device-token` body `{token: string, platform: "ios"}` を実装
   - 現状 `/push/subscribe` はWeb Push専用

4. **DELETE系の追加**
   - `DELETE /api/admin/users/{user_id}` — 物理削除（`/status` でソフトのみ）
   - `DELETE /api/admin/banners/{banner_id}` ← 既に存在 ✅

5. **管理者ユーザー一覧フィルタ修正**
   - `GET /api/admin/users?user_type=job_seeker` および `?user_type=employer` で絞り込みが効いていない（全件返却）
   - `?status=active` フィルタも効いていない（`status=deleted` のユーザーも返ってくる）
   - `analytics/overview` で `total_users` などが `status='deleted'` を除外していない

6. **`/admin/categories` 認可エラー**
   - 管理者トークンを付けても 401。他のadminエンドポイントは200。RBAC設定漏れ

7. **iOS が呼ぶが未実装の機能**
   - `GET /api/admin/export/jobs?format=csv` — 求人CSV出力
   - `GET /api/admin/export/users?format=csv` — ユーザーCSV出力
   - `POST /api/attendance/<id>/break/start` — 休憩開始打刻
   - `POST /api/attendance/<id>/break/end` — 休憩終了打刻

### 🟢 OpenAPI / 検証
8. **OpenAPI 仕様の同期**
   - 多くの `/admin/*/status` 系エンドポイントで OpenAPI が「query 必須」を宣言しているが、実際は body も必須（pydanticの `Body(...)` 使用）。OpenAPI定義に body schema を追加するとフロント側の型生成も楽になる

---

## ⚠️ Web管理画面リポジトリで必要な作業

### 1. APIベースURLを Fly.io に切り替え
- 現状: `byters2-production.up.railway.app/api`（古いコードバージョン・411エンドポイント）
- 切替先: `byters-api.fly.dev/api`（最新・476エンドポイント）
- ビルド時環境変数 `REACT_APP_API_BASE` の更新 → 再ビルド・再デプロイ

### 2. 管理画面サイドバーの全機能の動作確認
- ダッシュボード / ユーザー管理 / 求人管理 / KYC審査 / 出金承認 / 通報 / バナー / カテゴリ / 設定 / お知らせ送信
- iOSと**同じ DBを共有しているため、データ整合性は保証されている**（検証済み）

---

## 🔵 インフラ・運用面（ユーザー側でしか対応できない）

| 項目 | 状況 |
|---|---|
| Fly.io 本番DBバックアップ | 要確認 |
| 監視・アラート（Sentry等）| 未設定 |
| SendGrid 本番API key | 要確認 |
| Stripe Live key | ✅ 設定済み（`pk_live_...`） |
| TLS / CORS | Fly.io / Railway デフォルトで設定済 |

---

## 🟣 法務・コンプライアンス

- [ ] 利用規約 (`https://byters.jp/terms`) — 内容最終確認
- [ ] プライバシーポリシー (`https://byters.jp/privacy`) — 内容最終確認
- [ ] 特商法表記
- [ ] **資金決済法**: Stripe Connect 経由の即日給与支払いは登録要件確認
- [ ] **労働者派遣法 / 職業安定法**: タイミーと同じ「業務委託マッチング」モデルなら派遣ではないが、契約形態の表現を揃える
- [ ] 個人情報保護法（KYCで身分証画像を保管するため要対応）

---

## 🟠 App Store Connect 側

- [ ] アプリ説明文・スクリーンショット最新化
- [ ] プライバシー入力（PrivacyInfo.xcprivacy 既存）
- [ ] 年齢区分（17+ 推奨：金銭授受あり）
- [ ] 審査用テストアカウント記載（求職者・事業者・管理者の3つ）
- [ ] Build 6 のテスト → リリースに昇格

---

## 🎯 タイミー同等機能の実装状況

| タイミー機能 | Byters 実装 | 状況 |
|---|---|---|
| 求人検索（地域・カテゴリ・距離） | ✅ JobSearchView.swift | 完成 |
| 即日応募・承認 | ✅ | 完成 |
| QR打刻 | ✅ checkInWithQR / checkOutWithQR | 完成 |
| GPS打刻 | ✅ GeofenceManager | 完成 |
| 即日給与（Stripe）| ✅ instant payment | 完成 |
| チャット | ✅ WebSocketManager | 完成 |
| 相互レビュー | ✅ ReviewView | 完成 |
| 本人確認（KYC）| ✅ identity-verification | iOS修正済 |
| 出金（銀行口座）| ✅ wallet/withdrawal-requests | 完成 |
| お気に入り（求人・事業者）| ✅ favorites + employer-favorites | iOS修正済 |
| 通知 | ⚠️ APNs登録のみ未実装（バックエンド側）| 機能はあるが届かない |
| 給与明細PDF | ✅ work-certificates/{id}/pdf | 完成 |
| バックレ防止ペナルティ | ⚠️ `/admin/penalties` は存在 / フロー要確認 | 個別判断 |
| 休憩打刻 | ❌ break/start, break/end 未実装 | バックエンド追加 |
| 給与CSVエクスポート | ❌ /admin/export/* 未実装 | バックエンド追加 |

---

## 📦 次にやるべき順序

1. **本日中**: 管理者でWeb管理画面（byters.jp/admin）にログインし、サイドバー全機能を一通りクリックして動作確認
2. **今週中**: バックエンド `byters2` リポジトリで上記🔴の本番セキュリティ修正
3. **今週中**: Web管理画面のAPI URLをFly.ioに切り替え＋再デプロイ
4. **来週**: TestFlightで管理者・求職者・事業者の3アカウントを使い、求人投稿→応募→打刻→出金の完全フローを実機確認
5. **その後**: App Store審査提出

## Xcode 27 ビルド手順（2026-12-04〜）
App Store は 2027年4月から iOS 27 SDK（Xcode 27）のビルドだけ受け付ける。この Mac（Intel）は Xcode 27 不可のため:
1. Info.plist の CFBundleVersion と pbxproj の CURRENT_PROJECT_VERSION を上げてコミット
2. `EAS_BUILD_SKIP_LOCKFILE_CHECK=1 npx -y eas-cli@27.11.0 build -p ios --profile xcode27 --non-interactive --no-wait`
   （Expo のクラウド・Xcode 27.2 で署名なしアーカイブを作る。証明書や API キーは Expo に預けない）
3. `zsh scripts/xcode27_sign_upload.sh <EASのビルドID> upload`（この Mac で署名→アップロード）
