import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../state/parking_provider.dart';

/// Yönetim panellerini ekranın %96'sına kadar genişleyen modal pencerede açar.
Future<T?> showExpandedPanelModal<T>({
  required BuildContext context,
  required ParkingProvider provider,
  required Widget Function(BuildContext dialogContext) builder,
  double maxWidth = 1560.0,
  double maxHeight = 980.0,
}) {
  final size = MediaQuery.sizeOf(context);
  return showDialog<T>(
    context: context,
    builder: (dlgCtx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(18),
      child: SizedBox(
        width: math.min(maxWidth, size.width * 0.96),
        height: math.min(maxHeight, size.height * 0.94),
        child: ChangeNotifierProvider<ParkingProvider>.value(
          value: provider,
          child: builder(dlgCtx),
        ),
      ),
    ),
  );
}
