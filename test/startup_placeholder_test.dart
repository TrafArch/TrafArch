import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/startup_placeholder.dart';

void main() {
  testWidgets('用可见内容替换占位的这一帧已提交给引擎', (tester) async {
    final binding = tester.binding..resetFirstFrameSent();
    await tester.pumpWidget(const StartupPlaceholder());
    expect(binding.sendFramesToEngine, isFalse);
    bool? sent;
    binding.addPostFrameCallback((_) => sent = binding.sendFramesToEngine);
    await tester.pumpWidget(const SizedBox.expand());
    expect(sent, isTrue);
    // After a real submission a later deferral has no effect. This catches
    // releases during finalizeTree that only look successful post-frame.
    binding.deferFirstFrame();
    try {
      expect(binding.sendFramesToEngine, isTrue);
    } finally {
      binding.allowFirstFrame();
    }
  });

  testWidgets('连续等待、跨父节点重挂和卸载只释放占位自己持有的延迟', (tester) async {
    final binding = tester.binding..resetFirstFrameSent();
    final key = GlobalKey();
    await tester.pumpWidget(const StartupPlaceholder());
    await tester.pumpWidget(Center(child: StartupPlaceholder(key: key)));
    expect(binding.sendFramesToEngine, isFalse);
    await tester.pumpWidget(Align(child: StartupPlaceholder(key: key)));
    expect(binding.sendFramesToEngine, isFalse);
    binding.deferFirstFrame();
    try {
      await tester.pumpWidget(const SizedBox());
      expect(binding.sendFramesToEngine, isFalse);
    } finally {
      binding.allowFirstFrame();
    }
    expect(binding.sendFramesToEngine, isTrue);
  });
}
