import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../../../../core/extensions/currency_extensions.dart';
import '../../../../core/extensions/date_extensions.dart';
import '../../../../services/database/database.dart' show Receipt;

/// Read-only viewer for a stored receipt: a pinch-zoomable full-size photo
/// (plus double-tap 2.5x toggle) and the scanned text behind an expander.
class ReceiptViewerScreen extends StatefulWidget {
  final Receipt receipt;

  const ReceiptViewerScreen({super.key, required this.receipt});

  @override
  State<ReceiptViewerScreen> createState() => _ReceiptViewerScreenState();
}

class _ReceiptViewerScreenState extends State<ReceiptViewerScreen> {
  final TransformationController _zoomController = TransformationController();

  @override
  void dispose() {
    _zoomController.dispose();
    super.dispose();
  }

  void _toggleDoubleTapZoom() {
    final currentScale = _zoomController.value.getMaxScaleOnAxis();
    if (currentScale > 1.15) {
      _zoomController.value = Matrix4.identity();
    } else {
      _zoomController.value = Matrix4.diagonal3Values(2.5, 2.5, 1.0);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final receipt = widget.receipt;
    final theme = Theme.of(context);
    final details = [
      if (receipt.storeName != null) receipt.storeName!,
      if (receipt.purchaseDate != null) receipt.purchaseDate!.toShortDate(),
      if (receipt.totalAmountCents != null)
        receipt.totalAmountCents!.centsToCurrency(),
    ].join(' · ');

    return Scaffold(
      appBar: AppBar(title: const Text('Receipt'), centerTitle: true),
      body: ListView(
        padding: OhSpacing.insetMd,
        children: [
          if (details.isNotEmpty) ...[
            Text(details, style: theme.textTheme.titleMedium),
            const SizedBox(height: OhSpacing.md),
          ],
          if (receipt.photoBytes != null)
            ClipRRect(
              borderRadius: OhRadii.lg,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 200),
                child: GestureDetector(
                  key: const Key('receipt_viewer_double_tap_target'),
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _toggleDoubleTapZoom,
                  child: InteractiveViewer(
                    key: const Key('receipt_viewer_interactive_viewer'),
                    transformationController: _zoomController,
                    minScale: 1.0,
                    maxScale: 5.0,
                    child: Image.memory(
                      receipt.photoBytes!,
                      width: double.infinity,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            )
          else
            Text(
              'No photo stored for this receipt.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (receipt.ocrText != null && receipt.ocrText!.trim().isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Scanned text'),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      receipt.ocrText!,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
