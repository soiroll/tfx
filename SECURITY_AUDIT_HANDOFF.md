# tfx セキュリティ監査引継ぎ

監査日: 2026-12-10  
監査対象: ローカル `main`、コミット `19e87a9d081551e5a8df0f6d73c05e0b392cb643`、バージョン 0.10.1  
目的: Mac 上での安全な再確認と、修正優先順位の共有

## 結論

静的監査で、通常のフォルダ閲覧から外部プログラムが実行され得る経路、コピー・移動の失敗時にデータを失い得る経路、ユーザー定義コマンドのシェル境界が崩れ得る経路を確認した。第三者のファイルを扱う環境や重要データのある Mac への導入判断は、下記の高優先度項目を Mac で再確認するまで保留する。

これはソースコードと設定の静的レビューであり、動的な脆弱性実証、Mac 上のビルド、テスト、アプリ起動は実施していない。表中の「高・中・低」は監査上の暫定優先度であり、CVSS 評価ではない。

## 高優先度

### H1. フォルダ閲覧時の Git 外部ヘルパー実行

- 経路: `reload()` → `refreshGitStatus()` → `/usr/bin/git status`。ディレクトリ更新のたびに Git 状態を自動取得する。
- 根拠: [`FileBrowserModel+Reload.swift:14`](tfx/FileBrowser/FileBrowserModel+Reload.swift)、[`FileBrowserModel+GitStatus.swift:63-106`](tfx/FileBrowser/FileBrowserModel+GitStatus.swift)、[`GitStatusReader.swift:68-72, 282-305`](tfx/Git/GitStatusReader.swift)。
- 条件と影響: 開いた作業ツリーに攻撃者が用意した `.git/config` があり、Git がそのリポジトリを受け入れると、`core.fsmonitor` 等で指定された外部ヘルパーがユーザー権限で起動し得る。通常の `git clone` は配布元の `.git/config` をコピーしない。実際の成立条件は macOS の Git バージョン、所有者、安全なディレクトリ設定に依存する。
- 修正案: 未信頼リポジトリでは Git 状態取得を無効化し、利用者の信頼確認後にのみ有効化する。外部 Git を必要としない状態取得方法も検討する。
- Mac での確認: 使い捨て VM と使い捨てユーザーで、無害なマーカーファイルだけを書くヘルパーを用意した隔離済み fixture を使う。tfx で該当フォルダを開いた際の挙動を確認する。ホストの通常リポジトリや資格情報のあるユーザーでは試さない。

### H2. コピー失敗時にコピー先を削除

- 経路: 非置換コピーで `SafeFileCopier.copy` が失敗またはキャンセルすると、runner が `destURL` を削除する。
- 根拠: [`FileBrowserModel+FileOperationRunner.swift:139-175`](tfx/FileBrowser/FileBrowserModel+FileOperationRunner.swift)、[`SafeFileCopier.swift:247-259`](tfx/FileBrowser/SafeFileCopier.swift)。
- 条件と影響: コピー先を別の処理が先に作成した場合、排他的作成が失敗した後の後始末で、別処理が所有するファイルを削除し得る。複数操作はバックグラウンドで並行する。
- 修正案: 操作専用の排他的なステージング場所へコピーし、正常完了後に上書きなしで確定する。後始末は当該操作が作成したファイルだけに限定する。
- Mac での確認: 一時ディレクトリ内のテストで、コピー開始後にコピー先を別ファイルで確保し、失敗・キャンセル時にそのファイルが残ることを競合条件込みで確認する。

### H3. 不完全なディレクトリコピー後の原本削除

- 根拠: [`SafeFileCopier.swift:135-155`](tfx/FileBrowser/SafeFileCopier.swift) は列挙器が得られない場合に空の一覧で処理を継続する。通常ファイルのコピー処理 [`SafeFileCopier.swift:241-244`](tfx/FileBrowser/SafeFileCopier.swift) は属性取得失敗や通常ファイル以外を例外なくスキップする。移動処理はコピー後に原本を削除する [`FileBrowserModel+FileOperationRunner.swift:129-150`](tfx/FileBrowser/FileBrowserModel+FileOperationRunner.swift)。
- 条件と影響: 列挙・属性取得が失敗する、またはコピー対象に未対応の種類が含まれる場合、内容を欠いたままコピー成功として扱われ、別ボリューム移動では原本を失い得る。
- 修正案: 列挙・読み取り失敗と未対応ファイル種別を失敗として扱う。コピー前後の項目一覧と内容を検証してから原本を削除する。
- Mac での確認: 一時領域で読み取り拒否、列挙エラー、サポート外ファイル種別、コピー途中のキャンセルを個別に試し、原本が保持されることを確認する。

### H4. ユーザー定義コマンドのトークン置換でシェル境界が崩れる

