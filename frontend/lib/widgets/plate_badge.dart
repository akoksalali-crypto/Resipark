import 'package:material_ui/material_ui.dart';

import '../core/formatters.dart';

/// Türk ve yabancı ülke plakaları biçiminde yüksek kontrastlı rozet.
class PlateBadge extends StatelessWidget {
  final String plate;
  final String? countryCode;
  final bool isForeign;
  final bool large;

  const PlateBadge({
    super.key,
    required this.plate,
    this.countryCode,
    this.isForeign = false,
    this.large = false,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveForeign = isForeign || (plate.trim().isNotEmpty && !isTurkishPlate(plate));
    final cleaned = (countryCode ?? '').trim().toUpperCase();
    final code = cleaned.isNotEmpty
        ? (effectiveForeign && cleaned == 'TR' ? 'INT' : cleaned)
        : (effectiveForeign ? 'INT' : 'TR');
    final isWideCode = code.length >= 3;
    final stripWidth = isWideCode ? (large ? 30.0 : 22.0) : (large ? 24.0 : 17.0);
    final height = large ? 42.0 : 28.0;
    final codeFont = isWideCode ? (large ? 8.5 : 6.5) : (large ? 10.0 : 7.5);
    final plateFont = large ? 22.0 : 14.0;
    final hPad = large ? 14.0 : 9.0;
    final stripColor = code == 'INT' ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8);

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: const Color(0xFF0F172A), width: large ? 2.0 : 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: stripWidth,
            height: double.infinity,
            color: stripColor,
            alignment: Alignment.bottomCenter,
            padding: EdgeInsets.only(bottom: large ? 4 : 2),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                child: Text(
                  code,
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: codeFont,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            child: Text(
              plateDisplay(plate),
              style: TextStyle(
                color: const Color(0xFF0F172A),
                fontFamily: 'Consolas',
                fontWeight: FontWeight.w900,
                fontSize: plateFont,
                letterSpacing: large ? 1.4 : 0.8,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
