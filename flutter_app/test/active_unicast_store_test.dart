import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_quickstart/active_unicast_store.dart';
import 'package:flutter_quickstart/drawing_model.dart';
import 'package:flutter_quickstart/mesh_peer_resolver.dart';
import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/messenger_session.dart';
import 'package:flutter_quickstart/user.dart';
import 'package:flutter_quickstart/widgets/drawing_canvas.dart';

DrawingPayload sampleSketch(double x0, double y0, double x1, double y1,
    {int inkIndex = 2}) {
  final payload = DrawingPayload.blank(palette: kBitmapPalette);
  stampSegment(
    payload.pixels,
    payload.width,
    payload.height,
    x0: x0 * kBitmapWidth,
    y0: y0 * kBitmapHeight,
    x1: x1 * kBitmapWidth,
    y1: y1 * kBitmapHeight,
    diameter: 6,
    index: inkIndex,
  );
  return payload;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final sampleDrawingA = sampleSketch(0.1, 0.1, 0.8, 0.8, inkIndex: 2);

  final sampleDrawingB = sampleSketch(0.2, 0.7, 0.9, 0.2, inkIndex: 3);

  group('ActiveUnicastStore', () {
    test(
        'persists one main unicast, tracks delivered peers, and reloads cleanly',
        () async {
      final store = ActiveUnicastStore();
      await store.load();
      expect(store.activeUnicast, isNull);

      final t1 = DateTime.utc(2026, 11, 28, 22, 0);
      final created = await store.setUnicast(
        drawing: sampleDrawingA.toJson(),
        batchId: 'intro-batch-1',
        updatedAt: t1,
      );

      expect(created.batchId, 'intro-batch-1');
      expect(created.deliveredCount, 0);

      final addedFirst = await store.markPeersDelivered(
        'intro-batch-1',
        ['peer-bob', 'peer-charlie'],
      );
      expect(addedFirst, isTrue);
      expect(
        store.activeUnicast!.deliveredPeerIds,
        equals({'peer-bob', 'peer-charlie'}),
      );

      // Duplicate markPeersDelivered is a no-op.
      final addedDuplicate = await store.markPeersDelivered(
        'intro-batch-1',
        ['peer-bob'],
      );
      expect(addedDuplicate, isFalse);

      // Reload from SharedPreferences preserves drawing & delivered peer set.
      final reloaded = ActiveUnicastStore();
      await reloaded.load();
      expect(reloaded.activeUnicast, isNotNull);
      expect(reloaded.activeUnicast!.batchId, 'intro-batch-1');
      expect(
        reloaded.activeUnicast!.deliveredPeerIds,
        equals({'peer-bob', 'peer-charlie'}),
      );
      expect(reloaded.activeUnicast!.drawingPayload?.isNotEmpty, isTrue);
    });

    test(
        'replacing unicast overwrites previous intro and resets delivered peers',
        () async {
      final store = ActiveUnicastStore();
      await store.load();

      await store.setUnicast(
        drawing: sampleDrawingA.toJson(),
        batchId: 'intro-1',
      );
      await store.markPeersDelivered('intro-1', ['peer-bob']);
      expect(store.activeUnicast!.deliveredCount, 1);

      // User changes their main unicast -> only the new one remains, with 0 delivered!
      final second = await store.setUnicast(
        drawing: sampleDrawingB.toJson(),
        batchId: 'intro-2',
      );
      expect(store.activeUnicast!.batchId, 'intro-2');
      expect(second.deliveredPeerIds, isEmpty);
      final reloadedB = store.activeUnicast!.drawingPayload!;
      expect(reloadedB.pixels, contains(3));
      expect(reloadedB.palette[3], kBitmapPalette[3]);

      // Late delivery callback from stale batch is ignored.
      final staleRecorded = await store.markPeersDelivered(
        'intro-1',
        ['peer-dana'],
      );
      expect(staleRecorded, isFalse);
      expect(store.activeUnicast!.deliveredPeerIds, isEmpty);

      await store.clear();
      expect(store.activeUnicast, isNull);
    });

    test(
        'selectUndeliveredPeers filters self, already-delivered, in-flight, and duplicate peers',
        () {
      final active = ActiveUnicast(
        batchId: 'intro-1',
        drawing: sampleDrawingA.toJson(),
        deliveredPeerIds: const ['peer-bob'],
      );

      final candidates = [
        const DiscoveredMeshPeer(userId: 'peer-alice', hopCount: 1),
        const DiscoveredMeshPeer(userId: 'peer-bob', hopCount: 1),
        const DiscoveredMeshPeer(userId: 'peer-in-flight', hopCount: 1),
        const DiscoveredMeshPeer(userId: 'peer-charlie', hopCount: 2),
        const DiscoveredMeshPeer(userId: 'peer-charlie', hopCount: 3),
        const DiscoveredMeshPeer(userId: 'peer-dana', hopCount: 1),
      ];

      final undelivered = active.selectUndeliveredPeers(
        candidates,
        localUserId: 'peer-alice',
        inFlightPeerIds: const {'peer-in-flight'},
      );

      expect(
        undelivered.map((p) => p.userId).toList(),
        equals(['peer-charlie', 'peer-dana']),
      );
    });
  });

  group('DittoMessengerSession.buildDisplayMessages', () {
    test(
        'keeps full broadcast history in both directions and appends representative',
        () {
      final alice = User(
        id: 'alice',
        name: 'Alice',
        publicKey: 'alice-pub',
      );
      final t1 = DateTime.utc(2026, 11, 28, 20, 0);
      final t2 = DateTime.utc(2026, 11, 28, 20, 5);
      final t3 = DateTime.utc(2026, 11, 28, 20, 10);
      final t4 = DateTime.utc(2026, 11, 28, 20, 15);
      final t5 = DateTime.utc(2026, 11, 28, 20, 20);
      final t6 = DateTime.utc(2026, 11, 28, 20, 25);

      final active = ActiveUnicast(
        batchId: 'alice-intro-2',
        drawing: sampleDrawingB.toJson(),
        updatedAt: t6,
      );

      // Newest-first, as the store observer supplies them.
      final observed = <Message>[
        Message(
          id: 'wire-copy-new',
          senderId: 'alice',
          recipientId: 'bob',
          encrypted: false,
          batchId: 'alice-intro-2',
          drawing: sampleDrawingB.toJson(),
          timestamp: t5,
        ),
        Message(
          id: 'bob-intro-new',
          senderId: 'bob',
          recipientId: 'alice',
          encrypted: false,
          drawing: sampleDrawingB.toJson(),
          timestamp: t4,
        ),
        Message(
          id: 'enc-out-1',
          senderId: 'alice',
          recipientId: 'bob',
          encrypted: true,
          drawing: const {'ciphertext': 'abc'},
          timestamp: t3,
        ),
        Message(
          id: 'bob-intro-old',
          senderId: 'bob',
          recipientId: 'alice',
          encrypted: false,
          drawing: sampleDrawingA.toJson(),
          timestamp: t2,
        ),
        Message(
          id: 'wire-copy-old',
          senderId: 'alice',
          recipientId: 'charlie',
          encrypted: false,
          batchId: 'alice-intro-1',
          drawing: sampleDrawingA.toJson(),
          timestamp: t1,
        ),
      ];

      final display = DittoMessengerSession.buildDisplayMessages(
        observed,
        localUser: alice,
        activeUnicast: active,
      );

      // Every broadcast survives replacement: both of Bob's intros and both
      // outgoing wire copies are still there, newest first, with the active
      // representative slotted in by its timestamp.
      expect(
        display.map((m) => m.id).toList(),
        equals([
          'alice-intro-2',
          'wire-copy-new',
          'bob-intro-new',
          'enc-out-1',
          'bob-intro-old',
          'wire-copy-old',
        ]),
      );
    });

    test('drops soft-deleted messages but never older broadcasts', () {
      final alice = User(
        id: 'alice',
        name: 'Alice',
        publicKey: 'alice-pub',
      );
      final t1 = DateTime.utc(2026, 11, 28, 20, 0);
      final t2 = DateTime.utc(2026, 11, 28, 20, 5);

      final observed = <Message>[
        Message(
          id: 'bob-intro-new',
          senderId: 'bob',
          recipientId: 'alice',
          encrypted: false,
          drawing: sampleDrawingB.toJson(),
          timestamp: t2,
        ),
        Message(
          id: 'bob-intro-deleted',
          senderId: 'bob',
          recipientId: 'alice',
          encrypted: false,
          deleted: true,
          drawing: sampleDrawingA.toJson(),
          timestamp: t1,
        ),
      ];

      final display = DittoMessengerSession.buildDisplayMessages(
        observed,
        localUser: alice,
        activeUnicast: null,
      );

      expect(display.map((m) => m.id).toList(), equals(['bob-intro-new']));
    });

    test(
        'collapses duplicate deliveries of one batch to the same peer, keeping other peers copies',
        () {
      final alice = User(
        id: 'alice',
        name: 'Alice',
        publicKey: 'alice-pub',
      );
      final t1 = DateTime.utc(2026, 11, 28, 20, 0);
      final t2 = DateTime.utc(2026, 11, 28, 20, 5);
      final t3 = DateTime.utc(2026, 11, 28, 20, 10);

      final observed = <Message>[
        // Accidental re-delivery of batch-1 to bob: identical content, only
        // the newest copy renders.
        Message(
          id: 'copy-new',
          senderId: 'alice',
          recipientId: 'bob',
          encrypted: false,
          batchId: 'batch-1',
          drawing: sampleDrawingB.toJson(),
          timestamp: t3,
        ),
        Message(
          id: 'copy-same-batch-other-peer',
          senderId: 'alice',
          recipientId: 'charlie',
          encrypted: false,
          batchId: 'batch-1',
          drawing: sampleDrawingB.toJson(),
          timestamp: t2,
        ),
        Message(
          id: 'copy-old',
          senderId: 'alice',
          recipientId: 'bob',
          encrypted: false,
          batchId: 'batch-1',
          drawing: sampleDrawingB.toJson(),
          timestamp: t1,
        ),
      ];

      final display = DittoMessengerSession.buildDisplayMessages(
        observed,
        localUser: alice,
        activeUnicast: null,
      );

      expect(
        display.map((m) => m.id).toList(),
        equals(['copy-new', 'copy-same-batch-other-peer']),
      );
    });
  });
}
