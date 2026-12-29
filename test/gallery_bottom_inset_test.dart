import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_layout.dart';

void main() {
  test('底部安全区取 viewPadding、padding 与手势区的较大值，并扣除键盘', () {
    expect(
      galleryBottomSafeInset(
        const MediaQueryData(viewPadding: EdgeInsets.only(bottom: 48)),
      ),
      48,
    );
    expect(
      galleryBottomSafeInset(
        const MediaQueryData(
          padding: EdgeInsets.only(bottom: 24),
          viewPadding: EdgeInsets.only(bottom: 24),
        ),
      ),
      24,
    );
    expect(
      galleryBottomSafeInset(
        const MediaQueryData(
          viewPadding: EdgeInsets.only(bottom: 24),
          systemGestureInsets: EdgeInsets.only(bottom: 40),
        ),
      ),
      40,
    );
    expect(
      galleryBottomSafeInset(
        const MediaQueryData(
          viewPadding: EdgeInsets.only(bottom: 48),
          viewInsets: EdgeInsets.only(bottom: 300),
        ),
      ),
      0,
    );
    expect(
      galleryBottomSafeInset(
        const MediaQueryData(viewPadding: EdgeInsets.only(bottom: 24)),
        reportedBottom: 36,
      ),
      36,
    );
  });
}