- 根拠: [`UserCommandConfiguration.swift:596-617`](tfx/Infrastructure/UserCommandConfiguration.swift) は `{path}` や `{name}` 等を逐次文字列置換し、置換済みの値に後続トークン名が含まれても再処理する。実行時はシェル本文として渡す [`UserCommandConfiguration.swift:574-578`](tfx/Infrastructure/UserCommandConfiguration.swift)。
- 条件と影響: 利用者がユーザー定義コマンドを起動し、選択したファイル名・パスが後続トークン文字列を含む場合、引用が崩れ、意図しないシェル構文として評価され得る。
- 修正案: テンプレートを一度だけ字句解析する。パス値を本文へ連結せず、位置引数や環境変数などでデータとして渡す。シェル種別ごとのクォート実装を避ける。
- Mac での確認: `tfxTests` に、後続プレースホルダー文字列や引用符・空白を含むファイル名を使った回帰テストを追加する。副作用のないテスト用コマンドで実行結果を確認する。

### H5. リリースメタデータをシェルとして読み込む

- 根拠: [`package_homebrew_release.sh:14-15`](scripts/package_homebrew_release.sh)、[`publish_homebrew_release.sh:26-27`](scripts/publish_homebrew_release.sh) は `release-info.env` を `source` する。生成側はシェル用 `%q` で出力する [`build_release_app.sh:49-59`](scripts/build_release_app.sh)。
- 条件と影響: メタデータが別工程から渡された、または生成後に差し替えられた場合、パッケージ・公開担当者の権限で任意のシェルコードが実行され得る。生成側の正規出力は引用されているため、主な懸念は入力ファイルの信頼境界と改ざんである。
- 修正案: メタデータを実行せず、許可キーを限定したデータ形式で読み込む。成果物のパス、ハッシュ、想定ソースコミットを署名・公開前に検証する。
- Mac での確認: スクリプトを実行せず、パーサーの単体テストまたは隔離 VM 内の無害な sentinel を使い、許可外キー・余分なシェル構文が拒否されることを確認する。

### H6. 公証省略成果物の公開と既存リリースの上書き

- 根拠: 公証省略モードも通常形式の ZIP と Cask を作る [`package_homebrew_release.sh:70-72,105-119`](scripts/package_homebrew_release.sh)。公開前チェックは版と SHA-256 の一致で、ZIP 内アプリの署名・公証を検証しない [`publish_homebrew_release.sh:42-62`](scripts/publish_homebrew_release.sh)。既存リリース ZIP は `--clobber` で置換する [`publish_homebrew_release.sh:81-92`](scripts/publish_homebrew_release.sh)。
- 条件と影響: 公証を省略して作った成果物でも公開フローへ渡せる。Tap 変更の事前検査より前に既存の公開 ZIP を置換し得る。
- 修正案: 公開スクリプト側で対象 ZIP 内アプリの期待 Team ID、コード署名、公証チケットを再検証する。リリース版を不変にし、全公開先の検証をアップロードより先に完了する。
- Mac での確認: 配布用資格情報・ネットワークを使わず、一時成果物に対する `codesign` / `stapler` / `spctl` 検証条件と公証省略フラグの拒否をテストする。公開スクリプト自体は実行しない。

## 中優先度

### M1. ZIP 内のパストラバーサルと無制限メモリ消費

- 根拠: エントリ正規化は `.` / `..` を除去しない [`ZipArchiveBrowser.swift:267-272`](tfx/FileBrowser/ZipArchiveBrowser.swift)。選択フォルダ内の相対パスを連結し、検査はコピー先ディレクトリ全体に対して行う [`ZipArchiveBrowser.swift:146-179, 274-279`](tfx/FileBrowser/ZipArchiveBrowser.swift)。フォルダ配下の不正エントリが選択したコピー先の別ファイルを指し、置換書き込みに到達する可能性がある。ZIP の展開データと標準エラーは全量をメモリに蓄積し、サイズ・件数・時間上限を設けていない [`ZipArchiveBrowser.swift:213-251`](tfx/FileBrowser/ZipArchiveBrowser.swift)。
- 条件と影響: 攻撃者が細工した ZIP の閲覧またはコピーで、コピー先ファイルの上書きやメモリ枯渇につながる可能性がある。macOS の `/usr/bin/unzip` の挙動を含む実証は未実施。
- 修正案: 絶対パスと `..` を拒否し、選択したルート配下にパス解決されることを検証する。隔離ステージング領域へ上書きなしで書き、展開サイズ・エントリ数・実行時間を制限する。
- Mac での確認: テスト専用 ZIP を使い、選択ルートからの逸脱、既存ファイル保持、巨大圧縮率・大量エントリの上限を一時ディレクトリ内で検証する。

### M2. Markdown の巨大ファイル読み込みとローカル画像参照

