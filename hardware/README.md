# hardware — エゾシカ検出エッジAIカメラ（SPRESENSE）

## 一言で

車のダッシュボードに付けたカメラが1秒に1回、前を撮影し、本体の中の FOMO モデル（Edge Impulse）でエゾシカを見つけたら写真を保存し、時刻・位置と一緒に SD カードへ記録するファームウェア。
危険度をリアルタイムで評価するための、直近のシカの出現データを集めることが目的。
保存したシカの画像と検知データは、Wi-Fi（iS110B）でサーバー（このリポジトリの [`backend/`](../backend/)）へ送る。
`USE_FOMO` を 0 にすると、一定間隔で撮影して学習用の画像を集める（収集モード）。

参考にしたもの：`mib-05/hardware`（ウニ用の水中カメラ）。SD カードの扱い（`SmarTori.h`）と GNSS のサブコア（`SubCore1`）はそこからそのまま持ってきた。

## 中身

| ファイル | 役割 |
| --- | --- |
| `shika_camera/shika_camera.ino` | メインコア用。1秒ごとに静止画（QVGA 320×240）を撮って FOMO で推論し、シカがいれば静止画（VGA 640×480 の JPEG）を撮り直して SD に保存し、`detections.csv` に1行追記する |
| `shika_camera/WifiUpload.h` | iS110B（GS2200M）で Wi-Fi のアクセスポイントにつなぎ、検出を HTTPS でサーバーへ送る |
| `shika_camera/secrets.example.h` | Wi-Fi・サーバー・API キー・カメラの ID の見本。`secrets.h` にコピーして使う（`secrets.h` は Git に入れない） |
| `shika_camera/SmarTori.h` | 自作の SD ボード用の補助。書き込みの直前だけ SD に給電・マウントし、終わったらすぐ切る（`mib-05/hardware/universe/SmarTori.h` と同じもの） |
| `SubCore1/SubCore1.ino` | サブコア1用。GNSS（GPS とみちびき）で約1秒ごとに測位し、結果をメインコアへ送る（`mib-05` と同じ。コメントだけ変更） |
| `Shikadoko.stl` | 3D プリント用のモデル（バイナリ形式の STL） |

## 動き

```mermaid
flowchart LR
    Sub["サブコア1<br/>GNSS（約1秒ごと）"] -- "時刻・位置" --> Main
    Cam["カメラ<br/>静止画 QVGA を1秒ごと"] --> Main["メインコア<br/>FOMO で推論（Edge Impulse）"]
    Main -- "シカあり" --> SD[("SD カード<br/>/SHIKA/SESSION_xxxx/")]
    Main -- "保存のあと" --> WiFi["Wi-Fi（iS110B）<br/>HTTPS で POST /api/up"]
    WiFi --> API["backend（Render）"]
```

- **検出モード（`USE_FOMO` 1）**：1秒ごとに QVGA（YUV422）で撮影し、中央をモデルと同じ縦横比で切り出して縮め、FOMO で推論する。シカが `DEER_CONSECUTIVE`（2回）続けて写ったら、JPEG（VGA）の形式に切り替えて撮り直し、SD に保存する。シカがいる間は `SAVE_COOLDOWN_MS`（10秒）おきに保存する
- **収集モード（`USE_FOMO` 0）**：`COLLECT_INTERVAL_MS`（60秒）おきに JPEG を撮って保存する
- 保存したら、同じ JPEG を Wi-Fi でサーバーへ送る（`USE_WIFI` 1）。送るのは `UPLOAD_INTERVAL_MS`（1分）に1回まで。送らなかった分と送れなかった分は SD にだけ残る。送っている間（数秒〜1分）は推論が止まる
- SD に保存するのは撮影するときだけ。SD は給電を入れ直すので（約1秒待つ）、保存の間は推論が止まる
- 推論に1秒より長くかかると、次の撮影はすぐに始まる（間隔は1秒より長くなる）
- 起動するたびに新しいセッションフォルダ `SESSION_0001`、`SESSION_0002` … を作る
- 車に付けたまま動かすので、PC とのシリアル接続は待たない

## SD カードの構成

```text
/SHIKA/
  rootca.der           ← サーバーの証明書のルート証明書（DER 形式、Wi-Fi で送るときだけ。下記）
  SESSION_0001/
    IMG_000001.jpg
    detections.csv
```

### detections.csv（撮影ごとに1行）

