import '../protocol/felica_protocol.dart';
import '../protocol/felica_frame_evidence.dart';

/// Observed service evidence, reusable only within the same scan context.
class FelicaServiceProbe {
  const FelicaServiceProbe({
    required this.versions,
    required this.frames,
    this.error,
  });
  final List<int> versions;
  final List<FelicaFrameEvidence> frames;
  final FelicaProtocolException? error;

  // Request Service returns one entry even for a missing node (FFFF).
  // Keep the original versions for diagnostics. 0000 is a valid version.
  bool get verified =>
      error == null && versions.isNotEmpty && !versions.contains(0xFFFF);
}