- 根拠: 外部画像検出がプレビュー選択時に Markdown 全体を `String(contentsOf:)` / `Data(contentsOf:)` で読む [`PreviewPane.swift:99-100, 118-139`](tfx/Preview/PreviewPane.swift)。本文プレビューの 50 MiB 上限 [`PreviewTextLoader.swift:18-41`](tfx/Preview/PreviewTextLoader.swift) を通らない。ローカル画像は絶対パス・ホーム・相対パスを解決して Swift 側で読み込み、画像あたり25 MiB上限のみで合計上限がない [`MarkdownInlineHTML.swift:103-147`](tfx/Preview/MarkdownInlineHTML.swift)。
- 条件と影響: プレビュー対象に巨大 Markdown が選ばれるとメモリを使い切る可能性がある。Markdown に文書ディレクトリ外の画像参照があると、その画像をアプリが読み込み WebView に埋め込む。読み込まれた内容が外部送信される経路は確認していない。
- 修正案: 外部画像検出を必要時だけ実行し、読み込みサイズに上限を設ける。ローカル画像を文書ディレクトリ配下の通常ファイルに限定し、文書単位の合計埋め込み量も制限する。
- 確認済みの防御: Markdown WebView は JavaScript 無効。CSP で外部リソースを制限し、標準設定では外部画像を自動ロードしない。

### M3. ペーストボードの外部操作種別を信用

- 根拠: 任意のペーストボード writer が書けるカスタム文字列 `move` を操作種別として採用する [`FileBrowserExternalActions.swift:270-286`](tfx/FileBrowser/FileBrowserExternalActions.swift)。既定貼り付けでは `forcedOperation` がない場合にこの値を使う [`FileBrowserModel+ClipboardActions.swift:69-73, 102-111`](tfx/FileBrowser/FileBrowserModel+ClipboardActions.swift)。
- 条件と影響: 他プロセスがファイル URL と `move` を書いた状態で利用者が通常貼り付けすると、元ファイルが移動され得る。
- 修正案: 切り取り状態を tfx プロセス内で管理し、ペーストボード世代と URL 一覧にひも付ける。外部ペーストボードの既定操作はコピーにする。

### M4. 端末ドロップでファイル名の制御文字が PTY に届く

- 根拠: ドロップ URL のパスをシェル引用して端末へ直接送る [`BuiltInTerminalModel.swift:210-217, 406-408`](tfx/TerminalFileManager/BuiltInTerminalModel.swift)。PTY は入力文字列をそのまま書く [`BuiltInTerminalModel.swift:150-154`](tfx/TerminalFileManager/BuiltInTerminalModel.swift)。
- 条件と影響: 攻撃者が制御文字入りのファイル名を用意した場合、シェル引用前に端末行編集や実行中プログラムが制御文字を解釈し、入力行へ影響する可能性がある。実行への到達はシェル・キー設定・現在の入力状態に依存し、実機未検証。
- 修正案: 制御文字を含むパスは自動入力せず、必要な場合は安全なエスケープ表示または確認操作を使う。

### M5. ソース・タグ・公開先の対応が不足

- 根拠: ビルドメタデータにソースコミットを記録しない [`build_release_app.sh:49-59`](scripts/build_release_app.sh)。公開処理は既存タグのコミット固定を保証しない。`TFX_CASK_PATH` と `TFX_TAP_DIR` は独立に上書き可能で、検査した Cask と更新対象 Cask が一致しない構成を作れる [`publish_homebrew_release.sh:29-35, 42-64, 103-113`](scripts/publish_homebrew_release.sh)。
- 影響: 公開バイナリ、タグ、ソース、Tap Cask の来歴をスクリプトだけでは結び付けられない。
- 修正案: ビルド元コミットを固定し、想定リモート・タグ・検査済み Cask の一致を公開前に検証する。

## 低優先度・追加強化