| 列 | 意味 |
| --- | --- |
| `timestamp_utc` | 撮影時刻。GNSS の時刻を ISO 8601 の UTC で書く（例 `2026-12-05T01:23:45Z`）。GNSS の時刻を取れる前は空欄 |
| `image` | 同じフォルダの画像のファイル名 |
| `trigger` | `deer`（シカを検出して撮影）/ `collect`（収集モードの定期撮影） |
| `count` | FOMO が見つけたシカの数（中心点の数）。`collect` では空欄 |
| `score` | いちばん確からしいシカの確からしさ（0〜1、小数3桁）。`collect` では空欄 |
| `lat`, `lon` | 緯度・経度（度、小数6桁）。測位できないときは空欄 |
| `fix` | 測位できたか（0 / 1） |
| `satellites` | 捕捉している衛星の数 |

## FOMO のモデル

Edge Impulse で学習し、Deployment で「Arduino library」として書き出す。

1. Edge Impulse で Object detection のプロジェクトを作り、画像を入れる（Roboflow の YOLO 形式のデータセットはそのまま取り込める）
2. Impulse 設計：Image（画像の大きさは 96×96 など）、Resize mode は **Fit shortest axis**（ファームウェアの切り出し方と同じ）、Learning block は FOMO
3. Deployment で Arduino library を選び、zip を書き出す
4. Arduino IDE の「.ZIP形式のライブラリをインストール」で入れる
5. `shika_camera.ino` の `#include "shikadoko_inferencing.h"` を、書き出したライブラリのヘッダ名（`<プロジェクト名>_inferencing.h`）に合わせる（今は Edge Impulse のプロジェクト shikadoko のもの）

今のモデル（`shikadoko_inferencing` 1.0.2）：入力 160×160 の RGB、ラベル `sika`、しきい値 0.5、Resize mode は Fit shortest axis。推論の作業領域に約470KB 使う（`EI_CLASSIFIER_TFLITE_LARGEST_ARENA_SIZE`）。

なお Deployment で「Sony Spresense」を選ぶと、Edge Impulse 標準のファームウェア（.spk）になる。SD への保存などと組み合わせられないので、このスケッチには使えない（推論の速さや検出の具合を試すのには使える）

- 入力の大きさはライブラリから読むので、ほかに変えるところはない
- シカかどうかの境目（しきい値）は Edge Impulse 側の設定（`EI_CLASSIFIER_OBJECT_DETECTION_THRESHOLD`）を使う
- ラベルが2つ以上あるときは、`DEER_LABEL`（`sika`）のものだけ数える
- 変換用のバッファを小さくするため、Edge Impulse のサンプル（320×240×3 の RGB888 に変換してから縮める）とは違い、SDK の変換で RGB565 にしてから、モデルの入力の大きさに直接縮めている（双線形補間）

## Wi-Fi でサーバーへ送る

iS110B をステーション（子機）にして、Wi-Fi のアクセスポイントにつなぐ。**テストのときはスマホのテザリングにつなぐ**（2.4GHz にすること。iS110B は 5GHz に対応していない）。

### 準備

1. `shika_camera/secrets.example.h` を同じフォルダに `secrets.h` としてコピーし、値を書く

| 定数 | 値 |
| --- | --- |
| `WIFI_SSID` / `WIFI_PASSPHRASE` | つなぐ Wi-Fi（テザリング）の名前とパスワード |
| `API_HOST` | Render の Web サービスのホスト名（例 `shikadoko-backend-qczn.onrender.com`。`https://` は付けない） |
| `API_KEY` | サーバーの環境変数 `API_KEY` と同じ値（90 文字以内） |
| `DEVICE_ID` | カメラの ID（**8 文字以内**、英数字と `-` `_`） |

2. サーバーの証明書のルート証明書を、**DER 形式**で SD の `/SHIKA/rootca.der` に置く
   - どのルート証明書かを調べる：`openssl s_client -connect <API_HOST>:443 -servername <API_HOST> -showcerts </dev/null | grep -E '^ *[0-9] s:|i:'` の最後の `i:` がルート証明書の名前
   - その証明書を発行元のサイトから DER 形式でダウンロードする（例：ISRG Root X1 なら Let's Encrypt、GTS Root R1 なら Google Trust Services）
   - GS2200M は **1,500 バイト未満**の証明書しか登録できない。PEM 形式（文字）だと大きくなるので DER にする
3. iS110B の種類（Type A/B/C）を基板の印刷で確かめ、違えば `WifiUpload.h` の `WIFI_MODULE_TYPE` を直す
4. GS2200 ライブラリ（Telit）を入れる

### 送り方

`POST https://<API_HOST>/api/up?d=cam01&c=2&s=0.912&t=20261205T012345Z&la=43.33333&lo=145.58333&f=1&n=12`、本文は JPEG。

