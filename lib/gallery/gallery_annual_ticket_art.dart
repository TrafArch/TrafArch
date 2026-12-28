part of 'gallery_app.dart';

/// The annual ticket uses the two palettes of the approved HTML mock-up.
/// These are local to the ticket and do not change the surrounding app theme.
enum _AnnualTicketPalette {
  light(
    0xffd7e9fc,
    0xffeaf5ff,
    0xffaac9e2,
    0xffc3dbee,
    0xff7396b8,
    0xfff9fcff,
    0xff40668d,
    0xff268d95,
    0xff344e6b,
    0xffffffff,
    0xffe2f4ff,
    0xff2d537c,
    0xffffffff,
    0xff1c2a3d,
    0xff52667a,
    0xffdce7f1,
    0xffe4ebf2,
    0xffbdcbda,
    0xfff3f7fb,
  ),
  dark(
    0xff223a56,
    0xff2f4a66,
    0xff345777,
    0xff416285,
    0xff5c80a0,
    0xffd2e3f3,
    0xff193955,
    0xff2a9a99,
    0xff102a40,
    0xff6685a2,
    0xffffe3ad,
    0xffc6e2ff,
    0xff202b37,
    0xffeef2f6,
    0xffb1bcc7,
    0xff354354,
    0xff303e4f,
    0xff465b71,
    0xff151e28,
  );

  const _AnnualTicketPalette(
    this._sky,
    this._haze,
    this.city,
    this.city2,
    this.bridge,
    this.car,
    this.glass,
    this.stripe,
    this.wheel,
    this.cloud,
    this.sunMoon,
    this._title,
    this._paper,
    this._ink,
    this._muted,
    this._border,
    this._split,
    this._dotted,
    this._canvas,
  );

  final int _sky,
      _haze,
      _title,
      _paper,
      _ink,
      _muted,
      _border,
      _split,
      _dotted,
      _canvas;
  final int city, city2, bridge, car, glass, stripe, wheel, cloud, sunMoon;

  Color get sky => Color(_sky);
  Color get haze => Color(_haze);
  Color get title => Color(_title);
  Color get paper => Color(_paper);
  Color get ink => Color(_ink);
  Color get muted => Color(_muted);
  Color get border => Color(_border);
  Color get split => Color(_split);
  Color get dotted => Color(_dotted);
  Color get canvas => Color(_canvas);

  static final _scenes = <(_AnnualTicketPalette, bool?), String>{};

  // The skyline can open with the page. Only a completed report identifies
  // which vehicle should be on the bridge.
  String scene({required bool? bus}) =>
      _scenes.putIfAbsent((this, bus), () => _buildScene(bus));

