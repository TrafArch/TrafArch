part of 'gallery_app.dart';

/// The annual ticket keeps its light and dark artwork independent of the
/// surrounding application palette.
enum _AnnualTicketPalette {
  light(
    'assets/gallery/annual-ticket-day.svg',
    0xffd7e9fc,
    0xfff9fcff,
    0xff40668d,
    0xff1c2a3d,
    0xff52667a,
    0xffdce7f1,
    0xffe4ebf2,
    0xffbdcbda,
    0xfff3f7fb,
  ),
  dark(
    'assets/gallery/annual-ticket-night.svg',
    0xff223a56,
    0xff202b37,
    0xffc6e2ff,
    0xffeef2f6,
    0xffb1bcc7,
    0xff354354,
    0xff303e4f,
    0xff465b71,
    0xff151e28,
  );

  const _AnnualTicketPalette(
    this.artAsset,
    this._sky,
    this._paper,
    this._title,
    this._ink,
    this._muted,
    this._border,
    this._split,
    this._dotted,
    this._canvas,
  );

  final String artAsset;
  final int _sky,
      _paper,
      _title,
      _ink,
      _muted,
      _border,
      _split,
      _dotted,
      _canvas;

  Color get sky => Color(_sky);
  Color get title => Color(_title);
  Color get paper => Color(_paper);
  Color get ink => Color(_ink);
  Color get muted => Color(_muted);
  Color get border => Color(_border);
  Color get split => Color(_split);
  Color get dotted => Color(_dotted);
  Color get canvas => Color(_canvas);
}
