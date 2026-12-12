/*
 * shika_camera.ino  -- MainCore 用スケッチ（エゾシカ検出エッジAIカメラ）
 *
 * 役割:
 *   - SubCore1 を起動し、SubCore1 から送られてくる GNSS 測位結果（時刻・位置）を受け取る
 *   - 1秒に1回、静止画（QVGA 320×240）を撮り、Edge Impulse の FOMO モデルでエゾシカを検出する
 *   - 続けて DEER_CONSECUTIVE 回シカが写ったら、静止画（VGA 640×480 の JPEG）を撮り直して
 *     SD カードに保存し、detections.csv に1行追記する
 *   - シカを保存したら、Wi-Fi（iS110B）でサーバー（github.com/Hachiya233/shikadoko-backend）へ画像と検知データを送る（WifiUpload.h）
 *   - USE_FOMO を 0 にしてビルドすると「収集モード」になり、一定間隔で撮影して保存する
 *     （学習用の画像を集めるため。今のデータセットにはシカの写っていない画像がない）
 *
 * SD カードの構成（起動ごとに新しいセッションフォルダを作る）:
 *   /SHIKA/
 *     SESSION_0001/
 *       IMG_000001.jpg
 *       detections.csv
 *
 * detections.csv の列:
 *   timestamp_utc : 撮影時刻（GNSS の時刻, ISO 8601 UTC 例 2026-12-05T01:23:45Z）。取れる前は空欄
 *   image         : 同じフォルダ内の画像ファイル名
 *   trigger       : deer（シカを検出して撮影）/ collect（収集モードの定期撮影）
 *   count         : FOMO が見つけたシカの数（中心点の数）。collect では空欄
 *   score         : いちばん確からしいシカの確からしさ（0〜1）。collect では空欄
 *   lat, lon      : 緯度・経度 [deg]。測位できないときは空欄
 *   fix           : 測位できたか（0 / 1）
 *   satellites    : 捕捉している衛星数
 *
 * FOMO のモデル:
 *   Edge Impulse で学習し、Deployment で「Arduino library」として書き出した zip を
 *   Arduino IDE の「.ZIP形式のライブラリをインストール」で入れる。
 *   下の #include のヘッダ名を、書き出したライブラリのもの（<プロジェクト名>_inferencing.h）に合わせること。
 *   カメラの画像は、中央をモデルと同じ縦横比で切り出して縮める。
 *   Edge Impulse の Impulse 設計で Resize mode を「Fit shortest axis」にしておくと、学習と同じ見え方になる。
 *   シカかどうかの境目（しきい値）は Edge Impulse 側の設定（EI_CLASSIFIER_OBJECT_DETECTION_THRESHOLD）を使う。
 *
 * SD カード:
 *   SmarTori 自作 SD ボードを SmarTori.h 経由で使う（mib-05/hardware/universe/SmarTori.h のコピー）。
 *   書き込みの直前に sdBegin() で給電 ON → マウントし、書き終わったら直ちに sdEnd() で
 *   アンマウント → 給電 OFF する。SD は保存するときだけ使い、推論中は給電しない。
 *
 * Wi-Fi で送る (USE_WIFI 1):
 *   secrets.example.h を secrets.h にコピーして、Wi-Fi・サーバー・API キー・カメラの ID を書く。
 *   SD の /SHIKA/rootca.der に、サーバーの証明書のルート証明書（DER 形式）を置く（hardware/README.md）。
 *   SD に保存してから送る。送るのは UPLOAD_INTERVAL_MS（1分）に1回まで。送らなかった分と、送れなかった分は SD にだけ残る。
 *   送っている間（数秒〜1分）は推論が止まる。
 *
 * 書き込み手順 (Arduino IDE):
 *   1. ../SubCore1/SubCore1.ino を開き、ツール > Core: "SubCore 1" を選んで書き込み
 *   2. この shika_camera.ino を開き、ツール > Core: "MainCore"、Memory: "1152 KB" で書き込み
 *      FOMO（160×160）の推論は作業領域に約470KB 使うので、初期設定の 768KB では足りない。
 *      SubCore1（128KB）と合わせて 1280KB で、全体の 1536KB に収まる。1536KB にすると SubCore1 が載らない
 *      （収集モードは 768KB でも動く）
 */

