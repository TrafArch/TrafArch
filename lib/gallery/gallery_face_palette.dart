part of 'gallery_app.dart';

/// Only the editor owns unfinished text and HSV coordinates. A grey or black
/// RGB value has no hue, but dragging back into color should keep the last hue.
class _FacePalette extends StatefulWidget {
  const _FacePalette({
    required super.key,
    required this.initial,
    required this.onChanged,
  });

  final Color initial;
  final ValueChanged<Color?> onChanged;

  @override
  State<_FacePalette> createState() => _FacePaletteState();
}

class _FacePaletteState extends State<_FacePalette> {
  final _hex = TextEditingController();
  final _rgb = List.generate(3, (_) => TextEditingController());
  late HSVColor _hsv;
  String? _error;
  bool _edited = false;

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(_FacePalette oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_edited && widget.initial != oldWidget.initial) _reset();
  }

  void _reset() {
    _hsv = HSVColor.fromColor(widget.initial);
    _syncFields(widget.initial);
  }

  @override
  void dispose() {
    _hex.dispose();
    for (final controller in _rgb) {
      controller.dispose();
    }
    super.dispose();
  }

  void _syncFields(Color color, {bool fromHex = false, bool fromRgb = false}) {
    if (!fromHex) _hex.text = GalleryCardFace.hex(color);
    if (!fromRgb) {
      final argb = color.toARGB32();
      for (var i = 0; i < 3; i++) {
        _rgb[i].text = '${(argb >> (16 - 8 * i)) & 255}';
      }
    }
  }

  Color? _parseRgb() {
    var rgb = 0;
    for (final input in _rgb) {
      final value = input.text.trim();
      if (!RegExp(r'^[0-9]{1,3}$').hasMatch(value)) return null;
      final channel = int.parse(value);
      if (channel > 255) return null;
      rgb = (rgb << 8) | channel;
    }
    return Color(0xff000000 | rgb);
  }

  void _input(bool hex) {
    final color = hex ? GalleryCardFace.parseHex(_hex.text) : _parseRgb();
    setState(() {
      _edited = true;
      if (color == null) {
        _error = hex ? 'HEX 需要 6 位十六进制数，例如 #3A78C2' : 'RGB 各分量请输入 0 到 255 的整数';
        return;
      }
      _error = null;
      final next = HSVColor.fromColor(color);
      _hsv = next.saturation == 0 ? next.withHue(_hsv.hue) : next;
      _syncFields(color, fromHex: hex, fromRgb: !hex);
    });
    widget.onChanged(color);
  }

  void _select(HSVColor hsv) {
    final color = hsv.toColor();
    setState(() {
      _edited = true;
      _error = null;
      _hsv = hsv;
      _syncFields(color);
    });
    widget.onChanged(color);
  }

  Widget _field(String name, TextEditingController controller) {
    final hex = name == 'HEX';
    return TextField(
      key: ValueKey('face-color-${name.toLowerCase()}'),
      controller: controller,
      keyboardType: hex ? TextInputType.text : TextInputType.number,
      textCapitalization: hex
          ? TextCapitalization.characters
          : TextCapitalization.none,
      autocorrect: false,
      enableSuggestions: false,
      selectAllOnFocus: true,
      style: GalleryTypography.field.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      textInputAction: name == 'B'
          ? TextInputAction.done
          : TextInputAction.next,
      decoration: InputDecoration(
        labelText: name,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 12,
        ),
      ),
      onChanged: (_) => _input(hex),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<GalleryTokens>()!;
    final hue = _hsv.withSaturation(1).withValue(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PaletteTrack(
          key: const ValueKey('face-color-sv'),
          height: 126,
          position: Offset(_hsv.saturation, 1 - _hsv.value),
          color: _hsv.toColor(),
          onChange: (p) =>
              _select(_hsv.withSaturation(p.dx).withValue(1 - p.dy)),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [Colors.white, hue.toColor()]),
            ),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black],
                ),
              ),
            ),
          ),
        ),
        Semantics(
          label: '色相',
          value: '${_hsv.hue.round()}°',
          increasedValue: '${(_hsv.hue.round() + 1) % 360}°',
          decreasedValue: '${(_hsv.hue.round() - 1) % 360}°',
          onIncrease: () => _select(_hsv.withHue((_hsv.hue + 1) % 360)),
          onDecrease: () => _select(_hsv.withHue((_hsv.hue - 1) % 360)),
          child: _PaletteTrack(
            key: const ValueKey('face-color-hue'),
            height: 46,
            position: Offset(_hsv.hue / 360, .5),
            color: hue.toColor(),
            onChange: (p) => _select(_hsv.withHue(p.dx * 360)),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(7)),
                  gradient: LinearGradient(
                    colors: [
                      Color(0xffff0000),
                      Color(0xffffff00),
                      Color(0xff00ff00),
                      Color(0xff00ffff),
                      Color(0xff0000ff),
                      Color(0xffff00ff),
                      Color(0xffff0000),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) {
            final hex = _field('HEX', _hex);
            final rgb = Row(
              children: [
                for (var i = 0; i < 3; i++) ...[
                  if (i != 0) const SizedBox(width: 8),
                  Expanded(child: _field('RGB'[i], _rgb[i])),
                ],
              ],
            );
            if (constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(306)) {
              return Column(children: [hex, const SizedBox(height: 14), rgb]);
            }
            return Row(
              children: [
                Expanded(flex: 7, child: hex),
                const SizedBox(width: 8),
                Expanded(flex: 12, child: rgb),
              ],
            );
          },
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 6),
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: GalleryTypography.caption.copyWith(color: t.danger),
            ),
          ),
        ],
      ],
    );
  }
}

class _PaletteTrack extends StatelessWidget {
  const _PaletteTrack({
    required super.key,
    required this.height,
    required this.position,
    required this.color,
    required this.onChange,
    required this.child,
  });

  final double height;
  final Offset position;
  final Color color;
  final ValueChanged<Offset> onChange;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        void change(Offset p) {
          if (width <= 0) return;
          onChange(
            Offset((p.dx / width).clamp(0, 1), (p.dy / height).clamp(0, 1)),
          );
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapUp: (event) => change(event.localPosition),
          onPanStart: (event) => change(event.localPosition),
          onPanUpdate: (event) => change(event.localPosition),
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              ClipRRect(borderRadius: BorderRadius.circular(14), child: child),
              Positioned(
                left: position.dx * width - 10,
                top: position.dy * height - 10,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                      border: Border.all(color: Colors.white, width: 2.5),
                      boxShadow: const [
                        BoxShadow(color: Colors.black45, blurRadius: 4),
                      ],
                    ),
                    child: const SizedBox.square(dimension: 20),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
