/*
 * SubCore1.ino  -- SubCore 1 用スケッチ
 *
 * 役割:
 *   - GNSS で測位し、1 秒ごとに結果を MainCore へ送る
 *
 * 書き込み: ツール > Core: "SubCore 1" を選んで書き込むこと
 */

#if (SUBCORE != 1)
#error "Core selection is wrong!! SubCore 1 を選んでください"
#endif

#include <MP.h>
#include <GNSS.h>

#define MSGID_GNSS 10  // MainCore 側と合わせること

// ---- MainCore と共有する測位データ (shika_camera.ino と同一定義にすること) ----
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

static SpGnss Gnss;
static GnssPacket packet;  // MainCore へはこのアドレスを渡す

void setup() {
  memset(&packet, 0, sizeof(packet));

  MP.begin();  // MainCore に起動完了を通知

  Gnss.begin();
  Gnss.select(GPS);
  Gnss.select(QZ_L1CA);   // みちびき
  Gnss.select(QZ_L1S);    // みちびき SLAS
  Gnss.start(COLD_START);
}

void loop() {
  // 測位結果の更新を待つ (約 1 秒周期)
  if (!Gnss.waitUpdate(-1)) return;

  SpNavData nav;
  Gnss.getNavData(&nav);

  // MainCore がまだ前回分を読んでいなければ今回分は捨てる
  if (packet.status != 0) return;

  switch (nav.posFixMode) {
    case Fix2D: packet.fix = 1; break;
    case Fix3D: packet.fix = 2; break;
    default:    packet.fix = 0; break;
  }
  if (!nav.posDataExist) packet.fix = 0;

  packet.numSat     = nav.numSatellites;
  packet.numSatCalc = nav.numSatellitesCalcPos;
  packet.latitude   = nav.latitude;
  packet.longitude  = nav.longitude;
  packet.altitude   = nav.altitude;
  packet.year       = nav.time.year;
  packet.month      = nav.time.month;
  packet.day        = nav.time.day;
  packet.hour       = nav.time.hour;
  packet.minute     = nav.time.minute;
  packet.sec        = nav.time.sec;

  packet.status = 1;
  MP.Send(MSGID_GNSS, &packet);
}