#ifdef SUBCORE
#error "Core selection is wrong!! MainCore を選んでください"
#endif

// 1: FOMO で検出する（Edge Impulse のライブラリが必要）/ 0: 収集モード（一定間隔で撮影するだけ）
#define USE_FOMO 1

#if USE_FOMO
// Edge Impulse から書き出したライブラリのヘッダ（<プロジェクト名>_inferencing.h）に合わせる。
// Edge Impulse の SDK は他より先に include する
#include "shikadoko_inferencing.h"
#if EI_CLASSIFIER_OBJECT_DETECTION != 1
#error "物体検出（FOMO）のモデルではありません。Edge Impulse で Object detection の Impulse を書き出してください"
#endif
#endif
#define HAVE_MODEL USE_FOMO

// 1: シカを保存したら Wi-Fi でサーバーへ送る（secrets.h と GS2200 ライブラリが必要）/ 0: 送らない
#define USE_WIFI 1

#include <MP.h>
#include <Camera.h>
#include "SmarTori.h"  // SD (SDHCI ラッパ, 給電 ON/OFF 込み)。SD オブジェクトもここで定義される
#if USE_WIFI
#include "WifiUpload.h"  // iS110B で HTTPS 送信。SmarTori.h より後に include する
#endif

// ---- 設定 ----
#define FIRMWARE_VERSION    "0.3.0"
#define SUBCORE_ID          1
#define MSGID_GNSS          10        // SubCore1 側と合わせること

#define CAPTURE_INTERVAL_MS 1000UL    // 撮影して推論する間隔 [ms]
#define DEER_LABEL          "sika"    // モデルのシカのラベル（ラベルが2つ以上のときだけ使う）
#define DEER_CONSECUTIVE    2         // 続けて何回シカが写ったら保存するか（誤検出を減らす）
#define SAVE_COOLDOWN_MS    10000UL   // シカがいる間、次に保存するまでの最短の間隔 [ms]
#define UPLOAD_INTERVAL_MS  60000UL   // サーバーへ送る最短の間隔 [ms]。その間に保存した分は SD にだけ残る
#define COLLECT_INTERVAL_MS 60000UL   // 収集モードの撮影間隔 [ms]

#define ROOT_DIR            "SHIKA"
#define LOG_NAME            "detections.csv"
#define LOG_HEADER          "timestamp_utc,image,trigger,count,score,lat,lon,fix,satellites"
#define MAX_SESSION_NO      9999
#define SD_OVERWRITE_FLAGS  (O_WRONLY | O_CREAT | O_TRUNC)

// ---- SubCore1 と共有する測位データ (SubCore1.ino と同一定義にすること) ----
struct GnssPacket {
  volatile int status;  // 0: 空き(SubCore が書き込み可), 1: データあり
  uint8_t  fix;         // 0: 未測位, 1: 2D, 2: 3D
  uint8_t  numSat;      // 捕捉衛星数
  uint8_t  numSatCalc;  // 測位計算に使った衛星数
  double   latitude;    // [deg]
  double   longitude;   // [deg]
  float    altitude;    // [m]
  uint16_t year;        // UTC
  uint8_t  month, day, hour, minute, sec;
};

GnssPacket latest;              // MainCore 側で保持する最新の測位結果
bool       hasGnssData = false;
uint32_t   imageNo     = 1;     // セッション内の画像番号 (1 始まり)
char       sessionDir[32] = ""; // 例 "SHIKA/SESSION_0001"。空 = 未作成

bool          hasSaved      = false;
unsigned long lastSaveMs    = 0;
bool          hasUploaded   = false;
unsigned long lastUploadMs  = 0;  // 最後に送ろうとした時刻（失敗しても数える。送れないときに試し続けないため）
unsigned long lastCaptureMs = 0;
int           consecutive   = 0;  // 続けてシカが写った回数

// 測位データを SubCore1 から受信 (ノンブロッキング)
void receiveGnss() {
  int8_t      msgid;
  GnssPacket *pkt;

  while (true) {
    int ret = MP.Recv(&msgid, &pkt, SUBCORE_ID);
    if (ret < 0) break;  // 受信データなし
    if (msgid != MSGID_GNSS) continue;

    memcpy(&latest, pkt, sizeof(GnssPacket));
    hasGnssData = true;
    pkt->status = 0;  // 読み終わったので SubCore に返却
  }
}

