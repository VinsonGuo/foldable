import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foldable/foldable.dart';

FoldableData dataFor(HingeStatus status) => FoldableData(
  capabilities: const FoldableCapabilities(
    supportLevel: FoldableSupportLevel.available,
    isFoldable: true,
    hingeApiPresent: true,
    regionApiPresent: true,
    angleUnitVerified: true,
    strategy: 'test',
  ),
  status: status,
  angleDegrees: status == HingeStatus.fullyOpen ? 180 : 95,
  regions: const <ReservedRegion>[
    ReservedRegion(
      kind: ReservedRegionKind.division,
      bounds: Rect.fromLTWH(455.5, 0, 40, 669),
      isActive: true,
    ),
  ],
  displayFeatures: const [],
);

class _Probe extends StatefulWidget {
  const _Probe();

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  static int initCount = 0;

  @override
  void initState() {
    super.initState();
    initCount++;
  }

  @override
  Widget build(BuildContext context) =>
      Text('${MediaQuery.of(context).displayFeatures.length}');
}

void main() {
  testWidgets('publishing and withdrawing a fold keeps the subtree mounted', (
    WidgetTester tester,
  ) async {
    // The provider used to insert a MediaQuery only while it had features to
    // publish. That changed the shape of the tree, so every fold and unfold in
    // `full` mode, and every change of bridge mode, rebuilt the whole app below
    // it from scratch: scroll positions, text fields and State were lost.
    _ProbeState.initCount = 0;
    final StreamController<FoldableData> feed =
        StreamController<FoldableData>.broadcast();
    addTearDown(feed.close);

    Future<void> pump(DisplayFeatureBridgeMode mode) => tester.pumpWidget(
      MaterialApp(
        home: FoldableProvider(
          bridgeMode: mode,
          debugData: feed.stream,
          child: const _Probe(),
        ),
      ),
    );

    Future<void> push(HingeStatus status) async {
      feed.add(dataFor(status));
      await tester.pump();
      await tester.pump();
    }

    await pump(DisplayFeatureBridgeMode.full);
    await push(HingeStatus.fullyOpen);
    expect(find.text('0'), findsOneWidget);

    await push(HingeStatus.partiallyOpen);
    expect(find.text('1'), findsOneWidget);

    await push(HingeStatus.fullyOpen);
    expect(find.text('0'), findsOneWidget);

    await pump(DisplayFeatureBridgeMode.none);
    await push(HingeStatus.partiallyOpen);
    expect(find.text('0'), findsOneWidget);

    await pump(DisplayFeatureBridgeMode.full);
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    expect(_ProbeState.initCount, 1);
  });

  testWidgets(
    'stale rotation getSnapshot does not overwrite newer landscape regions',
    (WidgetTester tester) async {
      const StandardMethodCodec codec = StandardMethodCodec();
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final MethodChannelFoldable platform = MethodChannelFoldable();

      Map<String, Object?> snapshotPayload({
        required int sequence,
        required Rect occlusion,
      }) => <String, Object?>{
        'wireVersion': 1,
        'sequence': sequence,
        'supportLevel': 'available',
        'isFoldable': true,
        'hingeApiPresent': true,
        'regionApiPresent': true,
        'angleUnitVerified': true,
        'strategy': 'test',
        'status': 'fullyOpen',
        'angleDegrees': 180.0,
        'horizontalSizeClass': 'regular',
        'verticalSizeClass': 'regular',
        'regions': <Object?>[
          <String, Object?>{
            'kind': 'occlusion',
            'active': true,
            'left': occlusion.left,
            'top': occlusion.top,
            'width': occlusion.width,
            'height': occlusion.height,
          },
        ],
      };

      const Rect portraitOcclusion = Rect.fromLTRB(535, 0, 669, 82);
      const Rect landscapeOcclusion = Rect.fromLTRB(869, 0, 951, 134);

      int snapshotCalls = 0;
      final Completer<Map<String, Object?>> staleRotationRefresh =
          Completer<Map<String, Object?>>();

      messenger
        ..setMockMethodCallHandler(
          const MethodChannel(kFoldableMethodChannel),
          (MethodCall call) async {
            if (call.method != 'getSnapshot') return null;
            snapshotCalls++;
            // Calls 1 & 2: initial _start() and events stream bootstrap.
            if (snapshotCalls <= 2) {
              return snapshotPayload(
                sequence: snapshotCalls,
                occlusion: portraitOcclusion,
              );
            }
            // Call 3: _refresh() triggered by rotation to landscape; held so
            // it resolves AFTER the native event channel delivers landscape.
            return staleRotationRefresh.future;
          },
        )
        ..setMockMethodCallHandler(
          const MethodChannel(kFoldableEventChannel),
          (MethodCall call) async => null,
        );
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(
            const MethodChannel(kFoldableMethodChannel),
            null,
          )
          ..setMockMethodCallHandler(
            const MethodChannel(kFoldableEventChannel),
            null,
          );
      });

      late List<ReservedRegion> observedRegions;
      Widget buildAt(Size size) => MediaQuery(
        data: MediaQueryData(size: size),
        child: FoldableProvider(
          platform: platform,
          child: Builder(
            builder: (BuildContext context) {
              observedRegions = DuoMediaQuery.regionsOf(context);
              return const SizedBox();
            },
          ),
        ),
      );

      await tester.pumpWidget(buildAt(const Size(669, 951)));
      await tester.pump();
      await tester.pump();
      expect(observedRegions.single.bounds, portraitOcclusion);

      // Rotate to landscape: triggers didChangeDependencies -> _refresh().
      await tester.pumpWidget(buildAt(const Size(951, 669)));
      await tester.pump();
      expect(snapshotCalls, 3);

      // RegionLayoutObserver delivers the fresh landscape regions (seq 4).
      await messenger.handlePlatformMessage(
        kFoldableEventChannel,
        codec.encodeSuccessEnvelope(
          snapshotPayload(sequence: 4, occlusion: landscapeOcclusion),
        ),
        (_) {},
      );
      await tester.pump();
      await tester.pump();
      expect(observedRegions.single.bounds, landscapeOcclusion);

      // Now the earlier in-flight getSnapshot() returns stale portrait (seq 3).
      staleRotationRefresh.complete(
        snapshotPayload(sequence: 3, occlusion: portraitOcclusion),
      );
      await tester.pump();
      await tester.pump();

      // Must keep landscape regions instead of regressing to 82pt portrait.
      expect(observedRegions.single.bounds, landscapeOcclusion);
    },
  );

  testWidgets('overlapping refreshes ignore stale earlier responses', (
    WidgetTester tester,
  ) async {
    final Completer<FoldableData> refresh1 = Completer<FoldableData>();
    final Completer<FoldableData> refresh2 = Completer<FoldableData>();
    int calls = 0;

    final _FakePlatform platform = _FakePlatform(
      onSnapshot: () {
        calls++;
        if (calls == 1) return Future<FoldableData>.value(dataFor(HingeStatus.closed));
        if (calls == 2) return refresh1.future;
        return refresh2.future;
      },
    );
    addTearDown(platform.dispose);

    late HingeStatus seenStatus;
    Widget buildAt(Size size) => MediaQuery(
      data: MediaQueryData(size: size),
      child: FoldableProvider(
        platform: platform,
        child: Builder(
          builder: (BuildContext context) {
            seenStatus = DuoMediaQuery.statusOf(context);
            return const SizedBox();
          },
        ),
      ),
    );

    await tester.pumpWidget(buildAt(const Size(400, 800)));
    await tester.pump();
    expect(seenStatus, HingeStatus.closed);

    await tester.pumpWidget(buildAt(const Size(669, 951)));
    await tester.pumpWidget(buildAt(const Size(951, 669)));
    expect(calls, 3);

    refresh2.complete(dataFor(HingeStatus.fullyOpen));
    await tester.pump();
    await tester.pump();
    expect(seenStatus, HingeStatus.fullyOpen);

    refresh1.complete(dataFor(HingeStatus.partiallyOpen));
    await tester.pump();
    await tester.pump();
    expect(seenStatus, HingeStatus.fullyOpen);
  });

  testWidgets('180-degree flip changing viewPadding refreshes snapshot', (
    WidgetTester tester,
  ) async {
    const Rect rightCluster = Rect.fromLTRB(869, 0, 951, 134);
    const Rect leftCluster = Rect.fromLTRB(0, 0, 82, 134);
    int calls = 0;

    FoldableData withOcclusion(Rect rect) => dataFor(HingeStatus.fullyOpen)
        .copyWith(
          regions: <ReservedRegion>[
            ReservedRegion(
              kind: ReservedRegionKind.occlusion,
              bounds: rect,
              isActive: true,
            ),
          ],
        );

    final _FakePlatform platform = _FakePlatform(
      onSnapshot: () async {
        calls++;
        return withOcclusion(calls == 1 ? rightCluster : leftCluster);
      },
    );
    addTearDown(platform.dispose);

    late List<ReservedRegion> seenRegions;
    Widget buildWithPadding(EdgeInsets viewPadding) => MediaQuery(
      data: MediaQueryData(size: const Size(951, 669), viewPadding: viewPadding),
      child: FoldableProvider(
        platform: platform,
        child: Builder(
          builder: (BuildContext context) {
            seenRegions = DuoMediaQuery.regionsOf(context);
            return const SizedBox();
          },
        ),
      ),
    );

    await tester.pumpWidget(buildWithPadding(const EdgeInsets.only(right: 82)));
    await tester.pump();
    expect(seenRegions.single.bounds, rightCluster);

    // Same size, flipped viewPadding (180° landscape rotation).
    await tester.pumpWidget(buildWithPadding(const EdgeInsets.only(left: 82)));
    await tester.pump();
    expect(calls, 2);
    expect(seenRegions.single.bounds, leftCluster);
  });
}

class _FakePlatform extends FoldablePlatform {
  _FakePlatform({required this.onSnapshot});

  final Future<FoldableData> Function() onSnapshot;
  final StreamController<FoldableData> _controller =
      StreamController<FoldableData>.broadcast();

  @override
  Future<FoldableData> getSnapshot() => onSnapshot();

  @override
  Stream<FoldableData> get events => _controller.stream;

  void dispose() {
    _controller.close();
  }
}
