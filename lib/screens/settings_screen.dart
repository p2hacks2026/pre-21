import 'package:flutter/material.dart';

import '../services/drive_monitor.dart';
import '../services/notify_sound.dart';
import '../services/risk_engine.dart';
import '../services/settings_store.dart';
import '../services/weather_preview.dart';
import '../ui/glyphs.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'help_screen.dart';
import 'sources_screen.dart';

/// 設定画面：表示モード、通知距離 (F2)、通知の間隔、通知音とテスト通知 (#42)、データの出典 (N6)。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static String _description(double km) => switch (km) {
        <= 1 => '区域の手前で知らせます',
        <= 5 => '余裕をもって知らせます（おすすめ）',
        _ => '早めに知らせます',
      };

  static String _intervalTitle(int min) => min == 0 ? '制限なし' : '最短 $min分ごと';

  static String _intervalDescription(int min) => switch (min) {
        0 => '危険区間に近づくたびに知らせます',
        SettingsStore.defaultIntervalMin => '鳴りすぎを防ぎます（おすすめ）',
        < SettingsStore.defaultIntervalMin => '短い間隔で知らせます',
        _ => '通知を少なめにします',
      };

  late final TextEditingController _custom;
  late bool _customSelected;
  String? _customError;

  SettingsStore get _s => widget.monitor.settings;

  @override
  void initState() {
    super.initState();
    _customSelected = !_s.isPreset;
    _custom = TextEditingController(
      text: _customSelected ? _s.notifyDistanceKm.toString() : '',
    );
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _applyCustom() {
    final km = SettingsStore.parseKm(_custom.text);
    setState(() {
      _customError = km == null
          ? '${SettingsStore.minKm}〜${SettingsStore.maxKm.toInt()}km の数値を入力してください'
          : null;
    });
    if (km != null) _s.setNotifyDistanceKm(km);
  }

  /// テスト通知の待ち時間中は、ボタンを押せなくする。
  bool _testing = false;

  /// 走行中と同じ設定でテスト通知を出す。[delay] があれば、その間に画面を消して確かめられる。
  Future<void> _testNotification({Duration delay = Duration.zero}) async {
    final alerts = widget.monitor.alerts;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!await alerts.requestPermission()) {
      messenger?.showSnackBar(const SnackBar(
        content: Text('通知が許可されていません。端末の設定で「しかどこ」の通知を許可してください。'),
      ));
      return;
    }
    if (!mounted) return;
    if (delay > Duration.zero) {
      setState(() => _testing = true);
      messenger?.showSnackBar(SnackBar(
        content: Text('${delay.inSeconds}秒後に通知します。いまのうちに画面を消してください。'),
        duration: delay,
      ));
      await Future<void>.delayed(delay);
      if (mounted) setState(() => _testing = false);
    }
    await alerts.test();
  }

  void _selectPreset(double km) {
    setState(() {
      _customSelected = false;
      _customError = null;
    });
    _s.setNotifyDistanceKm(km);
  }

  void _selectCustom() {
    setState(() => _customSelected = true);
    if (_custom.text.isEmpty) _custom.text = _s.notifyDistanceKm.toString();
    _applyCustom();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_s, widget.monitor.weatherPreview, widget.monitor.cautionPreview]),
      builder: (context, _) {
        final c = context.shika;
        final current = _s.notifyDistanceKm;
        // ホームのボタンで別の距離を選んだら、自由入力の選択は外れたものとして表示する
        final custom = _customSelected &&
            (_customError != null || SettingsStore.parseKm(_custom.text) == current);
        // 横向きは左右に SafeArea の余白がつくので、画面内の余白を少し詰める（#48）
        final side = MediaQuery.orientationOf(context) == Orientation.landscape ? 16.0 : 20.0;
        return ListView(
          padding: EdgeInsets.fromLTRB(side, 23, side, 18),
          children: [
            const PageTitle('設定', subtitle: '表示と通知を変更できます'),
            const SizedBox(height: 24),
            const SectionTitle('表示モード', glyph: GlyphName.appearance),
            OutlinedCard(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(
                  child: _ThemeOption(
                    label: 'ライト',
                    glyph: GlyphName.sun,
                    selected: !_s.darkTheme,
                    onTap: () => _s.setDarkTheme(false),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ThemeOption(
                    label: 'ダーク',
                    glyph: GlyphName.moon,
                    selected: _s.darkTheme,
                    onTap: () => _s.setDarkTheme(true),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 28),
            const SectionTitle('通知距離', glyph: GlyphName.bell),
            OutlinedCard(
              child: Column(children: [
                for (final (i, km) in SettingsStore.presetsKm.indexed)
                  _RadioRow(
                    first: i == 0,
                    selected: !custom && current == km,
                    title: '${formatKm(km)}前',
                    description: _description(km),
                    onTap: () => _selectPreset(km),
                  ),
                _RadioRow(
                  first: false,
                  selected: custom,
                  title: '距離を入力',
                  description: '${SettingsStore.minKm}〜${SettingsStore.maxKm.toInt()}km の間で指定できます',
                  onTap: _selectCustom,
                ),
                if (custom)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(48, 0, 16, 14),
                    child: TextField(
                      controller: _custom,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        suffixText: 'km',
                        errorText: _customError,
                        helperText: '現在：${formatKm(current)}',
                      ),
                      onChanged: (_) => _applyCustom(),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 28),
            const SectionTitle('通知の間隔', glyph: GlyphName.clock),
            OutlinedCard(
              child: Column(children: [
                for (final (i, min) in SettingsStore.intervalPresetsMin.indexed)
                  _RadioRow(
                    first: i == 0,
                    selected: _s.alertIntervalMin == min,
                    title: _intervalTitle(min),
                    description: _intervalDescription(min),
                    onTap: () => _s.setAlertIntervalMin(min),
                  ),
              ]),
            ),
            _Note(
              '続いている危険区域は1つの区間にまとめて1回だけ知らせます。'
              '前回より危険度が高い区間の手前2kmまで来たときは、間隔を待たずに知らせます。',
            ),
            const SizedBox(height: 12),
            OutlinedCard(
              child: _SwitchRow(
                title: '危険区間を抜けたら知らせる',
                description: '音は鳴らさず、通知だけを出します',
                value: _s.notifyOnExit,
                onChanged: _s.setNotifyOnExit,
              ),
            ),
            const SizedBox(height: 28),
            const SectionTitle('通知音', glyph: GlyphName.speaker),
            OutlinedCard(
              child: Column(children: [
                _SwitchRow(
                  title: '通知音を鳴らす',
                  description: _s.notifySound
                      ? '危険区域に近づくと、音と距離の読み上げ、バイブレーションで知らせます'
                      : '音も読み上げもせず、通知とバイブレーションだけを出します',
                  value: _s.notifySound,
                  onChanged: _s.setNotifySound,
                ),
                Divider(height: 1, color: c.edge),
                _SoundStatusRow(enabled: _s.notifySound, sound: widget.monitor.alerts.customSound),
              ]),
            ),
            const SizedBox(height: 12),
            PillButton(
              label: '通知のテスト再生',
              glyph: GlyphName.play,
              onPressed: _testing ? null : () => _testNotification(),
            ),
            const SizedBox(height: 8),
            PillButton(
              label: _testing ? '5秒後に通知します…' : '5秒後にテスト（画面を消して確認）',
              glyph: GlyphName.clock,
              onPressed: _testing ? null : () => _testNotification(delay: const Duration(seconds: 5)),
            ),
            _Note(
              '走行中は画面を消しても、危険度が平均の${RiskEngine.alertAt.toStringAsFixed(0)}倍以上の区域に近づくと通知で知らせます。'
              'テストは走行中と同じ音・同じ通知の設定で鳴り、続けて距離の読み上げ（例：およそ 500メートル先）が流れます。'
              'マナーモードや端末の通知の設定で音が出ないことがあります。',
            ),
            if (weatherPreviewEnabled) ...[
              const SizedBox(height: 28),
              _WeatherPreviewPicker(preview: widget.monitor.weatherPreview),
              const SizedBox(height: 28),
              _CautionPreviewPicker(preview: widget.monitor.cautionPreview),
            ],
            const SizedBox(height: 28),
            OutlinedCard(
              child: Column(children: [
                _LinkRow(
                  icon: Glyph(GlyphName.info, size: 20, color: c.muted),
                  title: '危険度の決め方',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => HelpScreen(data: widget.monitor.data)),
                  ),
                ),
                Divider(height: 1, color: c.edge),
                _LinkRow(
                  icon: Icon(Icons.source_outlined, size: 20, color: c.muted),
                  title: 'データの出典',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SourcesScreen(isSample: widget.monitor.data.isSample),
                    ),
                  ),
                ),
              ]),
            ),
          ],
        );
      },
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Glyph(GlyphName.info, size: 18, color: c.muted),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 13, height: 1.65, color: c.muted)),
          ),
        ],
      ),
    );
  }
}

