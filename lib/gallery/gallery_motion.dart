import 'package:flutter/material.dart';

abstract final class GalleryMotion {
  static const instant = Duration(milliseconds: 100);
  static const fast = Duration(milliseconds: 160);
  static const normal = Duration(milliseconds: 220);
  static const medium = Duration(milliseconds: 300);
  static const slow = Duration(milliseconds: 400);

  static const standard = Curves.easeInOutCubic;
  static const emphasized = Curves.easeOutCubic;
  static const decelerate = Curves.easeOutCubic;
  static const accelerate = Curves.easeInCubic;
  static const linear = Curves.linear;
  static const curve = decelerate;

  static const micro = 2.0;
  static const small = 4.0;
  static const distance = 8.0;
  static const large = 16.0;
  static const menuDistance = 6.0;
  static const expandDistance = 6.0;
  static const menuScale = .96;
  static const pressedScale = .98;
  static const menuExitScale = .98;
  static const sheetScrim = Color(0x66000000);

  static const theme = Duration(milliseconds: 200);
  static const themeColors = Duration(milliseconds: 260);
  static const themeColorCurve = Curves.easeInOutSine;
  static const popupFast = Duration(milliseconds: 120);
  static const popupStandard = Duration(milliseconds: 180);
  static const popupContent = Duration(milliseconds: 200);
  static const popupEnter = Duration(milliseconds: 260);
  static const popupExit = popupStandard;
  static const popupResize = Duration(milliseconds: 280);
  static const popupRestore = Duration(milliseconds: 320);
  static const popupScrimEnter = fast;
  static const popupModeExit = Duration(milliseconds: 150);
  static const popupModeEnter = popupStandard;
  static const popupContentStagger = Duration(milliseconds: 16);
  static const popupMaxStagger = Duration(milliseconds: 80);
  static const popupEnterCurve = Curves.easeOutCubic;
  static const popupExitCurve = Curves.easeInCubic;
  static const popupResizeCurve = Curves.easeInOutCubic;
  static const popupScale = .985;
  static const popupEnterOffset = 18.0;
  static const popupExitOffset = 12.0;
  static const popupContentOffset = 8.0;
  static const popupModeOffset = 7.0;
  static const popupDismissRatio = .18;
  static const popupDismissMin = 96.0;
  static const popupDismissMax = 144.0;
  static const popupDismissVelocity = 900.0;
  static const popupDragFade = .22;
  static const popupFlingSampleMaxAge = Duration(milliseconds: 50);
  static const page = medium;
  static const back = Duration(milliseconds: 260);
  static const sheet = Duration(milliseconds: 320);
  static const sheetBack = feedbackIn;

  /// Exchange the two layouts while the window is still growing, not after
  /// it has already reached its final bounds.
  static double sharedDetailReveal(double progress) =>
      const Interval(.14, .75, curve: standard).transform(progress);

  // Cover the list before the detail fields appear, leaving time for the
  // moving black ticket to clear the sheet title.
  static const businessBackdrop = Interval(0, .24);
  static const businessDetail = Interval(.46, .86, curve: standard);
  static const businessGoldSweep = Duration(milliseconds: 3200);
  static const businessGoldRest = Duration(milliseconds: 4800);

  static const drawerResize = normal;
  static const railResize = medium;
  static const glanceHighlight = Duration(milliseconds: 850);
  static const menu = Duration(milliseconds: 180);
  static const menuBack = Duration(milliseconds: 140);
  static const letterRebound = menu;
  static const letterConfettiOpen = Duration(milliseconds: 560);
  static const letterConfettiClear = Duration(milliseconds: 940);
  static const letterTrain = Duration(milliseconds: 2400);
  static const letterTrainCurve = Curves.easeInOut;
  static const expand = back;
  static const collapse = normal;
  static const arrow = theme;
  static const feedbackIn = Duration(milliseconds: 240);
  static const feedbackOut = menu;
  static const updateBannerOut = instant;
  static const updateCountdown = Duration(seconds: 5);
  static const readResult = Duration(milliseconds: 560);
  static const content = fast;
  static const capsule = menu;

  /// 同级底栏切换。数值与 [theme] 相同，但从「主题局部过渡」的语义里拆出来
  /// （Motion 1.0.1 差异项 D1），改一处不会波及另一处。
  static const mainTab = Duration(milliseconds: 200);
  static const main = mainTab;

  /// 卡面左滑揭示与松手回弹（同一手势的正反向）。
  static const swipe = Duration(milliseconds: 200);

  /// 轻量局部高亮／描边（裁切框激活态），与 [menu] 同值但语义独立。
  static const highlight = Duration(milliseconds: 180);

  /// 列表项插入／移除；沿用折叠的等值档位，语义与展开收起区分。
  static const insert = back;
  static const remove = normal;
  static const removalCurve = accelerate;

  /// Reveal the confirmation content from its center during popup motion.
  static const confirmationClosedHeight = .72;

  /// Project the release a short distance before choosing a sheet stop.
  static const sheetSnapProjection = instant;
  static const sheetSnap = back;
  static const sheetSnapCurve = emphasized;

  /// 读卡示意：形变与失败徽标用项目补充值，循环进度是纯装饰。
  static const readMorph = readResult;
  static const readFailure = Duration(milliseconds: 520);
  static const readLoop = Duration(milliseconds: 2800);

  /// 读卡专用强调曲线（Motion 1.0.1 差异项 D5）：蓝本未定义
  /// `easeInOutCubicEmphasized`，读卡示意需要更早收束的进出，作为项目补充
  /// 曲线集中定义，观感与既有实现一致。
  static const readCurve = Curves.easeInOutCubicEmphasized;

  static Duration duration(BuildContext context, Duration normal) =>
      (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
      ? Duration.zero
      : normal;
}

class GalleryPressFeedback extends StatefulWidget {
  const GalleryPressFeedback({
    super.key,
    required this.enabled,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  State<GalleryPressFeedback> createState() => _GalleryPressFeedbackState();
}

class _GalleryPressFeedbackState extends State<GalleryPressFeedback> {
  int? _pointer;

  void _release(PointerEvent event) {
    if (_pointer == event.pointer) setState(() => _pointer = null);
  }

  @override
  void didUpdateWidget(GalleryPressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _pointer = null;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: !widget.enabled
        ? null
        : (event) {
            if (_pointer == null && event.buttons == 1) {
              setState(() => _pointer = event.pointer);
            }
          },
    onPointerUp: _release,
    onPointerCancel: _release,
    child: AnimatedScale(
      scale: _pointer != null && !MediaQuery.disableAnimationsOf(context)
          ? GalleryMotion.pressedScale
          : 1,
      duration: GalleryMotion.duration(context, GalleryMotion.popupFast),
      curve: GalleryMotion.decelerate,
      child: widget.child,
    ),
  );
}
