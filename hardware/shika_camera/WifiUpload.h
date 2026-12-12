/*
 * WifiUpload.h  -  iS110B (GS2200M) で、シカの検出をサーバー（github.com/Hachiya233/shikadoko-backend）へ HTTPS で送る
 *
 * 構成:
 *   iS110B をステーション（子機）にして、Wi-Fi のアクセスポイントにつなぐ。
 *   テストのときはスマホのテザリングにつなぐ。
 *   検出のたびに、JPEG を本文にして POST /api/up へ送る（backend の README を参照）。
 *
 * GS2200M の制約に合わせていること:
 *   - AT コマンドを組み立てるバッファが 120 バイトしかない。なので短い名前のエンドポイント /api/up を使い、
 *     URL（パス＋クエリ）を UPLOAD_PATH_MAX 文字以内にする。DEVICE_ID は 8 文字以内
 *   - 独自の HTTP ヘッダー（X-API-Key など）は付けられない。API キーは Authorization: Bearer で送る
 *   - TLS のルート証明書は 1,500 バイト未満でないと登録できない。DER 形式で SD の /SHIKA/rootca.der に置く
 *   - 証明書の有効期限の確認に時刻を使うので、送るたびに GNSS の時刻（なければビルドした時刻）を設定する
 *   - ライブラリの HttpGs2200::connect() と config() は、失敗すると成功するまで無限に再試行する。
 *     電波がないとカメラ全体が止まるので使わず、AT コマンドの関数を直接呼んで1回ずつ試す
 *
 * 使い方 (shika_camera.ino):
 *   #include "SmarTori.h"     // 先に SD を include する（証明書を SD から読む）
 *   #include "WifiUpload.h"
 *   setup() で wifiBegin()、検出したら wifiUpload()。
 *   失敗しても撮影と SD への保存は続ける（送れなかった検出は SD にだけ残る）。
 *
 * 必要なライブラリ:
 *   GS2200 (Telit, https://github.com/jittermaster/GS2200-WiFi) を ZIP でインストールする。
 *   iS110B の種類 (Type A/B/C) は基板の印刷を見て WIFI_MODULE_TYPE を合わせること。
 */

#pragma once

#include <Arduino.h>
#include <TelitWiFi.h>
#include <HttpGs2200.h>
#include <RTC.h>

#include "secrets.h"  // WIFI_SSID・WIFI_PASSPHRASE・API_HOST・API_KEY・DEVICE_ID（secrets.example.h をコピーして作る）

#ifndef WIFI_MODULE_TYPE
#define WIFI_MODULE_TYPE       iS110B_TypeC
#endif
#define API_PORT               "443"
#define API_UPLOAD_PATH        "/api/up"
#define UPLOAD_PATH_MAX        88        // AT+HTTPSEND が 120 バイトに収まる長さ
#define TLS_CA_NAME            "TLS_CA"
#define ROOTCA_PATH            "SHIKA/rootca.der"
#define HTTP_TIMEOUT_S         60        // サーバーの応答を待つ時間 [s]。Render の無料プランは止まっていると起動に数十秒かかる
#define HTTP_RESPONSE_WAIT_MS  ((HTTP_TIMEOUT_S + 15) * 1000UL)

static_assert(sizeof(DEVICE_ID) - 1 <= 8, "DEVICE_ID は 8 文字以内にしてください（URL を短くするため）");
static_assert(sizeof(API_HOST) - 1 <= 50, "API_HOST が長すぎます");
static_assert(sizeof(API_KEY) - 1 <= 90, "API_KEY が長すぎます（AT+HTTPCONF が 120 バイトに収まらない）");

static TelitWiFi  wifi;
static HttpGs2200 wifiHttp(&wifi);  // 応答の受け取り（receive・read_data）だけに使う
static bool       wifiReady  = false;  // iS110B を初期化できた
static bool       wifiJoined = false;  // アクセスポイントにつながっている（はず）
static bool       wifiCertOk = false;  // ルート証明書を登録できた

/* GS2200 に設定する時刻の文字列（dd/mm/yyyy,hh:mm:ss）。GNSS の時刻がなければビルドした時刻 */
static void wifiTimeString(char *buf, size_t len, bool hasTime, uint16_t year, uint8_t month, uint8_t day,
                           uint8_t hour, uint8_t minute, uint8_t sec)
{
  if (hasTime) {
    snprintf(buf, len, "%02d/%02d/%04d,%02d:%02d:%02d", day, month, year, hour, minute, sec);
  } else {
    RtcTime t(__DATE__, __TIME__);
    snprintf(buf, len, "%02d/%02d/%04d,%02d:%02d:%02d", t.day(), t.month(), t.year(), t.hour(), t.minute(), t.second());
  }
}

/* アクセスポイントにつなぐ（10〜20 秒で諦める） */
static bool wifiJoin()
{
  if (!wifiReady) return false;
  if (wifi.activate_station(WIFI_SSID, WIFI_PASSPHRASE) != 0) {
    Serial.println("[WiFi] " WIFI_SSID " につなげません");
    wifiJoined = false;
    return false;
  }
  Serial.println("[WiFi] " WIFI_SSID " につなぎました");
  wifiJoined = true;
  return true;
}