/// いま通知で鳴る音（独自の音声・端末の標準の音・鳴らさない）を表示する（#42）。
class _SoundStatusRow extends StatelessWidget {
  const _SoundStatusRow({required this.enabled, required this.sound});

  final bool enabled;
  final NotifySound? sound;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final s = sound;
    final (title, detail) = switch ((enabled, s)) {
      (false, _) => ('鳴らさない', '通知音はオフです'),
      (true, null) => ('端末の標準の通知音', '${NotifySound.assetDir} に音声ファイルを置くと、独自の音声に変えられます'),
      (true, final s?) => ('独自の音声：${s.fileName}', '${NotifySound.assetDir} の音声ファイルで鳴らします'),
    };
    return Semantics(
      label: 'いまの通知音：$title',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(children: [
          Glyph(enabled ? GlyphName.speaker : GlyphName.bell, size: 20, color: enabled ? c.lime : c.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('いまの通知音', style: TextStyle(fontSize: 12, color: c.muted)),
                const SizedBox(height: 2),
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(detail, style: TextStyle(fontSize: 13, height: 1.5, color: c.muted)),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.description,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return MergeSemantics(
      child: InkWell(
        onTap: () => onChanged(!value),
        child: Container(
          constraints: const BoxConstraints(minHeight: 72),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(description, style: TextStyle(fontSize: 13, color: c.muted)),
                ],
              ),
            ),
            Switch(value: value, onChanged: onChanged, activeTrackColor: c.lime),
          ]),
        ),
      ),
    );
  }
}