// GNSS の時刻が得られていれば ISO 8601 (UTC) で書く。得られていなければ空欄
void formatTimestamp(char *buf, size_t len) {
  buf[0] = '\0';
  if (!hasGnssData || latest.year < 2000) return;
  snprintf(buf, len, "%04d-%02d-%02dT%02d:%02d:%02dZ",
           latest.year, latest.month, latest.day,
           latest.hour, latest.minute, latest.sec);
}

/*
 * 以下の sd_ で始まる関数は、sdBegin() 成功後〜sdEnd() 前に呼ぶこと。
 * ファイルは各関数内で必ず close() してから戻る (sdEnd() の前提)。
 */

// セッションフォルダを作り、detections.csv にヘッダを書く。作成済みなら何もしない
bool sd_prepare_session() {
  if (sessionDir[0] != '\0') return true;

  SD.mkdir(ROOT_DIR);  // 既にあれば何もしない
  if (!SD.exists(ROOT_DIR)) {
    Serial.println("[SD] " ROOT_DIR " を作れません");
    return false;
  }

  char dir[32];
  int  no = 1;
  for (; no <= MAX_SESSION_NO; no++) {
    snprintf(dir, sizeof(dir), ROOT_DIR "/SESSION_%04d", no);
    if (!SD.exists(dir)) break;
  }
  if (no > MAX_SESSION_NO) {
    Serial.println("[SD] セッション番号が上限に達しています");
    return false;
  }
  if (!SD.mkdir(dir)) {
    Serial.print("[SD] mkdir 失敗: ");
    Serial.println(dir);
    return false;
  }

  char path[48];
  snprintf(path, sizeof(path), "%s/" LOG_NAME, dir);
  File log = SD.open(path, SD_OVERWRITE_FLAGS);
  if (!log) {
    Serial.print("[SD] open 失敗: ");
    Serial.println(path);
    return false;
  }
  log.println(LOG_HEADER);
  log.close();

  strcpy(sessionDir, dir);
  imageNo = 1;
  Serial.print("session: ");
  Serial.println(sessionDir);
  return true;
}

bool sd_save_image(const char *image, CamImage &img) {
  char path[64];
  snprintf(path, sizeof(path), "%s/%s", sessionDir, image);

  File f = SD.open(path, SD_OVERWRITE_FLAGS);
  if (!f) {
    Serial.print("[SD] open 失敗: ");
    Serial.println(path);
    return false;
  }
  size_t written = f.write(img.getImgBuff(), img.getImgSize());
  f.close();
  if (written != img.getImgSize()) {
    Serial.print("[SD] 書き込み不完全: ");
    Serial.println(path);
    return false;
  }
  return true;
}

// count が負なら count・score を空欄にする（収集モード）
void sd_append_log(const char *image, const char *trigger, int count, float score) {
  char path[48];
  snprintf(path, sizeof(path), "%s/" LOG_NAME, sessionDir);
  File log = SD.open(path, FILE_WRITE);  // 末尾に追記
  if (!log) {
    Serial.print("[SD] open 失敗: ");
    Serial.println(path);
    return;
  }

  char ts[24];
  formatTimestamp(ts, sizeof(ts));
  char det[24] = ",";
  if (count >= 0) snprintf(det, sizeof(det), "%d,%.3f", count, score);

  int fix  = (hasGnssData && latest.fix != 0) ? 1 : 0;
  int sats = hasGnssData ? latest.numSat : 0;

  char line[160];
  if (fix) {
    snprintf(line, sizeof(line), "%s,%s,%s,%s,%.6f,%.6f,1,%d",
             ts, image, trigger, det, latest.latitude, latest.longitude, sats);
  } else {
    snprintf(line, sizeof(line), "%s,%s,%s,%s,,,0,%d", ts, image, trigger, det, sats);
  }
  log.println(line);
  log.close();
  Serial.println(line);
}

// 推論用（QVGA の YUV422）と保存用（VGA の JPEG）で静止画の形式を切り替える
bool setInferenceFormat() {
  return theCamera.setStillPictureImageFormat(
             CAM_IMGSIZE_QVGA_H, CAM_IMGSIZE_QVGA_V, CAM_IMAGE_PIX_FMT_YUV422) == CAM_ERR_SUCCESS;
}

