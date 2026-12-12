/*
 * secrets.example.h  -  Wi-Fi とサーバーの設定の見本
 *
 * これを同じフォルダに secrets.h という名前でコピーして、値を書き換える。
 * secrets.h は Git に入れない（.gitignore 済み）。
 */

#pragma once

// つなぐ Wi-Fi（テストのときはスマホのテザリング。2.4GHz にすること。iS110B は 5GHz に対応していない）
#define WIFI_SSID        "your-phone-hotspot"
#define WIFI_PASSPHRASE  "your-passphrase"

// サーバー（Render の Web サービスのホスト名。https:// や / は付けない）
#define API_HOST         "shikadoko-backend-qczn.onrender.com"

// サーバーの環境変数 API_KEY と同じ値（90 文字以内）
#define API_KEY          "change-me"

// カメラの ID（8 文字以内。英数字と - _ だけ）
#define DEVICE_ID        "cam01"