  String _buildScene(bool? bus) {
    String hex(int color) =>
        '#${(color & 0xffffff).toRadixString(16).padLeft(6, '0')}';
    String rect(num x, num y, num w, num h, int color) =>
        '<rect x="$x" y="$y" width="$w" height="$h" fill="${hex(color)}"/>';
    String carriage(int x, {bool nose = false}) =>
        '<g transform="translate($x 0)">'
        '<rect x="6" y="88" width="39" height="4" rx="1.5" fill="${hex(bridge)}"/>'
        '<rect x="49" y="88" width="17" height="4" rx="1" fill="${hex(bridge)}"/>'
        '<path d="${nose ? 'M0 92H66Q74 92 79 97L88 109Q90 116 84 117H0Z' : 'M0 92H83V117H0Z'}" fill="${hex(car)}" stroke="${hex(bridge)}" stroke-width=".7"/>'
        '<path d="${nose ? 'M0 110H84L86 113H0Z' : 'M0 110H83V113H0Z'}" fill="${hex(stripe)}"/>'
        '<rect x="3" y="96" width="63" height="10" rx="2" fill="${hex(glass)}"/>'
        '${[8, 34, 58].map((pos) => '<g transform="translate($pos 0)">'
            '<rect y="95" width="9" height="20.5" rx=".8" fill="${hex(car)}" stroke="${hex(bridge)}" stroke-width=".5"/>'
            '<rect y="97" x="1" width="7" height="9" rx="1.3" fill="${hex(glass)}"/>'
            '<path d="M4.5 96v20" stroke="${hex(bridge)}" stroke-width=".65"/>'
            '${rect(0, 110, 9, 3, stripe)}</g>').join()}'
        '<path d="M25 96v10m25-10v10" stroke="${hex(car)}" stroke-width="1.4"/>'
        '<path d="M22 97l-4 7m6-7-4 7m27-7-4 7m10-7-4 7" stroke="#fff" opacity=".25" stroke-width="1.1"/>'
        '${nose ? '<path d="M69 96H77L85 106H74Z" fill="${hex(glass)}"/><path d="M74 98l6 7" stroke="#fff" opacity=".5"/><circle cx="83" cy="113.6" r="1.4" fill="#ffe6a9"/>' : '<rect x="71" y="96" width="9" height="10" rx="2" fill="${hex(glass)}"/>'}'
        '<path d="M6 118H74" stroke="${hex(wheel)}" stroke-width="3"/>'
        '<circle cx="12" cy="119" r="3" fill="${hex(wheel)}"/>'
        '<circle cx="65" cy="119" r="3" fill="${hex(wheel)}"/></g>';
    final vehicle = bus == null
        ? ''
        : bus
        ? '<g>${rect(0, 116, 354, 9, bridge)}'
              '<rect x="133" y="80" width="72" height="6" rx="2" fill="${hex(bridge)}"/>'
              '<path d="M105 84h126q8 0 9 9l3 20q0 5-5 5H105q-5 0-5-6V90q0-6 5-6" fill="${hex(car)}" stroke="${hex(bridge)}"/>'
              '<path d="M101 108h140v6H101z" fill="${hex(stripe)}"/>'
              '<path d="M105 88h127q4 0 5 7l1 8H105z" fill="${hex(glass)}"/>'
              '<path d="M123 88v15m22-15v15m12-15v15m22-15v15m19-15v15m20-15v15" stroke="${hex(car)}" stroke-width="1.8"/>'
              '${[146, 207].map((x) => '<rect x="$x" y="88" width="11" height="28" rx="1.5" fill="${hex(glass)}" stroke="${hex(car)}"/>').join()}'
              '${[125, 194].map((x) => '<circle cx="$x" cy="116" r="7" fill="${hex(wheel)}"/><circle cx="$x" cy="116" r="3" fill="${hex(bridge)}"/>').join()}</g>'
        : '${rect(-5, 96, 237, 18, wheel)}${[-26, 59, 144].map((x) => carriage(x)).join()}${carriage(229, nose: true)}';
    const blocks = [
      (0, 76, 21, 31),
      (23, 68, 9, 40),
      (34, 81, 26, 20),
      (63, 72, 17, 38),
      (84, 65, 11, 40),
      (101, 78, 16, 32),
      (119, 70, 11, 32),
      (133, 60, 19, 42),
      (156, 78, 25, 30),
      (185, 51, 17, 56),
      (207, 68, 21, 35),
      (231, 58, 11, 49),
      (246, 42, 12, 67),
      (262, 57, 13, 44),
      (282, 56, 19, 52),
      (303, 49, 10, 56),
      (316, 69, 13, 33),
      (334, 40, 20, 69),
    ];
    final art =
        StringBuffer(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 350 149">',
          )
          ..write('<circle cx="266" cy="39" r="24" fill="${hex(sunMoon)}"/>')
          ..write(
            '<path d="M152 45h34q2-7 11-5 9-16 24 2 8 0 9 3zM287 23h49q-1-5-9-4-9-11-18 1-8-1-11 3Z" fill="${hex(cloud)}" opacity=".72"/>',
          )
          ..write(
            '<path d="M0 88Q43 79 78 88T155 76Q212 49 280 76T350 66V136H0Z" fill="${hex(city2)}"/>',
          );
    for (final (i, (x, y, w, h)) in blocks.indexed) {
      art
        ..write(rect(x, y, w, h, i % 3 == 0 ? city : city2))
        ..write(
          '<path stroke="${hex(_haze)}" stroke-width="1.8" opacity=".46" d="M${x + 4} ${y + 4}v${h - 7}m4 0v-${h - 8}"/>',
        );
    }
    art
      ..write(
        '<g fill="${hex(city)}"><path d="M211 97V49l7-15 7 15v48ZM246 96l2-65 11-12 4 77zm45 0 3-62 7-9 3 71zm32 0 4-79 11 30v49z"/><path d="M270 95l6-54h4l7 54Z"/><circle cx="278" cy="45" r="7"/><circle cx="278" cy="69" r="11"/><path d="M278 45V15" stroke="${hex(city)}" stroke-width="2.3"/></g>',
      )
      ..write(
        '<path d="M218 40v31m34-37v34m47-35v46m31-48v33" stroke="${hex(_haze)}" stroke-width="1.1"/>',
      )
      ..write(
        '<path d="M214 22q4-1 6 2 1-4 6-4m-33 11q2-1 4 1 1-2 4-3" fill="none" stroke="${hex(bridge)}" stroke-width="1.4" stroke-linecap="round"/>',
      )
      ..write(
        '<path d="M0 82q26-8 35 8 29-15 52 4 35-21 69 2 43-17 82 1 25-8 42 2 20-12 42-6 24-18 37-3v38H0Z" fill="${hex(bridge)}" opacity=".54"/>',
      )
      ..write('<path d="M0 86h350" stroke="${hex(bridge)}" stroke-width=".7"/>')
      ..write(
        '<path d="M43 120V81h19m257 39V79h-19" stroke="${hex(bridge)}" fill="none" stroke-width="2.2"/><path d="M43 86l8-5m268 5-9-7" stroke="${hex(bridge)}" fill="none" stroke-width="1.1"/>',
      )
      ..write(vehicle)
      ..write(rect(0, 125, 350, 24, city2))
      ..write(
        '<path fill="${hex(_haze)}" opacity=".9" d="M0 140q45-10 90 0 59 10 122-2 55-10 138 1v11H0Z"/>',
      )
      ..write(
        '<path d="M0 128h350" stroke="${hex(bridge)}" stroke-width="8"/><path d="M0 123h350" stroke="${hex(wheel)}" stroke-width="2"/><path d="M0 126h350" stroke="${hex(car)}" stroke-width="1" opacity=".8"/>',
      );
    for (final x in [42, 170, 300]) {
      art.write(
        '<g transform="translate($x 132)"><path d="M-18 0H18L6 7V19H-6V7Z" fill="${hex(bridge)}"/><path d="M-18 0h36l-6 3h-24z" fill="${hex(wheel)}" opacity=".36"/></g>',
      );
    }
    return (art..write('</svg>')).toString();
  }
}