bool setSaveFormat() {
  return theCamera.setStillPictureImageFormat(
             CAM_IMGSIZE_VGA_H, CAM_IMGSIZE_VGA_V, CAM_IMAGE_PIX_FMT_JPG) == CAM_ERR_SUCCESS;
}

#if USE_WIFI
// GS2200 に設定する時刻（証明書の有効期限の確認用）
void wifiTime(char *buf, size_t len) {
  bool has = hasGnssData && latest.year >= 2000;
  wifiTimeString(buf, len, has, latest.year, latest.month, latest.day, latest.hour, latest.minute, latest.sec);
}

// /api/up のパス。GS2200 の AT コマンド（120 バイト）に収まるよう、パラメータの名前は短い
//   d=device_id c=count s=score t=timestamp_utc la=lat lo=lon f=fix n=satellites
bool buildUploadPath(char *buf, size_t len, int count, float score) {
  int n = snprintf(buf, len, API_UPLOAD_PATH "?d=" DEVICE_ID "&c=%d&s=%.3f", count, score);
  if (hasGnssData && latest.year >= 2000) {
    n += snprintf(buf + n, len - n, "&t=%04d%02d%02dT%02d%02d%02dZ", latest.year, latest.month,
                  latest.day, latest.hour, latest.minute, latest.sec);
  }
  if (hasGnssData && latest.fix != 0) {
    n += snprintf(buf + n, len - n, "&la=%.5f&lo=%.5f&f=1", latest.latitude, latest.longitude);
  }
  n += snprintf(buf + n, len - n, "&n=%d", hasGnssData ? latest.numSat : 0);
  return n > 0 && (size_t)n < len && n <= UPLOAD_PATH_MAX;
}

void uploadDetection(CamImage &img, int count, float score) {
  char path[UPLOAD_PATH_MAX + 8];
  char ts[24];
  if (!buildUploadPath(path, sizeof(path), count, score)) {
    Serial.println("[WiFi] URL が長すぎるため送りません");
    return;
  }
  wifiTime(ts, sizeof(ts));
  unsigned long start = millis();
  bool ok = wifiUpload(img.getImgBuff(), img.getImgSize(), path, ts);
  Serial.print(ok ? "[WiFi] 送信しました (" : "[WiFi] 送信できませんでした (");
  Serial.print(millis() - start);
  Serial.println(" ms)");
}
#endif

// JPEG を撮って SD に保存する。SD への給電は書き込みの間だけ。upload なら保存したあとサーバーへ送る
void saveJpeg(const char *trigger, int count, float score, bool upload = false) {
  CamImage img = theCamera.takePicture();
  if (!img.isAvailable()) {
    Serial.println("[CAM] 撮影失敗");
    return;
  }

  if (sdBegin()) {
    if (sd_prepare_session()) {
      char image[20];
      snprintf(image, sizeof(image), "IMG_%06lu.jpg", (unsigned long)imageNo);
      if (sd_save_image(image, img)) {
        sd_append_log(image, trigger, count, score);
        imageNo++;
      }
    }
  } else {
    Serial.println("[SD] sdBegin 失敗。この画像は保存しません");
  }
  sdEnd();  // マウント失敗時も GPO5 が ON のまま残らないよう必ず呼ぶ

#if USE_WIFI
  if (upload) uploadDetection(img, count, score);
#else
  (void)upload;
#endif
}

#if HAVE_MODEL
// ---- FOMO での検出 ----

// モデルに入れる画像（RGB888、モデルの入力の大きさ）
static uint8_t modelInput[EI_CLASSIFIER_INPUT_WIDTH * EI_CLASSIFIER_INPUT_HEIGHT * 3];

static inline void rgb565ToRgb(uint16_t p, float &r, float &g, float &b) {
  r = ((p >> 11) & 0x1F) * (255.0f / 31);
  g = ((p >> 5) & 0x3F) * (255.0f / 63);
  b = (p & 0x1F) * (255.0f / 31);
}

