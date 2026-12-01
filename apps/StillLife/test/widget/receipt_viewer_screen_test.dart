import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:still_life/features/inventory/presentation/screens/receipt_viewer_screen.dart';
import 'package:still_life/services/database/database.dart';

void main() {
  testWidgets(
    'ReceiptViewerScreen wraps receipt photo in pinch-zoom InteractiveViewer with double-tap 2.5x toggle',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final pngBytes = Uint8List.fromList(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        ),
      );

      final receipt = Receipt(
        id: 'rcpt-1',
        itemId: 'item-1',
        photoPath: '',
        photoBytes: pngBytes,
        storeName: 'Hardware Depot',
        purchaseDate: DateTime(2026, 11, 12),
        totalAmountCents: 14999,
        ocrText: 'SERIAL 9981-AB\nTOTAL 149.99',
        nodeId: 'local',
        hlc: '0',
        isDeleted: false,
        createdAt: DateTime(2026, 11, 12),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: OhTheme.light(),
          home: ReceiptViewerScreen(receipt: receipt),
        ),
      );
      await tester.pumpAndSettle();

      final viewerFinder = find.byKey(
        const Key('receipt_viewer_interactive_viewer'),
      );
      expect(viewerFinder, findsOneWidget);
      final viewer = tester.widget<InteractiveViewer>(viewerFinder);
      expect(viewer.maxScale, greaterThanOrEqualTo(4.0));
      expect(
        viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );

      // Double-tap zooms to 2.5x and a second double-tap resets to 1.0x.
      final target = find.byKey(const Key('receipt_viewer_double_tap_target'));
      final center = tester.getCenter(target);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(
        viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(2.5, 0.01),
      );

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(
        viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );
    },
  );
}
