import 'package:flutter/material.dart';

/// Gives a tab its own navigation stack so pages opened from it stay inside
/// the tab and the desktop sidebar remains visible.
class TabNavigator extends StatefulWidget {
  const TabNavigator({super.key, required this.child, this.navigatorKey});

  final Widget child;
  final GlobalKey<NavigatorState>? navigatorKey;

  @override
  State<TabNavigator> createState() => _TabNavigatorState();
}

class _TabNavigatorState extends State<TabNavigator>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return _TabPage(
      page: widget.child,
      child: Navigator(
        key: widget.navigatorKey,
        onGenerateInitialRoutes: (navigator, initialRoute) => [
          PageRouteBuilder<void>(
            pageBuilder: (context, _, __) =>
                context.dependOnInheritedWidgetOfExactType<_TabPage>()!.page,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
          ),
        ],
      ),
    );
  }
}

class _TabPage extends InheritedWidget {
  const _TabPage({required this.page, required super.child});

  final Widget page;

  @override
  bool updateShouldNotify(_TabPage oldWidget) => page != oldWidget.page;
}
