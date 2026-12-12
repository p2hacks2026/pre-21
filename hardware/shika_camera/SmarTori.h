/*
 * SmarTori.h  -  SmarTori 自作 SD ボード用ヘルパ
 *
 *  使い方:
 *    #include "SmarTori.h"
 *    if (sdBegin()) {               // SD 電源 ON → 再初期化 → マウント
 *      File f = SD.open("log.txt", FILE_WRITE);
 *      f.println("...");
 *      f.close();                   // ファイルは必ず閉じてから
 *      sdEnd();                     // アンマウント → SD 電源 OFF
 *    }
 *
 *  前提: CD (J1.82) が起動時から LOW であること (コネクタが正しく嵌合していること)。
 *
 *  なぜ再初期化が要るか:
 *    SDK は起動時に SD を初期化するが、その時点では SDK 自身が GPO5 (= SD 電源) を
 *    OFF にしているため必ず失敗する。CD は GND 固定で変化しないので SDK は再挑戦しない。
 *    そこで電源 ON 後に「カード抜去 → 挿入」と同じ処理を SDK にやらせる。
 *    (2026-10-01 実機で動作確認済みの手順)
 *
 *  デバッグ表示: このヘッダを include する前に  #define SMARTORI_SD_DEBUG 1
 */

#pragma once

#include <Arduino.h>
#include <SDHCI.h>
#include <File.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <arch/board/board.h>

/* SDK 内に実装があるがヘッダに宣言が無い関数 */
extern "C" int board_sdcard_finalize(void);

/* ---------- 設定値 ---------- */
#ifndef SMARTORI_SD_DEBUG
#define SMARTORI_SD_DEBUG 0
#endif
#ifndef SMARTORI_SD_POWER_WAIT_MS
#define SMARTORI_SD_POWER_WAIT_MS   1000   /* 電源 ON 後の待ち (実機確認済みの値) */
#endif
#ifndef SMARTORI_SD_MOUNT_TIMEOUT_MS
#define SMARTORI_SD_MOUNT_TIMEOUT_MS 10000 /* マウント待ちの上限 */
#endif

#define SMARTORI_SD_POWER        PMIC_GPO(5)   /* J1.70 → AP2112K EN */
#define SMARTORI_SD_MOUNTPOINT   "/mnt/sd0"
#define SMARTORI_IOFIX_APP       (*(volatile uint32_t *)0x04101478UL) /* 1=カード無し 0=あり */

#if SMARTORI_SD_DEBUG
#define SMARTORI_SD_LOG(s) Serial.println(s)
#else
#define SMARTORI_SD_LOG(s) ((void)0)
#endif

static SDClass SD;

/* SD が使える状態か (マウント済みか) */
static inline bool sdIsReady()
{
  struct stat st;
  return stat(SMARTORI_SD_MOUNTPOINT, &st) == 0;
}

/* SD 開始: 電源 ON → 再初期化 → マウント。成功で true */
static bool sdBegin()
{
  if (sdIsReady()) return true;

  if (!board_sdcard_inserted(0)) {          /* CD が HIGH = コネクタ接触不良 */
    SMARTORI_SD_LOG("sdBegin: CD is HIGH");
    return false;
  }

  board_power_control(SMARTORI_SD_POWER, true);
  delay(SMARTORI_SD_POWER_WAIT_MS);

  SMARTORI_IOFIX_APP = 1;                   /* コントローラに「抜けた」と通知 */
  board_sdcard_finalize();                  /* SDK のカード抜去処理 */
  delay(100);
  board_sdcard_initialize();                /* SDK のカード挿入処理 → 自動マウント */

  for (uint32_t t = 0; t < SMARTORI_SD_MOUNT_TIMEOUT_MS; t += 100) {
    if (sdIsReady()) {
      SMARTORI_SD_LOG("sdBegin: mounted");
      return SD.begin();
    }
    delay(100);
  }
  SMARTORI_SD_LOG("sdBegin: mount timeout");
  return false;
}

/* SD 終了: アンマウント → SDIO ピンを Low → 電源 OFF。開いているファイルは先に閉じること */
static void sdEnd()
{
  if (sdIsReady()) umount2(SMARTORI_SD_MOUNTPOINT, 0);
  SMARTORI_IOFIX_APP = 1;
  board_sdcard_finalize();
  delay(10);
  board_power_control(SMARTORI_SD_POWER, false);
  SMARTORI_SD_LOG("sdEnd: power off");
}