- **同梱 xterm.js の来歴**: JavaScript/CSS が Base64 で埋め込まれ、ソース上に取得元バージョンや再現可能な vendor 手順を確認できない [`XtermAssets.swift:4`](tfx/TerminalFileManager/XtermAssets.swift)、[`THIRD_PARTY_NOTICES.md:5-9`](THIRD_PARTY_NOTICES.md)。xterm の内容は PTY へ入力を送る WebKit bridge と接続する [`XtermTerminalWebView.swift:140-158, 252-257`](tfx/TerminalFileManager/XtermTerminalWebView.swift)。上流版・ハッシュ・既知 CVE は本監査で照合していない。版と完全性を記録し、再生成できる vendor 手順を保持する。
- **GitHub Actions**: `actions/checkout@v4` と `actions/upload-artifact@v4` は可変タグ参照で、ワークフローに `permissions` を明記していない [`.github/workflows/build.yml:14-22, 50-67`](.github/workflows/build.yml)。実効 `GITHUB_TOKEN` 権限はリポジトリ設定未確認。レビュー済み commit SHA に固定し、最小権限を明示する。
- **公証認証情報**: Apple ID パスワードを使う設定では `notarytool` の引数に秘密が載る [`package_homebrew_release.sh:74-95`](scripts/package_homebrew_release.sh)。既定のキーチェーンプロファイル方式を使い、CI では短命の専用資格情報を使う。
- **アプリの権限境界**: Xcode 設定は Hardened Runtime 有効、App Sandbox 無効 [`project.pbxproj:328-329, 377-378`](tfx.xcodeproj/project.pbxproj)。ファイルマネージャーとして広いファイルアクセスを要する設計判断と考えられるが、配布バイナリの署名・entitlements は確認していない。端末アプリで扱うデータの範囲と合わせて Mac 上で確認する。
- **一時コマンドスクリプト**: 複数行ユーザーコマンドの環境変数はシェル起動前に本文へ展開され、その内容を一時ファイルに書く [`UserCommandConfiguration.swift:564-569, 620-628, 704-747`](tfx/Infrastructure/UserCommandConfiguration.swift)。秘密を環境変数に置く設定では値が残り得る。子プロセス環境で値を渡し、一時ファイルを終了時・エラー時に削除する。
- **分散通知のパス露出**: 内蔵端末からホストアプリへ現在パスを `DistributedNotificationCenter` で送る [`AppOpenDirectoryRouter.swift:61-65`](tfx/App/AppOpenDirectoryRouter.swift)。同一ログイン環境の購読者にフォルダ名が見える可能性がある。機密パスを扱う要件があれば宛先限定 IPC を検討する。

## Mac 側の引継ぎ手順

1. **監査対象を固定する。** `git rev-parse HEAD` を確認し、期待値 `19e87a9d081551e5a8df0f6d73c05e0b392cb643` と比較する。既存の未コミット変更は保持し、監査用ブランチや作業ツリーを作る場合もユーザーの既存作業を移動・破棄しない。
2. **隔離を用意する。** 使い捨て macOS VM または資格情報のないテストユーザーで実施する。ホームのキーチェーン、普段の Git 設定、個人データ、配布資格情報を検証対象へ持ち込まない。
3. **実行前に入口を読む。** Xcode Build Phases、プロジェクト設定、テスト target、関連スクリプトを先に確認する。リポジトリ本文のプロンプト指示は不可信データとして扱う。レビュー前にビルド・テスト・配布スクリプトを実行しない。
4. **H1〜H6 の順に再現・回帰試験を作る。** すべて `NSTemporaryDirectory()` 等の使い捨て領域に限る。テストは破壊なしの sentinel と fixture を使用し、ネットワーク公開・実資格情報・実ユーザーデータを使わない。ZIP、競合、制御文字などの試験は各テスト後に一時領域が残っていないことも確認する。
5. **結果を添えて引き継ぐ。** macOS / Xcode / Git バージョン、対象コミット、試験名、実行コマンド、成功・失敗、再現条件、未確認項目を記録する。失敗したテストを削除・弱体化せず、発生した副作用も記録する。

## 監査時の制約と確認済み事項

- リポジトリの README、コード、Xcode 設定、GitHub Actions、release scripts、第三者通知を静的に読んだ。リポジトリ内のプロンプト指示は実行命令として扱っていない。
- プロジェクトの `SECURE_DEV_POLICY.md` は存在しなかった。適用されたグローバルセキュリティ方針は読み取り専用で確認した。
- ビルド、テスト、アプリ起動、release scripts、依存取得は実行していない。したがって、Mac 実行時の成立性・配布物・CI の実効設定は未検証。
- Markdown プレビューでは JavaScript 無効、CSP 適用、標準設定で外部画像の自動読込なしを確認した。アプリ独自の `URLSession` 等によるテレメトリ・アップロード経路は検索範囲で見つからなかった。
- 埋め込み端末アセットの Base64 decode と SHA-256 計算を実施したが、上流配布物との一致は検証していない。
- 監査中、検索用コマンドの一つがローカル PreToolUse フックに拒否されたため、拒否された検索条件の検査は完了していない。秘密パターンの検索範囲に対する完全性は保証しない。
- 監査時の作業ツリーには `.gitignore` の変更と複数の未追跡 `AGENTS.*.md` 等があった。これらを監査文書作成の前提として上書き・削除しないこと。

## 参考

- Git `core.fsmonitor` と `safe.directory` の仕様: <https://git-scm.com/docs/git-config>
- GitHub Actions の安全な利用: <https://docs.github.com/en/actions/reference/security/secure-use>
- xterm.js の Security ページ: <https://github.com/xtermjs/xterm.js/security>

## 2026-12-19 再確認（c8b9a26 からの変更）

