import 'dart:async';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_libs/mpv_libs.dart';

import 'test_utils.dart';

const kAudioPcm = 'audio-pcm';
const kAudioFft = 'audio-fft';
const kPlotRate = '8000';
// 1024-sample RDFT at audio-plot-rate -> N/2 + 1.
const kFftBins = 513;
const kPcmMax = 2048;
const kPlotUserdata = 7;
const kPlotJsonUserdata = 8;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('audio plot: pcm/fft subscribe, unsubscribe, resubscribe', (tester) async {
    mpvInit(mpvOpen());

    final handle = mpvCreate();
    addTearDown(() => mpvDestroy(handle));

    expect(mpvSetOption(handle, 'vo', 'null'), 0);
    expect(mpvSetOption(handle, 'ao', 'null'), 0);
    expect(mpvSetOption(handle, 'audio-plot-rate', kPlotRate), 0);
    expect(mpvInitialize(handle), 0);
    expect(mpvObserveProperty(handle, kAudioPcm, kFormatNode, kPlotUserdata), 0);
    expect(mpvObserveProperty(handle, kAudioFft, kFormatNode, kPlotUserdata), 0);
    expect(mpvObserveProperty(handle, kAudioFft, kFormatString, kPlotJsonUserdata), 0);
    expect(mpvCommand(handle, 'loadfile $kTestUrl replace'), 0);

    // Fires on every non-silent audio-pcm update (resampled mono samples).
    final onPcm = expectAsync1(
      (int count) {
        expect(count, inInclusiveRange(1, kPcmMax));
      },
      count: 1,
      max: -1,
    );
    // Fires on every non-zero audio-fft update (magnitudes, same stream).
    final onFft = expectAsync1(
      (int count) {
        expect(count, kFftBins);
      },
      count: 1,
      max: -1,
    );
    // Fires on every audio-fft update arriving as a JSON string.
    final onJsonFft = expectAsync1(
      (int count) {
        expect(count, kFftBins);
      },
      count: 1,
      max: -1,
    );

    int pcmEvents = 0;
    int fftEvents = 0;

    double peakOf(MpvNodeList list) {
      var peak = 0.0;
      for (var i = 0; i < list.num; i++) {
        final value = (list.values + i).ref.u.double_;
        expect(value.isNaN, isFalse, reason: 'NaN at [$i]');
        if (value.abs() > peak) {
          peak = value.abs();
        }
      }
      return peak;
    }

    final timer = Timer.periodic(Duration.zero, (_) {
      final eventRef = mpvWaitEvent(handle, 0);
      final event = eventRef.ref;
      if (event.id == kEventPropertyChange && event.data.address != 0) {
        final prop = event.data.cast<MpvEventProperty>().ref;
        final name = prop.name.toDartString();
        if (prop.format == kFormatNode && prop.data.address != 0 && (name == kAudioPcm || name == kAudioFft)) {
          final node = prop.data.cast<MpvNode>().ref;
          if (node.format != kFormatNodeArray) {
            return;
          }
          final list = node.u.list.ref;
          if (peakOf(list) == 0) {
            return;
          }
          print('mpv: $name count=${list.num}');
          if (name == kAudioPcm) {
            pcmEvents++;
            onPcm(list.num);
          } else {
            fftEvents++;
            onFft(list.num);
          }
        } else if (prop.format == kFormatString && name == kAudioFft && prop.data.address != 0) {
          final raw = prop.data.cast<Pointer<Utf8>>().value.toDartString();
          final bins = jsonDecode(raw) as List<dynamic>;
          print('mpv: $name json bins=${bins.length}');
          onJsonFft(bins.length);
        }
      }
    });

    // The pump must stop even when an expect above throws; otherwise the
    // periodic timer keeps the test process alive and the CI step hangs.
    try {
      await Future<void>.delayed(const Duration(seconds: 10));

      // Unsubscribe: node events must stop.
      expect(mpvUnobserveProperty(handle, kPlotUserdata), 2);
      final quietPcm = pcmEvents;
      final quietFft = fftEvents;
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(pcmEvents, quietPcm, reason: 'audio-pcm fired after unobserve');
      expect(fftEvents, quietFft, reason: 'audio-fft fired after unobserve');

      // Resubscribe: fresh updates must resume on the same stream.
      expect(mpvObserveProperty(handle, kAudioPcm, kFormatNode, kPlotUserdata), 0);
      expect(mpvObserveProperty(handle, kAudioFft, kFormatNode, kPlotUserdata), 0);
      await Future<void>.delayed(const Duration(seconds: 10));
      expect(pcmEvents, greaterThan(quietPcm), reason: 'no audio-pcm update after resubscribe');
      expect(fftEvents, greaterThan(quietFft), reason: 'no audio-fft update after resubscribe');
    } finally {
      timer.cancel();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
