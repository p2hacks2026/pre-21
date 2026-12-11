<#
エミュレーターに GPX の点を順に送り、その道を走ったように位置を動かす (#22)。

  powershell -ExecutionPolicy Bypass -File tools\drive_sim\play_route.ps1 -Gpx tools\drive_sim\routes\r44_mid_east.gpx

点は 50m おき。-SpeedKmh の速さになるよう待ち時間を決める。
送った点の番号と時刻を -Log に書く（logcat の通知と突き合わせるため）。
#>
param(
  [Parameter(Mandatory = $true)][string]$Gpx,
  [double]$SpeedKmh = 80,
  [double]$StepM = 50,
  [string]$Adb = "adb",
  [string]$Serial = "",
  [string]$Log = ""
)
$ErrorActionPreference = "Stop"
$inv = [System.Globalization.CultureInfo]::InvariantCulture
[xml]$doc = Get-Content -Raw -Encoding UTF8 $Gpx
$pts = $doc.GetElementsByTagName("trkpt")
$waitMs = [int]($StepM / ($SpeedKmh / 3.6) * 1000)
$knots = ($SpeedKmh / 1.852).ToString("0.0", $inv)
$adbArgs = @()
if ($Serial) { $adbArgs += @("-s", $Serial) }
Write-Host "$($pts.Count) 点を $SpeedKmh km/h（$waitMs ms ごと）で再生します"
$i = 0
foreach ($p in $pts) {
  $lat = $p.GetAttribute("lat")
  $lon = $p.GetAttribute("lon")
  & $Adb @adbArgs emu geo fix $lon $lat 0 10 $knots | Out-Null
  if ($Log) { "{0:HH:mm:ss.fff}`t{1}`t{2}`t{3}" -f (Get-Date), $i, $lat, $lon | Add-Content -Encoding UTF8 $Log }
  $i++
  Start-Sleep -Milliseconds $waitMs
}
Write-Host "再生を終えました"