/* SD のルート証明書（DER）を GS2200 に登録する */
static bool wifiLoadCert(const char *timeString)
{
  bool ok = false;
  if (sdBegin()) {
    File f = SD.open(ROOTCA_PATH);
    if (!f) {
      Serial.println("[WiFi] " ROOTCA_PATH " がありません。HTTPS で送れません");
    } else {
      ok = AtCmd_TCERTADD((char *)TLS_CA_NAME, 0 /* DER */, 1 /* RAM */, f) == ATCMD_RESP_OK;
      f.close();
      if (!ok) Serial.println("[WiFi] ルート証明書を登録できません（DER 形式で 1,500 バイト未満か確認）");
    }
  } else {
    Serial.println("[SD] sdBegin 失敗。ルート証明書を読めません");
  }
  sdEnd();
  if (ok) {
    AtCmd_SETTIME((char *)timeString);
    AtCmd_SSLCONF(100);  // ライブラリの HttpGs2200::set_cert と同じ設定
  }
  wifiCertOk = ok;
  return ok;
}

/* iS110B をステーションとして起動し、アクセスポイントにつなぎ、証明書を登録する。
 * 失敗しても撮影は続けられるよう false を返すだけ（送るときにもう一度試す） */
static bool wifiBegin(const char *timeString)
{
  Init_GS2200_SPI_type(WIFI_MODULE_TYPE);

  TWIFI_Params params;
  params.mode  = ATCMD_MODE_STATION;
  params.psave = ATCMD_PSAVE_DEFAULT;
  if (wifi.begin(params) != 0) {
    Serial.println("[WiFi] iS110B を初期化できません。送信なしで続けます");
    return false;
  }
  wifiReady = true;
  if (!wifiJoin()) return false;
  return wifiLoadCert(timeString);
}

/* JPEG を [path]（/api/up?...）へ POST する。サーバーが 201 を返したら true */
static bool wifiUpload(const uint8_t *jpeg, size_t size, const char *path, const char *timeString)
{
  if (!wifiReady) return false;
  if (!wifiJoined && !wifiJoin()) return false;
  if (!wifiCertOk && !wifiLoadCert(timeString)) return false;
  if (strlen(path) > UPLOAD_PATH_MAX) {
    Serial.println("[WiFi] URL が長すぎます");
    return false;
  }

  AtCmd_SETTIME((char *)timeString);
  // POST の本文は、ライブラリの例と同じく chunked で送る
  if (AtCmd_HTTPCONF(HTTP_HEADER_HOST, API_HOST) != ATCMD_RESP_OK ||
      AtCmd_HTTPCONF(HTTP_HEADER_AUTHORIZATION, "Bearer " API_KEY) != ATCMD_RESP_OK ||
      AtCmd_HTTPCONF(HTTP_HEADER_CONTENT_TYPE, "image/jpeg") != ATCMD_RESP_OK ||
      AtCmd_HTTPCONF(HTTP_HEADER_TRANSFER_ENCODING, "chunked") != ATCMD_RESP_OK) {
    Serial.println("[WiFi] HTTP ヘッダーを設定できません");
    return false;
  }

  char cid = ATCMD_INVALID_CID;
  WiFi_InitESCBuffer();
  ATCMD_RESP_E r = AtCmd_HTTPSOPEN(&cid, API_HOST, API_PORT, TLS_CA_NAME);
  if (r != ATCMD_RESP_OK || cid == ATCMD_INVALID_CID) {
    Serial.print("[WiFi] サーバーにつなげません: ");
    Serial.println((int)r);
    wifiJoined = false;  // テザリングが切れたかもしれないので、次はつなぎ直す
    return false;
  }

  bool ok = false;
  WiFi_InitESCBuffer();
  r = AtCmd_HTTPSEND(cid, HTTP_METHOD_POST, HTTP_TIMEOUT_S, path, (const char *)jpeg, size);
  if (r == ATCMD_RESP_OK) {
    // 応答を受け取る。最初の塊に状態（"201 Created" など）が入る
    static uint8_t resp[256];
    bool first = true;
    while (wifiHttp.receive(HTTP_RESPONSE_WAIT_MS)) {
      wifiHttp.read_data(resp, sizeof(resp) - 1);
      resp[sizeof(resp) - 1] = '\0';
      if (first) {
        ok = strstr((const char *)resp, "201 ") != NULL;
        char *eol = strchr((char *)resp, '\r');
        if (eol) *eol = '\0';
        Serial.print("[WiFi] 応答: ");
        Serial.println((const char *)resp);
        first = false;
      }
    }
    if (first) Serial.println("[WiFi] 応答がありません");
  } else {
    Serial.print("[WiFi] 送信に失敗: ");
    Serial.println((int)r);
  }
  AtCmd_HTTPCLOSE(cid);
  return ok;
}
