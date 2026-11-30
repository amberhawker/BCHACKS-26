import 'dart:convert';

import 'package:ditto_live/ditto_live.dart' show ConnectionType;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_quickstart/drawing_model.dart';
import 'package:flutter_quickstart/mesh_config.dart';
import 'package:flutter_quickstart/mesh_peer_resolver.dart';
import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/scrapbook_store.dart';
import 'package:flutter_quickstart/sound_effects.dart';
import 'package:flutter_quickstart/ui/pictochat/decrypted_drawing_view.dart';
import 'package:flutter_quickstart/ui/pictochat/settings_screen.dart';
import 'package:flutter_quickstart/ui/pixel_app.dart';
import 'package:flutter_quickstart/ui/retro_bevel.dart';
import 'package:flutter_quickstart/user.dart';
import 'package:flutter_quickstart/widgets/drawing_canvas.dart';

import 'support/fake_messenger_session.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PixelApp Pictochat UI', () {
    testWidgets(
      'starts on Home, navigates to Draw, broadcasts to nearby peers, and edits/clears active intro',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(
          alice,
          meshConfig: const MeshConfig(maxHops: 3, devAllowCloudPeers: false),
        );
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        expect(
          tester.widget<Text>(find.byKey(const Key('home_name'))).data,
          'Alice',
        );
        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();

        expect(find.text('Mesh (0)'), findsOneWidget);

        await tester.drag(
          find.byKey(const Key('sketch_canvas_surface')),
          const Offset(90, 70),
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('pixel_send')));
        await tester.pumpAndSettle();

        expect(session.activeUnicast, isNotNull);
        expect(
          find.text('Broadcast set. Broadcasting to all new peers'),
          findsOneWidget,
        );
        expect(find.text('Broadcast (0)'), findsOneWidget);

        await session.setNearbyP2pPeers([
          DiscoveredMeshPeer(
            userId: bob.id,
            name: 'Bob',
            publicKey: bob.user.publicKey,
            deviceName: 'Pixel 9',
            hopCount: 1,
            connectionTypes: const {ConnectionType.bluetooth},
          ),
        ]);
        await tester.pumpAndSettle();

        expect(session.rawWireMessages.length, 1);
        expect(find.text('Broadcast (1)'), findsOneWidget);
        expect(find.text('SYNC:1'), findsOneWidget);

        final played = <Sfx>[];
        SoundEffects.onPlay = played.add;
        addTearDown(() => SoundEffects.onPlay = null);
        await tester.tap(find.byKey(const Key('pixel_recipient_button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('pixel_edit_unicast')));
        await tester.pumpAndSettle();
        expect(played, [Sfx.open, Sfx.close]);
        expect(
          tester
              .widget<DrawingCanvas>(find.byType(DrawingCanvas))
              .controller
              .hasContent,
          isTrue,
        );

        await tester.tap(find.byKey(const Key('pixel_recipient_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pixel_clear_unicast')));
        await tester.pumpAndSettle();

        expect(session.activeUnicast, isNull);
        expect(find.text('Mesh (1)'), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'failed send plays error sound and keeps the sketch',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final session = FakeMessengerSession(alice)
          ..sendError = StateError('radio off');
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const Key('sketch_canvas_surface')),
          const Offset(90, 70),
        );
        await tester.pump();

        final played = <Sfx>[];
        SoundEffects.onPlay = played.add;
        addTearDown(() => SoundEffects.onPlay = null);
        await tester.tap(find.byKey(const Key('pixel_send')));
        await tester.pumpAndSettle();

        expect(played, [Sfx.openHold, Sfx.error]);
        expect(
          tester
              .widget<DrawingCanvas>(find.byType(DrawingCanvas))
              .controller
              .hasContent,
          isTrue,
        );
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'home status shows counts and latest received sketch',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('home_no_sketch')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const Key('home_unread'))).data,
          '0 unread',
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('home_nearby'))).data,
          '0 nearby',
        );
        expect(find.byKey(const Key('home_inbox')), findsOneWidget);
        expect(find.byKey(const Key('home_settings')), findsNothing);

        await session.simulateIncomingMessage(
          Message(
            id: 'home-latest-1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.1, 0.8, 0.8).toJson(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('home_no_sketch')), findsNothing);
        expect(find.byKey(const Key('home_latest_sketch')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const Key('home_unread'))).data,
          '1 unread',
        );
        expect(find.byKey(const Key('nav_home')), findsOneWidget);
        expect(find.byKey(const Key('nav_inbox')), findsOneWidget);
      },
    );

    testWidgets(
      'inbox windows mark seen, maximize to viewer, reply E2EE, and show sent messages',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final relay = await LocalUser.generate(name: 'Relay');
        final session = FakeMessengerSession(
          alice,
          meshConfig: const MeshConfig(maxHops: 3, devAllowCloudPeers: false),
        );
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await session.simulateIncomingMessage(
          Message(
            id: 'bob-intro-1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.1, 0.8, 0.8, inkIndex: 2).toJson(),
          ),
        );
        await tester.pumpAndSettle();

        final played = <Sfx>[];
        SoundEffects.onPlay = played.add;
        addTearDown(() => SoundEffects.onPlay = null);

        // Enter Draw first so bottom menu unread badge is visible.
        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('nav_inbox_badge')), findsOneWidget);

        // Inbox lists one thread per person and leaves the sketch unread.
        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();
        expect(played, [Sfx.openHoldLow, Sfx.openHoldLow]);
        expect(find.byKey(Key('inbox_thread_${bob.id}')), findsOneWidget);
        expect(find.text('@Bob'), findsOneWidget);
        expect(
          find.byKey(Key('inbox_thread_badge_${bob.id}')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('nav_inbox_badge')), findsOneWidget);

        // Opening the thread marks it seen and shows the sketch window.
        await tester.tap(find.byKey(Key('inbox_thread_${bob.id}')));
        await tester.pumpAndSettle();
        expect(find.text('From @Bob'), findsOneWidget);
        expect(find.byKey(const Key('nav_inbox_badge')), findsNothing);

        // Maximize -> viewer with NEARBY badge + REPLY button.
        await tester.tap(find.byKey(const Key('win_max_bob-intro-1')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('badge_nearby_bob-intro-1')),
          findsOneWidget,
        );

        // Reply -> switches to Draw addressed to "@Bob".
        await tester.tap(find.byKey(const Key('reply_message_bob-intro-1')));
        await tester.pumpAndSettle();
        expect(find.text('@Bob'), findsOneWidget);

        await tester.drag(
          find.byKey(const Key('sketch_canvas_surface')),
          const Offset(100, 60),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('pixel_send')));
        await tester.pumpAndSettle();

        expect(find.text('Encrypted sketch sent to Bob'), findsOneWidget);
        expect(find.byKey(const Key('pixel_send')), findsNothing);
        expect(find.text('To @Bob'), findsOneWidget);
        final sentMsg = session.rawWireMessages.first;
        expect(sentMsg.encrypted, isTrue);
        expect(jsonEncode(sentMsg.toJson()), isNot(contains('"rle"')));
        expect(
          DrawingPayload.tryParse(
            await sentMsg.decryptDrawing(bob),
          )?.isNotEmpty,
          isTrue,
        );
        await expectLater(
          () => sentMsg.decryptDrawing(relay),
          throwsException,
        );

        // Incoming E2EE message from Bob.
        final bobE2ee = await Message.createEncrypted(
          id: 'bob-e2ee-2',
          sender: bob,
          recipient: alice.user,
          drawing: sampleSketch(0.2, 0.2, 0.7, 0.7, inkIndex: 4).toJson(),
        );
        await session.simulateIncomingMessage(bobE2ee);
        await tester.pumpAndSettle();

        // Both our own sent message ("To @Bob") and received ("From @Bob") appear.
        expect(find.text('To @Bob'), findsOneWidget);
        expect(find.text('From @Bob'), findsWidgets);

        await tester.tap(find.byKey(const Key('win_max_bob-e2ee-2')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('badge_encrypted_bob-e2ee-2')),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'inbox minimize collapses window and close dismisses message',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        await session.simulateIncomingMessage(
          Message(
            id: 'msg-1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('inbox_thread_${bob.id}')));
        await tester.pumpAndSettle();

        final windowFinder = find.byKey(const Key('inbox_window_msg-1'));
        expect(windowFinder, findsOneWidget);
        final expandedHeight = tester.getSize(windowFinder).height;

        // Minimize collapses the body.
        await tester.tap(find.byKey(const Key('win_min_msg-1')));
        await tester.pumpAndSettle();
        final collapsedHeight = tester.getSize(windowFinder).height;
        expect(collapsedHeight, lessThan(expandedHeight * 0.5));

        // Close dismisses the message.
        await tester.tap(find.byKey(const Key('win_close_msg-1')));
        await tester.pumpAndSettle();
        expect(windowFinder, findsNothing);
        expect(find.byKey(const Key('inbox_empty_window')), findsOneWidget);
      },
    );

    testWidgets(
      'inbox grid row matches heights when one title wraps',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final longName =
            await LocalUser.generate(name: 'Bartholomew Montgomery');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        for (final sender in [bob, longName]) {
          await session.simulateIncomingMessage(
            Message(
              id: 'grid-${sender.id}',
              senderId: sender.id,
              recipientId: alice.id,
              senderName: sender.user.name,
              senderPublicKey: sender.user.publicKey,
              drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            ),
          );
        }

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();

        final shortTile = find.byKey(Key('inbox_thread_${bob.id}'));
        final longTile = find.byKey(Key('inbox_thread_${longName.id}'));
        expect(tester.getTopLeft(shortTile).dy, tester.getTopLeft(longTile).dy);
        expect(
          tester.getSize(shortTile).height,
          tester.getSize(longTile).height,
        );
      },
    );

    testWidgets(
      'draw palette swatches, pen popover, and zoom buttons work',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();

        // Zoom out starts disabled at 1x; zoom in is available.
        expect(
          tester
              .widget<RetroButton>(find.byKey(const Key('tool_zoom_in')))
              .onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<RetroButton>(find.byKey(const Key('tool_zoom_out')))
              .onPressed,
          isNull,
        );

        final canvasCtrl =
            tester.widget<DrawingCanvas>(find.byType(DrawingCanvas)).controller;
        final played = <Sfx>[];
        SoundEffects.onPlay = played.add;
        addTearDown(() => SoundEffects.onPlay = null);

        // Pen popover is the only color picker.
        await tester.tap(find.byKey(const Key('tool_pen')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pixel_pen_popover')), findsOneWidget);
        expect(find.byKey(const Key('palette_swatch_2')), findsNothing);

        await tester.tap(find.byKey(const Key('pen_popover_swatch_2')));
        await tester.pumpAndSettle();
        expect(canvasCtrl.selectedColor, kSketchInkPalette[2]);
        expect(find.byKey(const Key('pixel_pen_popover')), findsNothing);

        await tester.tap(find.byKey(const Key('tool_pen')));
        await tester.pumpAndSettle();
        final slider = find.byKey(const Key('pen_size_slider'));
        await tester
            .tapAt(tester.getRect(slider).centerRight - const Offset(1, 0));
        await tester.pumpAndSettle();
        expect(canvasCtrl.selectedDiameter, kMaxBrushDiameter);
        await tester.drag(slider, const Offset(-1000, 0));
        await tester.pumpAndSettle();
        expect(canvasCtrl.selectedDiameter, kMinBrushDiameter);
        // Sliding keeps the popover open so you can keep adjusting.
        expect(find.byKey(const Key('pixel_pen_popover')), findsOneWidget);
        expect(played, [Sfx.hiOpen, Sfx.hiClose, Sfx.hiOpen]);

        // Tool with popover open: only closes it.
        await tester.tap(find.byKey(const Key('tool_eraser')));
        await tester.pumpAndSettle();
        expect(played.sublist(3), [Sfx.hiClose]);

        // Tools with popover closed: press sound.
        await tester.tap(find.byKey(const Key('tool_eraser')));
        await tester.pumpAndSettle();
        // Pen from eraser selects pen, no popover.
        await tester.tap(find.byKey(const Key('tool_pen')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pixel_pen_popover')), findsNothing);
        expect(played.sublist(4), [Sfx.openHold, Sfx.openHold]);
      },
    );

    testWidgets(
      'settings screen preserves contacts rename, display name, sync toggle, and identity reset',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        await session.simulateIncomingMessage(
          Message(
            id: 'bob-intro',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.7, 0.8).toJson(),
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('nav_settings')));
        await tester.pumpAndSettle();

        expect(find.text('This device'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('display_name_field')),
          'Alice Pixel',
        );
        await tester.tap(find.byKey(const Key('save_name_button')));
        await tester.pumpAndSettle();
        expect(session.localUser.user.name, 'Alice Pixel');

        await tester.tap(find.byKey(const Key('sync_active_switch')));
        await tester.pump();
        expect(session.isSyncActive, isFalse);

        // Scroll to contacts card and rename Bob.
        final settingsScrollable = find
            .descendant(
              of: find.byType(PictoSettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final renameFinder = find.byKey(Key('rename_contact_${bob.id}'));
        await tester.scrollUntilVisible(
          renameFinder,
          200,
          scrollable: settingsScrollable,
        );
        await tester.tap(renameFinder);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('contact_nickname_field')),
          'Bobby',
        );
        await tester.tap(find.byKey(const Key('save_nickname_button')));
        await tester.pumpAndSettle();
        expect(session.getContact(bob.id)?.displayName, 'Bobby');

        // Scroll back up to reset identity button.
        final resetFinder = find.byKey(const Key('reset_identity_button'));
        await tester.scrollUntilVisible(
          resetFinder,
          -200,
          scrollable: settingsScrollable,
        );
        final oldId = session.localUser.id;
        await tester.tap(resetFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm_reset_identity_button')),
        );
        await tester.pumpAndSettle();

        expect(session.localUser.id, isNot(equals(oldId)));
        expect(session.contacts, isEmpty);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('home uses the extra width on a large landscape display', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 1366);
      addTearDown(tester.view.reset);

      final alice = await LocalUser.generate(name: 'Alice');
      final session = FakeMessengerSession(alice);
      addTearDown(session.disposeSession);

      final preview = find.byKey(const Key('home_no_sketch'));
      final draw = find.byKey(const Key('home_draw'));
      final nav = find.byKey(const Key('nav_home'));
      await tester.pumpWidget(PixelApp(injectedSession: session));
      await tester.pumpAndSettle();
      expect(
          tester.getRect(preview).bottom, lessThan(tester.getRect(draw).top));
      expect(tester.getRect(draw).bottom, lessThan(tester.getRect(nav).top));

      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      final drawRect = tester.getRect(draw);
      expect(tester.getRect(preview).right, lessThan(drawRect.left));
      expect(drawRect.width, greaterThan(380));
      expect(drawRect.right, lessThan(tester.getRect(nav).left));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'scrapbook keeps a replaced sketch snapshot and can remove it from the gallery',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(393, 852);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);
        final fixedDate = DateTime(2026, 1, 15, 12);

        await session.simulateIncomingMessage(
          Message(
            id: 'scrapbook-old-1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: fixedDate,
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_inbox')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('inbox_scrapbook')));
        await tester.pumpAndSettle();
        expect(find.text('No saved sketches yet'), findsOneWidget);
        expect(
          find.text('Open a sketch in the Inbox and tap Save to Scrapbook.'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('scrapbook_close')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(Key('inbox_thread_${bob.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('win_max_scrapbook-old-1')));
        await tester.pumpAndSettle();

        expect(find.text('Save to Scrapbook'), findsOneWidget);
        await tester.tap(find.byKey(const Key('scrapbook_toggle')));
        await tester.pumpAndSettle();
        expect(find.text('Remove from Scrapbook'), findsOneWidget);

        await tester.tap(find.byKey(const Key('viewer_close')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('inbox_back')));
        await tester.pumpAndSettle();

        final replacement = FakeMessengerSession(alice);
        addTearDown(replacement.disposeSession);
        await replacement.simulateIncomingMessage(
          Message(
            id: 'scrapbook-newer-1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.2, 0.2, 0.7, 0.7, inkIndex: 4).toJson(),
            timestamp: fixedDate.add(const Duration(hours: 2)),
          ),
        );
        await tester.pumpWidget(
          PixelApp(key: UniqueKey(), injectedSession: replacement),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_inbox')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('inbox_thread_${bob.id}')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('inbox_window_scrapbook-newer-1')),
            findsOneWidget);
        expect(find.byKey(const Key('inbox_window_scrapbook-old-1')),
            findsNothing);

        await tester.tap(find.byKey(const Key('inbox_scrapbook')));
        await tester.pumpAndSettle();
        expect(find.text('Worth keeping'), findsOneWidget);
        expect(find.text('1 saved sketch'), findsOneWidget);
        final card = find.byKey(const Key('scrapbook_card_scrapbook-old-1'));
        expect(card, findsOneWidget);
        expect(
          find.descendant(of: card, matching: find.text('Bob')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.text('January 15, 2026')),
          findsOneWidget,
        );
        expect(
          find.descendant(
              of: card, matching: find.byType(DecryptedDrawingView)),
          findsOneWidget,
        );

        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('viewer_zoom')), findsOneWidget);
        expect(find.text('Remove from Scrapbook'), findsOneWidget);
        expect(find.text('REPLY'), findsNothing);

        await tester.tap(find.byKey(const Key('scrapbook_toggle')));
        await tester.pumpAndSettle();
        expect(find.text('Save to Scrapbook'), findsOneWidget);
        await tester.tap(find.byKey(const Key('viewer_close')));
        await tester.pumpAndSettle();
        expect(find.text('No saved sketches yet'), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'landscape layout renders Home, Draw, Inbox, and Settings without overflow',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(900, 420);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        final landscapeMessage = Message(
          id: 'land-1',
          senderId: bob.id,
          recipientId: alice.id,
          senderName: 'Bob',
          senderPublicKey: bob.user.publicKey,
          drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
        );
        await session.simulateIncomingMessage(landscapeMessage);
        await const ScrapbookStore().setSaved(
          alice.id,
          ScrapbookEntry(message: landscapeMessage, senderName: 'Bob'),
          saved: true,
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('nav_home')), findsOneWidget);
        expect(find.byKey(const Key('nav_inbox')), findsOneWidget);
        expect(find.byKey(const Key('nav_settings')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('inbox_scrapbook')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('scrapbook_card_land-1')), findsOneWidget);
        expect(find.text('Worth keeping'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('scrapbook_close')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('nav_settings')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'inbox shows outgoing broadcast copy in peer thread and closing it keeps the active broadcast',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(
          alice,
          meshConfig: const MeshConfig(maxHops: 3, devAllowCloudPeers: false),
        );
        addTearDown(session.disposeSession);

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_draw')));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const Key('sketch_canvas_surface')),
          const Offset(90, 70),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('pixel_send')));
        await tester.pumpAndSettle();
        expect(session.activeUnicast, isNotNull);

        await session.setNearbyP2pPeers([
          DiscoveredMeshPeer(
            userId: bob.id,
            name: 'Bob',
            publicKey: bob.user.publicKey,
            deviceName: 'Pixel 9',
            hopCount: 1,
            connectionTypes: const {ConnectionType.bluetooth},
          ),
        ]);
        await tester.pumpAndSettle();

        final wireCopy = session.rawWireMessages.firstWhere(
          (m) => !m.encrypted && m.recipientId == bob.id,
        );
        expect(wireCopy.id, isNotNull);

        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();

        final threadTile = find.byKey(Key('inbox_thread_${bob.id}'));
        expect(threadTile, findsOneWidget);
        await tester.tap(threadTile);
        await tester.pumpAndSettle();

        expect(find.text('To @Bob'), findsOneWidget);

        await tester.tap(find.byKey(Key('win_close_${wireCopy.id}')));
        await tester.pumpAndSettle();

        expect(session.activeUnicast, isNotNull);
        expect(find.text('Cleared active broadcast'), findsNothing);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'open thread renders chat chain: outgoing right, incoming left, newest at bottom',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        final now = DateTime.now();
        await session.simulateIncomingMessage(
          Message(
            id: 'out-1',
            senderId: alice.id,
            recipientId: bob.id,
            encrypted: false,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now,
          ),
        );
        await session.simulateIncomingMessage(
          Message(
            id: 'in-1',
            senderId: bob.id,
            recipientId: alice.id,
            encrypted: false,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now.subtract(const Duration(hours: 1)),
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('inbox_thread_${bob.id}')));
        await tester.pumpAndSettle();

        final outWin = find.byKey(const Key('inbox_window_out-1'));
        final inWin = find.byKey(const Key('inbox_window_in-1'));
        expect(outWin, findsOneWidget);
        expect(inWin, findsOneWidget);

        // Outgoing bubble sits on the right, incoming on the left.
        expect(
          tester.getCenter(outWin).dx,
          greaterThan(tester.getCenter(inWin).dx),
        );
        // Newer outgoing renders below the older incoming.
        expect(
          tester.getTopLeft(outWin).dy,
          greaterThan(tester.getTopLeft(inWin).dy),
        );
        // Bubbles are narrower than the screen.
        const screenW = 420.0;
        expect(tester.getSize(outWin).width, lessThan(screenW * 0.8));
        expect(tester.getSize(inWin).width, lessThan(screenW * 0.8));

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'inbox orders threads by incoming activity, outgoing-only threads last',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 1400);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final carol = await LocalUser.generate(name: 'Carol');
        final dave = await LocalUser.generate(name: 'Dave');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        final now = DateTime.now();

        // Dave: incoming only, at T-2h.
        await session.simulateIncomingMessage(
          Message(
            id: 'in-dave-1',
            senderId: dave.id,
            recipientId: alice.id,
            encrypted: false,
            senderName: 'Dave',
            senderPublicKey: dave.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now.subtract(const Duration(hours: 2)),
          ),
        );
        // Bob: incoming at T-1h, plus a newer outgoing at T.
        await session.simulateIncomingMessage(
          Message(
            id: 'in-bob-1',
            senderId: bob.id,
            recipientId: alice.id,
            encrypted: false,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now.subtract(const Duration(hours: 1)),
          ),
        );
        await session.simulateIncomingMessage(
          Message(
            id: 'out-bob-1',
            senderId: alice.id,
            recipientId: bob.id,
            encrypted: false,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now,
          ),
        );
        // Carol: outgoing only, at T+1h. Newest message in the inbox.
        await session.simulateIncomingMessage(
          Message(
            id: 'out-carol-1',
            senderId: alice.id,
            recipientId: carol.id,
            encrypted: false,
            drawing: sampleSketch(0.1, 0.2, 0.8, 0.8).toJson(),
            timestamp: now.add(const Duration(hours: 1)),
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();

        final bobTile = find.byKey(Key('inbox_thread_${bob.id}'));
        final daveTile = find.byKey(Key('inbox_thread_${dave.id}'));
        final carolTile = find.byKey(Key('inbox_thread_${carol.id}'));
        expect(bobTile, findsOneWidget);
        expect(daveTile, findsOneWidget);
        expect(carolTile, findsOneWidget);

        final bobPos = tester.getTopLeft(bobTile);
        final davePos = tester.getTopLeft(daveTile);
        final carolPos = tester.getTopLeft(carolTile);

        // Both Bob and Dave have incoming, so they share the first row of the
        // two-column grid; Bob's newer incoming puts him left of Dave.
        expect(bobPos.dy, davePos.dy);
        expect(bobPos.dx, lessThan(davePos.dx));
        // Carol never sent anything, so she's on a lower row despite having
        // the newest message in the inbox.
        expect(bobPos.dy, lessThan(carolPos.dy));
        expect(davePos.dy, lessThan(carolPos.dy));

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'inbox overview thread previews the latest incoming sketch, not your own',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        final now = DateTime.now();
        final bobDrawing = sampleSketch(0.2, 0.3, 0.6, 0.9, inkIndex: 4);
        final aliceDrawing = sampleSketch(0.1, 0.1, 0.8, 0.8, inkIndex: 2);

        // Older incoming from Bob.
        await session.simulateIncomingMessage(
          Message(
            id: 'in-bob-1',
            senderId: bob.id,
            recipientId: alice.id,
            encrypted: false,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: bobDrawing.toJson(),
            timestamp: now.subtract(const Duration(hours: 1)),
          ),
        );
        // Newer outgoing from Alice.
        await session.simulateIncomingMessage(
          Message(
            id: 'out-alice-1',
            senderId: alice.id,
            recipientId: bob.id,
            encrypted: false,
            drawing: aliceDrawing.toJson(),
            timestamp: now,
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();

        final threadTile = find.byKey(Key('inbox_thread_${bob.id}'));
        expect(threadTile, findsOneWidget);

        final view = tester.widget<DecryptedDrawingView>(
          find.descendant(
            of: threadTile,
            matching: find.byType(DecryptedDrawingView),
          ),
        );
        expect(view.message.id, 'in-bob-1');
        expect(
            jsonEncode(view.message.drawing), jsonEncode(bobDrawing.toJson()));
        expect(
          jsonEncode(view.message.drawing),
          isNot(jsonEncode(aliceDrawing.toJson())),
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'inbox overview thread with only outgoing sketches shows placeholder',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 900);
        addTearDown(tester.view.reset);

        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final session = FakeMessengerSession(alice);
        addTearDown(session.disposeSession);

        await session.simulateIncomingMessage(
          Message(
            id: 'out-only-1',
            senderId: alice.id,
            recipientId: bob.id,
            encrypted: false,
            drawing: sampleSketch(0.1, 0.1, 0.8, 0.8).toJson(),
            timestamp: DateTime.now(),
          ),
        );

        await tester.pumpWidget(PixelApp(injectedSession: session));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('nav_inbox')));
        await tester.pumpAndSettle();

        final threadTile = find.byKey(Key('inbox_thread_${bob.id}'));
        expect(threadTile, findsOneWidget);
        expect(
          find.descendant(
              of: threadTile, matching: find.text('No sketches yet')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: threadTile,
            matching: find.byType(DecryptedDrawingView),
          ),
          findsNothing,
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  });
}