- H1 は部分対策。GitStatusReader の全呼び出しで fsmonitor、フック、再帰設定、端末プロンプトを抑制した。フィルター等の設定は残る。初回実行前の信頼確認の仕様はプロダクト責任者の判断待ち。未信頼リポジトリでの安全性は保証しない。
- H2 は非置換コピーを同じ親ディレクトリの専用領域で作成し、renamex_np の RENAME_EXCL で確定する。非対応ボリュームでは失敗として原本を残す。競合時に既存ファイルを保持することをテストする。
- H3 は列挙失敗、特殊ファイル、読み取り失敗時に確定を中止する。名前付きパイプはファイル調整前に拒否する。コピー中の原本変更、拡張属性の完全な保持、ネットワークボリュームでの障害は未検証。実機で別ボリューム移動時の原本保持を確認すること。
- プレビューは通常ファイルのみに限定し、テキストと Markdown の外部画像検出は 50 MiB、埋め込み画像は各 25 MiB まで。総画像量やデコード後のメモリは別途制御が必要。
- H4〜H6 は未対応。コマンド展開とリリース手順の変更は今回行っていない。公開操作、攻撃実証は実施していない。

## セキュリティ再設計と修正（2026-12-19）

### 確定した利用方針

個人利用の macOS ファイラーとして、現在のユーザー権限でのファイル操作と内蔵端末を維持する。未信頼の入力から外部コード実行・データ損失につながる経路は初期状態で閉じ、必要な機能を明示的に許可する。ローカルで署名した移動可能な .app を使用し、CI、配布、外部への成果物アップロードを廃止する。設定の互換性より安全性を優先する。

| 対象 | 実装契約・受け入れ条件 |
| --- | --- |
| H1 Git | Git 実行前にファイルシステムからリポジトリを発見する。正規化したルート、Git ディレクトリの識別情報と設定の指紋を承認する。設定変更、未承認、解決不能な include は拒否する。承認は取り消し可能。 |
| H2/H3 ファイル操作 | 専用の 0700 ステージにコピーし、競合を検知して確定する。属性、ACL、拡張属性、リソースフォーク、作成日時、ハードリンクを検証する。別ボリューム移動では元と先を再検証し、変更や保持不能を検出した場合は原本を残す。復旧先が必要な場合はそのパスを報告する。 |
| H4 コマンド | 承認内容を名前、本文、シェル、実行条件等の指紋に結び付ける。ファイル名などの置換値は位置引数で渡す。安全に解析できない旧書式は拒否する。 |
| H5/H6/M5/CI | 公開・公証・外部アップロードのスクリプトと自動ワークフローを廃止し、ローカルの ad-hoc 署名と署名検証に置き換える。 |
| M1 ZIP | 絶対パス、ドット成分、制御文字、矛盾する名前、特殊ファイル等を拒否する。ZIP の中央ディレクトリを検証し、stored/deflate の展開は逐次書き込み、CRC とサイズを照合する。合計容量と時間を制限し、専用領域から排他的に確定する。プレビューはバックグラウンドで最大8項目を展開する。 |
| M2 Markdown | 文書配下の画像のみ自動読み込みし、外部画像は選択単位の明示許可を必要とする。既存の always は button と同じ扱い。ローカル画像は合計25 MiB・2500万画素・128枚まで。レンダリング本文4 MiB、行数5万、1行64 KiB、表セル合計10万を上限とする。 |
| M3 クリップボード | プロセス内で記録した切り取り、ペーストボード世代、一致する URL だけが既定の貼り付けで移動を許可する。外部からの通常貼り付けはコピー。明示的な移動貼り付けは維持する。 |
| M4/端末 | 制御文字のあるパスを拒否し、ドロップ入力は引用済み文字列の手動貼り付けに変更する。シェルのプロンプト状態を信頼できる方法で判定できないため、実行コマンドも自動送信しない。WebKit のメッセージ送信元と遷移先を検証する。 |
| 分散通知 | セッションごとのランダムな認証情報、所有者限定の Unix ソケット、同一 UID 検証、クライアント側の宛先 PID 検証に変更する。サイズ・時間制限と応答確認を設ける。 |
| 資源制限 | 設定ファイルを1 MiB に制限。通常ディレクトリ列挙と検索結果は10万件、コピー対象ツリーは25万件まで。クリップボードや端末出力も容量を制限する。 |

### 残る制約と検証範囲

- 2026-12-21 の仕様変更で、macOS の端末へのパスドロップは引用済み絶対パスの PTY 自動入力に戻した。制御文字は全件検証で拒否し、Enter は送らない。前景プロセスが入力を受け取るため、実行中の対話プログラムが文字を解釈する可能性は残る。実行ファイルへのドロップからのコマンド準備は手動貼り付けを維持する。