// RGB565 の画像の中央を、モデルと同じ縦横比で切り出し、双線形補間で縮めて modelInput に入れる
// （Edge Impulse の Resize mode「Fit shortest axis」と同じ切り出し方）
static void toModelInput(const uint16_t *src, int sw, int sh) {
  const int dw = EI_CLASSIFIER_INPUT_WIDTH, dh = EI_CLASSIFIER_INPUT_HEIGHT;
  float cw = sw, ch = sh;
  if ((long)sw * dh > (long)sh * dw) {
    cw = (float)sh * dw / dh;  // 横長なので左右を削る
  } else {
    ch = (float)sw * dh / dw;  // 縦長なので上下を削る
  }
  const float x0 = (sw - cw) / 2, y0 = (sh - ch) / 2;
  const float sx = cw / dw, sy = ch / dh;

  uint8_t *out = modelInput;
  for (int y = 0; y < dh; y++) {
    float fy = y0 + (y + 0.5f) * sy - 0.5f;
    if (fy < 0) fy = 0;
    int iy = (int)fy;
    if (iy > sh - 2) iy = sh - 2;
    float wy = fy - iy;
    if (wy > 1) wy = 1;
    for (int x = 0; x < dw; x++) {
      float fx = x0 + (x + 0.5f) * sx - 0.5f;
      if (fx < 0) fx = 0;
      int ix = (int)fx;
      if (ix > sw - 2) ix = sw - 2;
      float wx = fx - ix;
      if (wx > 1) wx = 1;

      float r00, g00, b00, r01, g01, b01, r10, g10, b10, r11, g11, b11;
      rgb565ToRgb(src[iy * sw + ix], r00, g00, b00);
      rgb565ToRgb(src[iy * sw + ix + 1], r01, g01, b01);
      rgb565ToRgb(src[(iy + 1) * sw + ix], r10, g10, b10);
      rgb565ToRgb(src[(iy + 1) * sw + ix + 1], r11, g11, b11);
      float top, bottom;
      top = r00 + (r01 - r00) * wx; bottom = r10 + (r11 - r10) * wx;
      *out++ = (uint8_t)(top + (bottom - top) * wy + 0.5f);
      top = g00 + (g01 - g00) * wx; bottom = g10 + (g11 - g10) * wx;
      *out++ = (uint8_t)(top + (bottom - top) * wy + 0.5f);
      top = b00 + (b01 - b00) * wx; bottom = b10 + (b11 - b10) * wx;
      *out++ = (uint8_t)(top + (bottom - top) * wy + 0.5f);
    }
  }
}

// Edge Impulse の画像の入力は、1画素を 0xRRGGBB の数値にしたもの（グレーのモデルでも同じ。SDK 側で変換する）
static int getModelInput(size_t offset, size_t length, float *out) {
  const uint8_t *p = modelInput + offset * 3;
  for (size_t i = 0; i < length; i++, p += 3) {
    out[i] = (float)((p[0] << 16) | (p[1] << 8) | p[2]);
  }
  return 0;
}

// 1枚撮って FOMO で推論する。count にシカの数、score にいちばん高い確からしさを入れる。失敗で false
bool detectDeer(int &count, float &score) {
  {
    // 撮った画像（約150KB）はモデル用に縮めたらすぐ捨て、推論の作業領域のためにメモリを空ける
    CamImage img = theCamera.takePicture();
    if (!img.isAvailable()) {
      Serial.println("[CAM] 撮影失敗");
      return false;
    }
    if (img.convertPixFormat(CAM_IMAGE_PIX_FMT_RGB565) != CAM_ERR_SUCCESS) {
      Serial.println("[CAM] RGB565 への変換に失敗");
      return false;
    }
    toModelInput((const uint16_t *)img.getImgBuff(), img.getWidth(), img.getHeight());
  }

  ei::signal_t signal;
  signal.total_length = EI_CLASSIFIER_INPUT_WIDTH * EI_CLASSIFIER_INPUT_HEIGHT;
  signal.get_data = &getModelInput;
  ei_impulse_result_t result = {0};
  EI_IMPULSE_ERROR err = run_classifier(&signal, &result, false);
  if (err != EI_IMPULSE_OK) {
    Serial.print("[EI] run_classifier error = ");
    Serial.println((int)err);
    return false;
  }

  count = 0;
  score = 0;
  for (uint32_t i = 0; i < result.bounding_boxes_count; i++) {
    const ei_impulse_result_bounding_box_t &bb = result.bounding_boxes[i];
    if (bb.value <= 0) continue;  // FOMO は空の枠も返す
#if EI_CLASSIFIER_LABEL_COUNT > 1
    if (strcmp(bb.label, DEER_LABEL) != 0) continue;
#endif
    count++;
    if (bb.value > score) score = bb.value;
  }
  Serial.print("[EI] deer=");
  Serial.print(count);
  Serial.print(" score=");
  Serial.print(score, 3);
  Serial.print(" (");
  Serial.print(result.timing.classification);
  Serial.println(" ms)");
  return true;
}

