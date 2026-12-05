

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foldable/foldable.dart';

const StandardMethodCodec codec = StandardMethodCodec();

Map<String, Object?> payload({
  required bool isFoldable,
  String status = 'partiallyOpen',
  Object? angle = 97.4,
  int? sequence,
  List<Object?> regions = const <Object?>[],
}) => <String, Object?>{
  'wireVersion': 1,
  if (sequence != null) 'sequence': sequence,
  'supportLevel': isFoldable ? 'available' : 'unsupported',
  'isFoldable': isFoldable,
  'hingeApiPresent': isFoldable,
  'regionApiPresent': isFoldable,
  'angleUnitVerified': false,
  'strategy': isFoldable ? 'interactionKVO' : 'none',
  'status': status,
  'angleDegrees': angle,
  'regions': regions,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestDefaultBinaryMessenger messenger;
  late MethodChannelFoldable platform;

  setUp(() {
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    platform = MethodChannelFoldable();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel(kFoldableMethodChannel),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(kFoldableEventChannel),
      null,
    );
  });

  void mockMethods(Map<String, Object?>? snapshot) {
    messenger.setMockMethodCallHandler(
      const MethodChannel(kFoldableMethodChannel),
      (MethodCall call) async =>
          call.method == 'getSnapshot' ? snapshot : null,
    );
  }

  /// Accepts the EventChannel's `listen`/`cancel` handshake.
  void mockEventHandshake() {
    messenger.setMockMethodCallHandler(
      const MethodChannel(kFoldableEventChannel),
      (MethodCall call) async => null,
    );
  }

  Future<void> emit(Map<String, Object?> event) => messenger
      .handlePlatformMessage(
        kFoldableEventChannel,
        codec.encodeSuccessEnvelope(event),
        (_) {},
      );

  /// A `null` reply is how the platform signals FlutterEndOfEventStream.
  Future<void> endStream() =>
      messenger.handlePlatformMessage(kFoldableEventChannel, null, (_) {});

  group('getSnapshot', () {
    test('decodes a platform response', () async {
      mockMethods(payload(isFoldable: true));
      final FoldableData data = await platform.getSnapshot();

      expect(data.isFoldable, isTrue);
      expect(data.status, HingeStatus.partiallyOpen);
      expect(data.angleDegrees, 97.4);
      expect(data.capabilities.strategy, 'interactionKVO');
    });

    test('MissingPluginException yields unsupported, never throws', () async {
      // No handler registered at all.
      await expectLater(platform.getSnapshot(), completion(isNotNull));
      expect(await platform.getSnapshot(), FoldableData.unsupported);
    });

    test('PlatformException yields unsupported', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(kFoldableMethodChannel),
        (MethodCall call) async => throw PlatformException(code: 'boom'),
      );
      expect(await platform.getSnapshot(), FoldableData.unsupported);
    });

    test('null response yields unsupported', () async {
      mockMethods(null);
      expect(await platform.getSnapshot(), FoldableData.unsupported);
    });
  });

  group('empty stream contract', () {
    test('non-foldable device completes without emitting', () async {
      mockMethods(payload(isFoldable: false, angle: null));

      final List<FoldableData> received = <FoldableData>[];
      bool done = false;
      platform.events.listen(received.add, onDone: () => done = true);

      await pumpEventQueue();

      expect(received, isEmpty, reason: 'a hinge-less device emitted data');
      expect(done, isTrue, reason: 'stream must close, not hang');
    });

    test('missing plugin completes without emitting', () async {
      bool done = false;
      platform.events.listen((_) {}, onDone: () => done = true);
      await pumpEventQueue();
      expect(done, isTrue);
    });

    test('hingeAngleStream is empty on a non-foldable device', () async {
      mockMethods(payload(isFoldable: false, angle: null));
      FoldablePlatform.instance = platform;
      addTearDown(Foldable.debugReset);

      expect(await Foldable.hingeAngleStream.toList(), isEmpty);
    });
  });

  group('foldable device', () {
    test('replays the current snapshot to a new listener', () async {
      mockMethods(payload(isFoldable: true));
      mockEventHandshake();

      final List<FoldableData> received = <FoldableData>[];
      platform.events.listen(received.add);
      await pumpEventQueue();

      expect(received, hasLength(1));
      expect(received.single.angleDegrees, 97.4);
    });

    test('forwards live events after the replay', () async {
      mockMethods(payload(isFoldable: true));
      mockEventHandshake();

      final List<double?> angles = <double?>[];
      platform.events.listen((FoldableData d) => angles.add(d.angleDegrees));
      await pumpEventQueue();

      await emit(payload(isFoldable: true, angle: 120.0));
      await emit(payload(isFoldable: true, angle: 180.0));
      await pumpEventQueue();

      expect(angles, <double>[97.4, 120.0, 180.0]);
    });

    test('an integer angle from the wire does not throw', () async {
      mockMethods(payload(isFoldable: true));
      mockEventHandshake();

      final List<double?> angles = <double?>[];
      platform.events.listen((FoldableData d) => angles.add(d.angleDegrees));
      await pumpEventQueue();

      await emit(payload(isFoldable: true, angle: 90));
      await pumpEventQueue();

      expect(angles.last, 90.0);
    });

    test('platform end-of-stream closes the Dart stream', () async {
      mockMethods(payload(isFoldable: true));
      mockEventHandshake();

      bool done = false;
      platform.events.listen((_) {}, onDone: () => done = true);
      await pumpEventQueue();
      expect(done, isFalse);

      await endStream();
      await pumpEventQueue();
      expect(done, isTrue);
    });
  });

  group('derived streams', () {
    test('hingeAngleStream skips null angles', () async {
      mockMethods(payload(isFoldable: true, angle: null));
      mockEventHandshake();
      FoldablePlatform.instance = platform;
      addTearDown(Foldable.debugReset);

      final List<double> angles = <double>[];
      Foldable.hingeAngleStream.listen(angles.add);
      await pumpEventQueue();

      await emit(payload(isFoldable: true, angle: null));
      await emit(payload(isFoldable: true, angle: 45.0));
      await pumpEventQueue();

      expect(angles, <double>[45.0]);
    });

    test('hingeStatusStream emits only on posture change', () async {
      mockMethods(payload(isFoldable: true, status: 'partiallyOpen'));
      mockEventHandshake();
      FoldablePlatform.instance = platform;
      addTearDown(Foldable.debugReset);

      final List<HingeStatus> statuses = <HingeStatus>[];
      Foldable.hingeStatusStream.listen(statuses.add);
      await pumpEventQueue();

      // Angle sweeps at a constant posture must not produce events.
      await emit(payload(isFoldable: true, status: 'partiallyOpen', angle: 100.0));
      await emit(payload(isFoldable: true, status: 'partiallyOpen', angle: 140.0));
      await emit(payload(isFoldable: true, status: 'fullyOpen', angle: 180.0));
      await pumpEventQueue();

      expect(statuses, <HingeStatus>[
        HingeStatus.partiallyOpen,
        HingeStatus.fullyOpen,
      ]);
    });
  });

  group('snapshot sequence ordering', () {
    test('stale getSnapshot does not roll back a newer event', () async {
      final Completer<Map<String, Object?>> staleRefresh =
          Completer<Map<String, Object?>>();
      int callCount = 0;
      messenger.setMockMethodCallHandler(
        const MethodChannel(kFoldableMethodChannel),
        (MethodCall call) async {
          if (call.method != 'getSnapshot') return null;
          callCount++;
          if (callCount == 1) {
            return payload(isFoldable: true, sequence: 1, angle: 180.0);
          }
          return staleRefresh.future;
        },
      );
      mockEventHandshake();

      final List<FoldableData> received = <FoldableData>[];
      platform.events.listen(received.add);
      await pumpEventQueue();

      final Future<FoldableData> inFlightRefresh = platform.getSnapshot();

      // Newer landscape event arrives while getSnapshot is still in flight.
      await emit(
        payload(
          isFoldable: true,
          sequence: 3,
          angle: 180.0,
          regions: const <Object?>[
            <String, Object?>{
              'kind': 'occlusion',
              'active': true,
              'left': 869.0,
              'top': 0.0,
              'width': 82.0,
              'height': 134.0,
            },
          ],
        ),
      );
      await pumpEventQueue();

      // The in-flight getSnapshot finishes late with an older portrait snapshot.
      staleRefresh.complete(
        payload(
          isFoldable: true,
          sequence: 2,
          angle: 180.0,
          regions: const <Object?>[
            <String, Object?>{
              'kind': 'occlusion',
              'active': true,
              'left': 535.0,
              'top': 0.0,
              'width': 134.0,
              'height': 82.0,
            },
          ],
        ),
      );

      final FoldableData result = await inFlightRefresh;
      expect(result.regions.single.bounds.bottom, 134.0);
    });

    test('stale event is ignored after a newer getSnapshot', () async {
      mockMethods(payload(isFoldable: true, sequence: 5, angle: 120.0));
      mockEventHandshake();

      final List<double?> angles = <double?>[];
      platform.events.listen((FoldableData d) => angles.add(d.angleDegrees));
      await pumpEventQueue();

      // Out-of-order older event is dropped.
      await emit(payload(isFoldable: true, sequence: 4, angle: 90.0));
      // Newer event is forwarded.
      await emit(payload(isFoldable: true, sequence: 6, angle: 150.0));
      await pumpEventQueue();

      expect(angles, <double>[120.0, 150.0]);
    });

    test('debugReset clears cached sequence', () async {
      mockMethods(payload(isFoldable: true, sequence: 10, angle: 180.0));
      expect((await platform.getSnapshot()).angleDegrees, 180.0);

      platform.debugReset();
      mockMethods(payload(isFoldable: true, sequence: 1, angle: 45.0));
      expect((await platform.getSnapshot()).angleDegrees, 45.0);
    });
  });
}