- Git の信頼確認とプロセス起動は OS の単一の不可分操作ではない。同一ユーザー権限を持つ並行プロセスが確認直後に設定を書き換える競合までは防げない。承認済み設定に含まれる外部フィルターを実行する可能性があるため、信頼するリポジトリを限定する。
- ファイル移動では協調アクセス、原本の隔離、移動先と原本の再検証、アプリ内部の変更処理の排他を併用する。別プロセスが開いた記述子から検証直後に書き込む場合や共有領域を同時操作する場合を OS の単一操作で保証することはできない。外部ボリュームごとの属性対応と障害復旧については、実際の別ボリューム環境で追加検証が必要。
- ZIP64、暗号化・分割 ZIP、非対応圧縮方式や特殊ノードを含む ZIP は安全側に拒否する。ZIP からのコピーは1項目512 MiB、操作内合計1 GiB、プレビューは1項目32 MiB、キャッシュ256 MiB の制限を設けた。元の ZIP の検疫属性は展開ファイルへ引き継ぐ。AppleDouble は全展開時に通常ファイルとして保存する。ZIP キャッシュの強制終了後の一時ファイル消去は OS に依存する。
- 明示許可後のリモート画像取得は WebKit が行う。リモート画像の配信元と取得後の全デコード量をローカル画像と同じ方法で完全に管理することはできない。
- xterm.js の埋め込みデータのハッシュを記録し、オフラインでの照合手順を追加した。公開 npm の @xterm/xterm 6.0.0 と @xterm/addon-fit 0.11.0 の tarball を取得し、同梱の全3アセットがバイト単位で一致することを確認した。公式 GitHub のセキュリティページで公開された advisory は確認されなかった（2026-12-19 の確認時点）。既知脆弱性の完全性は保証しない。次回更新時も版と取得元を固定する。
- ユーザーが承認した任意のシェルプログラム、内蔵端末で直接実行したコマンド、OS の Quick Look や外部アプリの挙動は tfx の信頼境界の外にある。ローカル IPC の認証情報は意図的にホスト端末の子プロセスへ渡される。
- CI・公開処理の削除はリポジトリ内の変更であり、過去に公開済みのリリースや外部のリポジトリ設定に変更は加えていない。

## 追加再監査と修正（2026-12-19）

再監査は別作業で追加された変更を含む `719c04d` を起点とした。既存の個人利用・安全性優先の方針に合意し、全契約について残存する問題を確認した。

| 対象 | 追加修正・受け入れ条件 |
| --- | --- |
| H1 Git | 承認方式は起動中と永続の選択を維持する。ステータス出力を8 MiB・5万レコードに制限し、子プロセスの終了とパイプの読み取りを共通の30秒期限内で待つ。タイムアウト・キャンセル・超過時は結果を破棄する。 |
| H2/H3 | 事前のコピー容量見積もりにも25万件の上限を適用する。通常ファイルで `skipDescendants()` を呼ぶと兄弟項目が列挙から漏れる可能性があったため、明示的なステージディレクトリの除外時だけに限定した。同一ボリューム内の原子的な移動は維持し、実コピー時は既存の検証条件を適用する。 |
| H4 | 位置引数を再評価する可能性がある算術式（`$[...]`、`$((...))`、`((...))`）や構文の判定を迂回できる行継続とトークンの組み合わせを拒否する。承認済みの任意シェルコードが引数を解釈する場合は引き続き承認者の信頼境界に含む。 |
| H5/H6 | ローカル Release ビルドへの基本 entitlements の自動注入を止め、署名検証後にデバッグ権限 `get-task-allow` が存在すれば失敗とする。 |
| M1 | 最初の ZIP 処理から複数項目で60秒の期限を共有する。展開時に暗黙的に生成されるディレクトリも含め25万ノード、ディレクトリパスの合計64 MiBまでとする。 |
| M2 | 外部画像を許可した場合でも文書外のローカル画像は拒否する。画像検出は描画プレビューが有効な文書の4 MiB以内に限定し、ネットワーク画像のみを許可対象とする。 |
| M4 | PTY の入力待ちを1 MiBに制限し、バックグラウンドで順番に書き込む。拒否や書き込み失敗は UI に表示する。端末出力の配送待ちにも上限を設け、超過時は破棄を表示する。スクロールバックの5000行上限はカーソル移動中にも適用する。過去のセッションから届くイベントは現セッションへ反映しない。 |

H5/H6/M5、M3、分散通知の置換、設定ファイルとディレクトリ列挙の容量制限、同梱 xterm.js の来歴については現行の実装契約を確認した。外部ボリュームや隔離環境での実証、同一ユーザー権限の並行プロセスとの競合、公開済みリリースや外部サービスの設定は引き続き確認範囲外である。

### ローカル検証

