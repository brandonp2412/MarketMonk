import 'package:material_ui/material_ui.dart';

export 'market_data.dart';

void selectAll(TextEditingController controller) => controller.selection =
    TextSelection(baseOffset: 0, extentOffset: controller.text.length);

void toast(BuildContext context, String message, [SnackBarAction? action]) {
  final defaultAction = SnackBarAction(label: 'OK', onPressed: () {});

  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      action: action ?? defaultAction,
      persist: false,
    ),
  );
}

/// Semantic financial colors remain legible against the light scheme.
Color financialGainColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light
        ? const Color(0xFF247333)
        : Colors.green;

Color financialLossColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light
        ? const Color(0xFFB3261E)
        : Colors.redAccent;
