import 'package:flutter/material.dart';

/// Opens a full-height sheet whose content wraps itself in [BusySheetGuard].
///
/// The theme's Material drag handle is off: it sits outside the content, so the
/// guard cannot hold it. Content draws its own handle.
Future<T?> showBusyGuardedSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: builder,
  );
}

/// Keeps a modal bottom sheet open and inert while [busy]: its inputs ignore
/// pointers and lose focus, the swipe-down drag is swallowed, and the barrier
/// tap and system back are blocked. Wrap the sheet's whole content.
///
/// An explicit `Navigator.pop` still closes the sheet; use [closeOwnSheet] to
/// close it from the work that made it busy.
class BusySheetGuard extends StatelessWidget {
  const BusySheetGuard({super.key, required this.busy, required this.child});

  final bool busy;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !busy,
      child: GestureDetector(
        // The sheet's drag-to-dismiss pops without asking PopScope; claiming
        // the drag here, deeper in the tree, keeps it from seeing the gesture.
        onVerticalDragStart: busy ? (_) {} : null,
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        child: AbsorbPointer(
          absorbing: busy,
          child: ExcludeFocus(excluding: busy, child: child),
        ),
      ),
    );
  }
}

/// Closes the sheet that owns [context]. A picker or menu opened above it stays:
/// popping the top of the stack would close that and leave the sheet behind.
void closeOwnSheet(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  if (route.isCurrent) {
    navigator.pop();
  } else {
    navigator.removeRoute(route);
  }
}