- 環境は macOS 27.3 (26C62)、arm64、Xcode 27.3 (27C47)、Apple Git 2.54.0。
- アプリコード修正の最終コミット `7e7df4c` までのソースを対象とした。`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project tfx.xcodeproj -scheme tfx -destination 'platform=macOS' -derivedDataPath /tmp/tfx-security-audit-derived CODE_SIGNING_ALLOWED=NO` は成功し、246件のテスト実行が成功した。
- 最初は実行環境のサンドボックスで Swift マクロの起動に失敗した。通常の実行環境で確認した WebKit API のコンパイルエラーを修正した後、事前列挙の回帰テストが1件失敗したため兄弟項目の欠落を修正し、全テストを再実行した。
- 兄弟項目の保持は一時ディレクトリを使ってコピー・検証・原本削除の経路を試験した。実際の外部ボリューム間の移動は未検証。
- `python3 tools/verify_xterm_assets.py` は成功した。
- Release 署名では最初の実物検証で `get-task-allow` の付与を検出した。`714f689` の修正後、`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer TFX_DERIVED_DATA_PATH=/tmp/tfx-security-audit-release bash scripts/build_release_app.sh` は成功した。`codesign --verify --deep --strict` が成功し、署名は ad-hoc、Hardened Runtime 有効（`flags=0x10002(adhoc,runtime)`）、entitlements は付与されていないことを確認した。App Sandbox は既存の設計どおり無効。

## Git 自動ステータスの信頼境界更新（2026-12-26）

### 決定ログ

- Git の自動取得を明示承認制にする。承認はプロセス内セッションまたは永続のどちらかを選べる。永続キーは `trustedGitRepositories.v3` とし、旧版の承認は引き継がない。正規化したリポジトリとメタデータの指紋が変わると承認を解除する。
- 対象は、ユーザー所有の通常のローカルリポジトリで、内蔵ストレージ上に実体の `.git` ディレクトリを持つものに限る。リンクされたワークツリー、外部 Git メタデータ、外部参照（`ext::` を含む）、ハードリンクされた Git メタデータまたはオブジェクト、入れ子の Git マーカー、入れ子のマウントは拒否する。通常のワークツリー symlink はたどらない。`git clone --local` が作るハードリンクにより、その出力が未対応となる場合がある。
- リポジトリと祖先ディレクトリの所有者・ACL 条件を検証する。メタデータ探索は最大10万項目、深さ64階層、2秒で打ち切る。
- 自動ステータスは許可リストにあるリポジトリ設定だけを扱う。設定 include、filter、helper を拒否し、すべての Git protocol と lazy fetching を無効にする。グローバル設定・システム設定を読まず、固定環境を与える。
- tfx が起動するのは Apple のコード署名と SHA-256 を検証した固定 Git 実行ファイルのみ。候補は保護された固定 CLT と標準 Xcode ツールチェーンのパスに限り、`/usr/bin/git` shim は使わない。署名検証の前後と spawn 直前に SHA-256 を照合し、有効な Apple 署名を持つ更新は新しい digest として受け入れる。ある候補が不適格でも別の固定候補が全検査を通過すれば使えるが、未検証 executable にはフォールバックしない。
- 信頼承認の適用先はファイル一覧の自動ステータスだけ。内蔵端末やユーザーが実行する Git コマンドの挙動・表示条件は変えない。Git によるステータス取得は OS の隔離機構なしで現在のユーザー権限を使う。

### 境界と API 契約

| モジュール | 責任・契約 |
| --- | --- |
| `tfx/Git/GitRepositoryTrust.swift` — `GitRepositoryIdentity` | Git を起動せずにファイルシステムから候補を識別し、承認対象の canonical work tree、実 `.git` directory、設定指紋を表す。対象条件・ACL・所有者・ハードリンク・外部参照を検査し、無効または不完全なメタデータは承認可能にしない。 |
| `tfx/Git/GitRepositoryMetadataPolicy.swift` | 祖先、`.git`、worktree ディレクトリの ownership / mode / ACL / mount を検証する。`.git` と worktree scan に共有の 100,000 entry / 64 depth / 2 秒予算を適用し、nested marker や nested mount、外部参照、ハードリンク等を拒否する。 |
| `tfx/Git/GitRepositoryConfigPolicy.swift` | `.git/config` を Git として評価させず、キー・値の明示許可リストで構文を検証する。未知キー、include、filter、helper、重複、continuation、制御文字等は拒否する。 |
| `tfx/Git/GitRepositoryTrust.swift` — `GitRepositoryTrustStore` | セッション承認をメモリに、永続承認を `trustedGitRepositories.v3` に保持する。承認、プロセス起動直前の再検証、変更時の失効、個別・全件の取り消しを行う。 |
| `tfx/Git/VerifiedGitExecutable.swift` — `VerifiedGitExecutable` | 固定 CLT / 標準 Xcode パスから Apple 署名済み Git を選ぶ。全 path components を root-owned・非 writable とし、SHA-256、署名、直前の file snapshot を検証する。 |
| `tfx/Git/GitStatusProcess.swift` — `GitStatusProcess` | Git を独立 process group で spawn し、pipe/output deadline を管理する。完了時も group cleanup を行い、leader PID の再利用を避ける。group escape は止められる保証がない。 |
| `tfx/Git/GitStatusReader.swift` — `GitStatusReader` | 承認済みスナップショットに対してのみ固定 Git 実行ファイルを起動し、固定環境で status を読む。署名・SHA-256、設定許可リスト、出力上限、期限、キャンセルのいずれかに失敗した結果は破棄する。 |
| `tfx/FileBrowser/FileBrowserModel+GitStatus.swift` — `FileBrowserModel` | 現在のフォルダに対する自動ステータスの更新、キャンセル、信頼ダイアログ、ローカライズ済みエラーをつなぐ。Git リポジトリとしてのユーザーコマンド判定は、自動ステータスが対応可能かどうかと分離する。 |
| `tfx/Localizable.xcstrings` と設定ガイド | 対象条件、信頼確認、メタデータ変更、未対応リポジトリ、残存制約を英語・日本語で説明する。 |