- GS2200M の AT コマンドを組み立てるバッファが 120 バイトしかないので、パラメータの名前が短い端末用のエンドポイント `/api/up` を使う（URL は最長 84 文字）。`d`＝device_id、`c`＝count、`s`＝score、`t`＝timestamp_utc、`la`/`lo`＝緯度・経度（小数5桁）、`f`＝fix、`n`＝satellites
- 独自の HTTP ヘッダーは付けられないので、API キーは `Authorization: Bearer <API_KEY>` で送る
- 証明書の有効期限の確認のため、送るたびに GNSS の時刻（取れていなければビルドした時刻）をモジュールに設定する
- ライブラリの `HttpGs2200::connect()` と `config()` は、失敗すると成功するまで無限に再試行する。電波がないとカメラ全体が止まるので使わず、AT コマンドの関数を直接呼んで1回ずつ試す
- サーバーにつなげなかったら、次に送るときに Wi-Fi へつなぎ直す（テザリングが切れた場合）
- 送るのは1分に1回まで。最後に送ろうとしてから1分たっていれば、次に保存したシカを送る。送れなかった検出は送り直さない（SD にだけ残る）
- Render の無料プランは、しばらく使われないと止まり、起動に数十秒かかる。応答は最大60秒待つ

## 設定（`shika_camera.ino` の先頭）

| 定数 | 値 | 意味 |
| --- | --- | --- |
| `USE_FOMO` | 1 | 1 で FOMO で検出、0 で収集モード |
| `USE_WIFI` | 1 | 1 でシカを保存したら Wi-Fi でサーバーへ送る、0 で送らない |
| `CAPTURE_INTERVAL_MS` | 1000 | 撮影して推論する間隔 [ms] |
| `DEER_LABEL` | `sika` | シカのラベル（ラベルが2つ以上のときだけ使う） |
| `DEER_CONSECUTIVE` | 2 | 何回続けてシカが写ったら保存するか |
| `SAVE_COOLDOWN_MS` | 10000 | シカがいる間の保存の最短間隔 [ms] |
| `UPLOAD_INTERVAL_MS` | 60000 | サーバーへ送る最短の間隔 [ms]（送れなかったときも数える） |
| `COLLECT_INTERVAL_MS` | 60000 | 収集モードの撮影間隔 [ms] |

## 書き込み方（Arduino IDE）

1. `SubCore1/SubCore1.ino` を開き、Core を「SubCore 1」にして書き込む
2. `shika_camera/shika_camera.ino` を開き、Core を「MainCore」、Memory を「**1152 KB**」にして書き込む
   - 推論の作業領域（約470KB）が初期設定の 768KB には入らないため。SubCore1（128KB）と合わせて 1280KB で、全体の 1536KB に収まる。1536KB にすると SubCore1 が載らない
   - 撮った 320×240 の画像（約150KB）は、モデル用に縮めたらすぐ捨ててから推論する
3. 検出モードでは、FOMO のライブラリを先に入れておく（上の「FOMO のモデル」）
4. Wi-Fi で送るときは、`secrets.h` と SD の `rootca.der` を用意しておく（上の「Wi-Fi でサーバーへ送る」）

arduino-cli でコンパイルだけ確かめるとき（ボードパッケージ 3.4.6、`shikadoko_inferencing` 1.0.2 で確認済み）：

```sh
arduino-cli compile --fqbn SPRESENSE:spresense:spresense:Core=Main,Memory=1152 hardware/shika_camera
arduino-cli compile --fqbn SPRESENSE:spresense:spresense:Core=Sub1 hardware/SubCore1
```

## 状態

| 項目 | 状態 |
| --- | --- |
| 収集モード（定期撮影・SD 保存・detections.csv） | 実装済み・コンパイル確認済み。実機では未確認 |
| 検出モード（1秒ごとに撮影 → FOMO → 保存） | 実装済み・シカのモデルでコンパイル確認済み。実機では未確認 |
| シカの FOMO モデル | 作成済み（Edge Impulse の shikadoko、160×160） |
| 推論の速さ（1秒に収まるか）、メモリ（1152KB で足りるか）、SubCore1 が載るか | 実機で要確認 |
| Wi-Fi での送信（テザリング → Render） | 実装済み・コンパイル確認済み。実機では未確認 |
| GS2200M が Render に TLS でつなげるか（SNI・証明書の種類） | 実機で要確認（下記） |

## 次にやること

- **まず TLS の接続を確かめる**：Render は1つの IP で多くのサービスを受けるので、TLS の接続時にホスト名を送る仕組み（SNI）が要る。GS2200M が SNI を送るか、Render の証明書（ルート証明書の種類・鍵の方式）を検証できるかは、資料で確かめられていない。テザリングでつないで、シリアルモニタに `[WiFi] 応答: ... 201 Created` が出るかを最初に見る

- **速さが足りないとき**：推論が1秒に収まらなければ、入力を 96×96 にしたモデルを作る（作業領域も小さくなる）
- **誤検出を減らす**：このデータセットは全部の画像にシカが写っていて、置く場所の景色（道路・標識・車）が入っていない。収集モードで置く場所の画像を集めて学習に足すと、誤検出が減るはず
