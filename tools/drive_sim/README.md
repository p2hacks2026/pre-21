# エミュレーターで走行を再生する (#22)

実際に車で走らずに、走行モードの通知と画面を確かめるための道具。

- `make_routes.py`：国道44号（区域の中心をつないだ折れ線）から GPX を作る。`routes/` に出力。
  - `r44_mid_east.gpx`：中ほど（厚岸町付近）から東へ 20km
  - `r44_mid_west.gpx`：同じ地点から西へ 20km
- `play_route.ps1`：`adb emu geo fix` で GPX の点を順にエミュレーターへ送る。

アプリは `forceLocationManager: true` で GPS を直接使うので、`geo fix` の位置がそのまま届く。
通知が出ると logcat に `shikadoko alert:`（進行方向と区間）、区間を抜けると `shikadoko exit` が出る。

```powershell
python tools\drive_sim\make_routes.py
adb logcat -c
powershell -ExecutionPolicy Bypass -File tools\drive_sim\play_route.ps1 -Gpx tools\drive_sim\routes\r44_mid_east.gpx -Log east.tsv
adb logcat -d -s flutter > east_logcat.txt
```

Android Studio のエミュレーター画面（…→ Location → Routes）で GPX を読み込んで再生してもよい。

`play_route.ps1` は日本語版 Windows の PowerShell 5.1 でも読めるよう、BOM 付き UTF-8 で保存している。編集するときも BOM を消さないこと。