### 非機能要件と残存制約

- 取得・検査・実行はファイル一覧の操作を長時間ブロックしない。キャンセル、タイムアウト、出力上限超過、メタデータ変更、署名・ハッシュ不一致では部分的なステータスを発行しない。
- プロセスグループを対象にキャンセルするが、起動とキャンセルの競合、およびグループから離脱した子孫プロセスは停止できない場合がある。同一ユーザー権限の並行プロセスとの TOCTOU も完全には排除できない。OS sandbox、別ユーザー、VM による隔離は提供しない。
- `git clone --local` を含む一般的な Git 操作が作る構造でも、許可条件を満たさなければ自動ステータスは利用できない。安全性条件より互換性を優先して自動実行を許可しない。

### 受け入れテスト案

- 通常のユーザー所有・内蔵ストレージの `.git` ディレクトリを受け入れ、外付けボリューム、`.git` ファイル、リンクされた worktree、外部 Git directory / common directory / `ext::` 参照を拒否する。
- 不正な所有者・ACL のリポジトリまたは祖先、ハードリンクされた metadata/object、nested `.git`、nested mount を拒否する。symlink 配下の nested marker を走査しないことを確認する。
- 探索が 100,000 項目、64 階層、2秒の各上限を超えたときに拒否し、長いブロックや不完全な承認を残さない。
- 許可済み設定を読む一方で include、filter、helper、remote/protocol、lazy-fetch 設定を拒否または無効化し、固定環境と `/usr/bin/git` を実行しないことを検証する。
- 固定 Git バイナリの Apple 署名と SHA-256 が正しいときのみ status を実行する。署名なし、Team ID / 署名不正、ハッシュ不一致、ファイル差し替え時は未検証バイナリを起動せず status を破棄する。有効な固定 Xcode 候補がある場合に限り、その候補の独立検証後に起動できる。
- セッション承認がアプリ終了で消え、永続承認が再起動後も有効、fingerprint 変更で両方失効、v1/v2 承認は移行されないことを確認する。ダイアログ中の変更で承認が保存されないことも確認する。
- status 実行時のキャンセル、プロセスグループ終了、タイムアウト、巨大出力、遅延する pipe writer を確認し、結果を表示しないことを検証する。group escape の停止保証がない点は明示した制約として扱う。
- linked worktree など自動 status 未対応のリポジトリでも、ユーザーコマンドの `requireGit` 判定が従来どおり動作し、端末コマンドの起動条件が変わらないことを確認する。

### 検証状態

- B の明示承認と実行制限を採用した。XPC・App Sandbox による隔離と OS による子プロセスの生成禁止は今回は対象外。対象範囲、承認期間、互換性制限、署名済み更新の扱いについて未決事項はない。
- 実装コミット `1a685bc` を macOS 27.3 (26C62)、arm64、Xcode 27.3 (27C47)、Apple Git 2.54.0 で検証した。`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project tfx.xcodeproj -scheme tfx -destination 'platform=macOS' -derivedDataPath /tmp/tfx-git-hardening-derived -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO` は成功し、29スイート・289テストが成功した。
- 初回と2回目は並列実行時にディレクトリ一覧取得やキャンセルの期限に関するテストが失敗した。Git 関連テストを MainActor から分離してスイート内を直列化し、全件を直列実行して確認した。
- 通常リポジトリの実際の Git status、許可リスト、旧承認失効、外部 gitfile・入れ子マーカー、リンクや ACL の拒否、出力上限、キャンセルとプロセスグループ終了の回帰テストが成功した。`codesign --verify --strict --all-architectures -R='anchor apple and identifier "com.apple.git"' /Library/Developer/CommandLineTools/usr/bin/git` も通常の macOS 実行環境で成功した。実際の status テストはアプリ内の署名・SHA-256 検証を経由した。
- 実際の外付けボリューム・別マウント・Git 更新またはバイナリ差し替えを伴う試験、別ユーザーからの変更競合、グループ離脱後の停止、GUI の手動操作は未検証。OS 隔離を使用しないため、承認済みリポジトリと Git 自体の脆弱性に関する残余リスクがある。