class _ThemeOption extends StatelessWidget {
  const _ThemeOption({
    required this.label,
    required this.glyph,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final GlyphName glyph;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final fg = selected ? c.selectedFg : c.muted;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? c.selectedBg : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: SizedBox(
            height: 72,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Glyph(glyph, size: 23, color: fg),
                const SizedBox(height: 6),
                Text(label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioRow extends StatelessWidget {
  const _RadioRow({
    required this.first,
    required this.selected,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final bool first;
  final bool selected;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: Material(
        color: selected ? c.rowSelected : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: first ? null : BoxDecoration(border: Border(top: BorderSide(color: c.edge))),
            child: Row(children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: selected ? c.lime : c.edge),
                ),
                alignment: Alignment.center,
                child: selected
                    ? Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: c.lime),
                      )
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(description, style: TextStyle(fontSize: 13, color: c.muted)),
                  ],
                ),
              ),
              if (selected) Glyph(GlyphName.check, size: 19, color: c.lime),
            ]),
          ),
        ),
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({required this.icon, required this.title, required this.onTap});

  final Widget icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(children: [
            icon,
            const SizedBox(width: 12),
            Expanded(
              child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
            Icon(Icons.chevron_right, color: context.shika.muted),
          ]),
        ),
      );
}

/// 開発用：ホームの天気カードの見た目を、天気ごとに確かめる（#41）。リリースビルドでは出さない。
class _WeatherPreviewPicker extends StatelessWidget {
  const _WeatherPreviewPicker({required this.preview});

  final ValueNotifier<WeatherPreset?> preview;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final current = preview.value;
    Widget chip(String label, WeatherPreset? value) => ChoiceChip(
          label: Text(label),
          selected: current == value,
          showCheckmark: false,
          onSelected: (_) => preview.value = value,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('開発用：天気の表示を試す', glyph: GlyphName.sun),
        OutlinedCard(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              chip('実際の天気', null),
              for (final p in WeatherPreset.values) chip(p.label, p),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text(
            'ホームの天気カードだけを切り替えます（危険度の判定には使いません）。'
            'ホームの天気カードを長押ししても順に切り替わります。',
            style: TextStyle(fontSize: 13, height: 1.65, color: c.muted),
          ),
        ),
      ],
    );
  }
}

/// 開発用：ホームの「今日の注意度」カードの見た目を、段階ごとに確かめる。リリースビルドでは出さない。
class _CautionPreviewPicker extends StatelessWidget {
  const _CautionPreviewPicker({required this.preview});

  final ValueNotifier<CautionLevel?> preview;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final current = preview.value;
    Widget chip(String label, CautionLevel? value) => ChoiceChip(
          label: Text(label),
          selected: current == value,
          showCheckmark: false,
          onSelected: (_) => preview.value = value,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('開発用：注意度の表示を試す', glyph: GlyphName.warning),
        OutlinedCard(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              chip('実際の判定', null),
              for (final l in CautionLevel.values) chip(l.label, l),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text(
            'ホームの「今日の注意度」カードだけを切り替えます（危険度の判定には使いません）。'
            'ホームの注意度カードを長押ししても順に切り替わります。',
            style: TextStyle(fontSize: 13, height: 1.65, color: c.muted),
          ),
        ),
      ],
    );
  }
}