// シカが写っていたら JPEG を撮り直して保存し、推論用の形式に戻す。upload ならサーバーへも送る
void saveDeer(int count, float score, bool upload) {
  if (setSaveFormat()) {
    saveJpeg("deer", count, score, upload);
  } else {
    Serial.println("[CAM] JPEG の形式に切り替えられません");
  }
  if (!setInferenceFormat()) Serial.println("[CAM] 推論用の形式に戻せません");
}
#endif

void setup() {
  Serial.begin(115200);  // 道ばたに置いたまま動かすので、PC とのつながりは待たない

  // SubCore1 (GNSS) 起動
  int ret = MP.begin(SUBCORE_ID);
  if (ret < 0) {
    Serial.print("MP.begin error = ");
    Serial.println(ret);
    Serial.println("SubCore1 が書き込まれているか確認してください");
    while (1) {}
  }
  MP.RecvTimeout(MP_RECV_POLLING);  // Recv をノンブロッキングにする

  // SD カード: 起動時にセッションフォルダを作る (失敗しても撮影時に再挑戦する)
  if (!sdBegin() || !sd_prepare_session()) {
    Serial.println("[SD] セッションを準備できません。撮影時に再挑戦します");
  }
  sdEnd();

  // カメラ。静止画しか撮らないので、動画のバッファ（QVGA YUV 約150KB）は確保しない
  CamErr err = theCamera.begin(0);
  if (err != CAM_ERR_SUCCESS) {
    Serial.print("Camera begin error: ");
    Serial.println(err);
    while (1) {}
  }
  theCamera.setAutoWhiteBalanceMode(CAM_WHITE_BALANCE_AUTO);
  bool formatOk = HAVE_MODEL ? setInferenceFormat() : setSaveFormat();
  if (!formatOk) {
    Serial.println("Camera format error");
    while (1) {}
  }

#if USE_WIFI
  // Wi-Fi。つながらなくても撮影は続け、送るときにもう一度試す
  {
    char ts[24];
    wifiTime(ts, sizeof(ts));
    wifiBegin(ts);
  }
#endif

#if HAVE_MODEL
  Serial.print("mode: detect (FOMO ");
  Serial.print(EI_CLASSIFIER_INPUT_WIDTH);
  Serial.print("x");
  Serial.print(EI_CLASSIFIER_INPUT_HEIGHT);
  Serial.println(")");
#else
  Serial.println("mode: collect（USE_FOMO = 0。一定間隔で撮影）");
#endif
  Serial.println("start");
}

void loop() {
  receiveGnss();
  unsigned long now = millis();

#if HAVE_MODEL
  if (now - lastCaptureMs >= CAPTURE_INTERVAL_MS) {
    lastCaptureMs = now;
    int   count;
    float score;
    if (detectDeer(count, score)) {
      consecutive = count > 0 ? min(consecutive + 1, DEER_CONSECUTIVE) : 0;
      bool cooled = !hasSaved || now - lastSaveMs >= SAVE_COOLDOWN_MS;
      if (consecutive >= DEER_CONSECUTIVE && cooled) {
        hasSaved   = true;
        lastSaveMs = now;
        bool upload = USE_WIFI && (!hasUploaded || now - lastUploadMs >= UPLOAD_INTERVAL_MS);
        if (upload) {
          hasUploaded  = true;
          lastUploadMs = now;
        }
        saveDeer(count, score, upload);
      }
    }
  }
#else
  if (!hasSaved || now - lastSaveMs >= COLLECT_INTERVAL_MS) {
    hasSaved   = true;
    lastSaveMs = now;
    saveJpeg("collect", -1, 0);
  }
#endif

  delay(10);
}
