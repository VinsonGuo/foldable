import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../model/foldable_capabilities.dart';
import '../model/foldable_data.dart';
import 'foldable_codec.dart';
import 'foldable_platform.dart';

/// Channel names shared with the iOS plugin.
const String kFoldableMethodChannel = 'foldable/methods';

/// The event channel carrying state snapshots.
const String kFoldableEventChannel = 'foldable/events';

/// The default [FoldablePlatform], talking to the iOS plugin over channels.
class MethodChannelFoldable extends FoldablePlatform {
  /// The method channel used for one-shot queries.
  @visibleForTesting
  final MethodChannel methodChannel = const MethodChannel(
    kFoldableMethodChannel,
  );

  /// The event channel carrying state changes.
  @visibleForTesting
  final EventChannel eventChannel = const EventChannel(kFoldableEventChannel);

  Stream<FoldableData>? _events;
  int? _lastSequence;
  FoldableData? _latestSnapshot;

  @override
  Future<FoldableData> getSnapshot() async {
    try {
      final Map<Object?, Object?>? raw = await methodChannel
          .invokeMapMethod<Object?, Object?>('getSnapshot');
      final FoldableData decoded = FoldableCodec.decodeSnapshot(raw);
      final int? seq = _extractSequence(raw);
      if (seq != null) {
        if (_lastSequence != null && seq < _lastSequence!) {
          return _latestSnapshot ?? decoded;
        }
        _lastSequence = seq;
        _latestSnapshot = decoded;
      }
      return decoded;
    } on MissingPluginException {
      // Plugin not registered: another platform, or a hot-restart race.
      return FoldableData.unsupported;
    } on PlatformException {
      return FoldableData.unsupported;
    }
  }

  @override
  Stream<FoldableData> get events => _events ??= _createEventStream();

  /// Builds the broadcast stream.
  ///
  /// Capability detection happens through [getSnapshot] rather than the event
  /// channel, because `EventChannel` reports activation failures via
  /// `FlutterError.reportError` instead of the stream. A listener would
  /// otherwise get no data, no error and no done, and hang forever.
  ///
  /// On a device without a hinge the controller closes without emitting, which
  /// is the "empty stream" contract: consumers get a clean `onDone`.
  Stream<FoldableData> _createEventStream() {
    late final StreamController<FoldableData> controller;
    StreamSubscription<dynamic>? subscription;

    Future<void> start() async {
      final FoldableData snapshot = await getSnapshot();
      if (controller.isClosed) return;

      // A device only reveals that it has no hinge through an update, so the
      // platform answers `unknown` until the first one lands. Closing on that
      // would mean never finding out. Only a settled answer closes the stream.
      if (!snapshot.isFoldable &&
          snapshot.capabilities.supportLevel != FoldableSupportLevel.unknown) {
        await controller.close();
        return;
      }

      // Replay the current state so a late listener is not left blank until
      // the hinge next moves.
      controller.add(snapshot);

      subscription = eventChannel.receiveBroadcastStream().listen(
        (Object? event) {
          if (event is Map && !controller.isClosed) {
            final Map<Object?, Object?> raw = event.cast<Object?, Object?>();
            final int? seq = _extractSequence(raw);
            if (seq != null && _lastSequence != null && seq < _lastSequence!) {
              return;
            }
            final FoldableData decoded = FoldableCodec.decodeSnapshot(raw);
            if (seq != null) {
              _lastSequence = seq;
              _latestSnapshot = decoded;
            }
            controller.add(decoded);
          }
        },
        onError: (Object error, StackTrace stack) {
          // A native hiccup must not tear down every consumer.
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'foldable',
              context: ErrorDescription('while receiving hinge events'),
            ),
          );
        },
        onDone: () {
          if (!controller.isClosed) controller.close();
        },
      );
    }

    controller = StreamController<FoldableData>.broadcast(
      onListen: () {
        unawaited(start());
      },
      onCancel: () async {
        await subscription?.cancel();
        subscription = null;
      },
    );

    return controller.stream;
  }

  static int? _extractSequence(Map<Object?, Object?>? raw) {
    final Object? value = raw?['sequence'];
    return value is int ? value : (value is num ? value.toInt() : null);
  }

  /// Drops the cached stream so a test can start from a clean slate.
  void debugReset() {
    _events = null;
    _lastSequence = null;
    _latestSnapshot = null;
  }

  @override
  Future<Map<String, Object?>> debugDumpNativeApi() async {
    try {
      final Map<String, Object?>? raw = await methodChannel
          .invokeMapMethod<String, Object?>('debugDumpNativeApi');
      return raw ?? const <String, Object?>{};
    } on MissingPluginException {
      return const <String, Object?>{'error': 'plugin not registered'};
    } on PlatformException catch (e) {
      return <String, Object?>{'error': e.message ?? e.code};
    }
  }
}
