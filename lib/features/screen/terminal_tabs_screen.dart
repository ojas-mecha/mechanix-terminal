import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mechanix_terminal/core/utils/constants.dart';
import 'package:mechanix_terminal/features/data/settings.dart';
import 'package:mechanix_terminal/features/screen/settings_screen.dart';
import 'package:mechanix_terminal/features/widgets/terminal_view.dart';
import 'package:mechanix_terminal/src/rust/api/simple.dart';

@visibleForTesting
String folderTitle(String? cwd, String? home) {
  if (cwd == null || cwd.isEmpty) return '';
  if (home == null || home.isEmpty) return cwd;
  final homeDir = home.length > 1 && home.endsWith('/')
      ? home.substring(0, home.length - 1)
      : home;
  if (cwd == homeDir) return '~';
  if (cwd.startsWith('$homeDir/')) return '~${cwd.substring(homeDir.length)}';
  return cwd;
}

class TerminalTabs extends StatefulWidget {
  final AppSettings settings;
  final ValueChanged<AppSettings> onSettingsChanged;
  final Stream<int>? terminalStream;

  const TerminalTabs({
    super.key,
    required this.settings,
    required this.onSettingsChanged,
    this.terminalStream,
  });

  @override
  State<TerminalTabs> createState() => _TerminalTabsState();
}

class _TerminalTabsState extends State<TerminalTabs>
    with TickerProviderStateMixin {
  final List<int> _terminalIds = [];
  TabController? _tabController;

  // Each tab's title as set by its shell or program; empty until one is set.
  final Map<int, ValueNotifier<String>> _titles = {};
  StreamSubscription<int>? _titleSubscription;

  static const double _minFontSize = 8;
  static const double _maxFontSize = 32;
  double? _zoomedFontSize;
  AppSettings? _zoomedSettings;

  @override
  void initState() {
    super.initState();
    _titleSubscription = widget.terminalStream?.listen(_onTerminalEvent);
    _addTab();
  }

  @override
  void didUpdateWidget(TerminalTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.terminalStream != widget.terminalStream) {
      _titleSubscription?.cancel();
      _titleSubscription = widget.terminalStream?.listen(_onTerminalEvent);
    }
    // A new font size from Settings replaces the zoom; other changes keep it.
    if (oldWidget.settings != widget.settings) {
      final sizeChanged =
          oldWidget.settings.fontSize != widget.settings.fontSize;
      _setFontSize(sizeChanged ? null : _zoomedFontSize);
    }
  }

  @override
  void dispose() {
    _titleSubscription?.cancel();
    for (final title in _titles.values) {
      title.dispose();
    }
    _tabController?.dispose();
    super.dispose();
  }

  /// Picks up a new title for [id]; only that tab's label rebuilds. A
  void _onTerminalEvent(int id) {
    final title = _titles[id];
    if (title == null) return;
    final newTitle = takeTerminalTitle(id: id);
    if (newTitle != null) {
      title.value = newTitle.isEmpty ? _folderTitle(id) : newTitle;
    }
  }

  /// The shell's current folder as a label, shown until it sets a title:
  /// the title only exists once the shell has started and sent it.
  String _folderTitle(int id) =>
      folderTitle(getTerminalCwd(id: id), Platform.environment['HOME']);

  /// The settings the terminals use: the saved ones, or a zoomed copy.
  AppSettings get _viewSettings => _zoomedSettings ?? widget.settings;

  /// Sets the temporary font size; null returns to the saved size.
  void _setFontSize(double? size) {
    final saved = widget.settings;
    _zoomedFontSize = size;
    _zoomedSettings = size == null || size == saved.fontSize
        ? null
        : AppSettings(
            id: saved.id,
            fontSize: size,
            fontFamily: saved.fontFamily,
            colorForeground: saved.colorForeground,
            colorBackground: saved.colorBackground,
            colorCursor: saved.colorCursor,
            colorSelection: saved.colorSelection,
          );
  }

  void _zoom(double step) {
    final size = (_viewSettings.fontSize + step).clamp(
      _minFontSize,
      _maxFontSize,
    );
    setState(() => _setFontSize(size));
  }

  /// Moves to the next or previous tab, wrapping around at the ends.
  void _switchTab(int step) {
    final controller = _tabController;
    if (controller == null || _terminalIds.length < 2) return;
    controller.animateTo((controller.index + step) % _terminalIds.length);
  }

  /// Handles the keys [appShortcutFor] reserves; the terminal passes them up.
  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    final shortcut = appShortcutFor(event);
    if (shortcut == null) return KeyEventResult.ignored;
    // Holding the key must not open or close a row of tabs.
    final isRepeat = event is KeyRepeatEvent;

    switch (shortcut) {
      case AppShortcut.newTab:
        if (!isRepeat) _addTab();
      case AppShortcut.closeTab:
        final controller = _tabController;
        if (!isRepeat && controller != null) {
          _removeTab(_terminalIds[controller.index]);
        }
      case AppShortcut.nextTab:
        _switchTab(1);
      case AppShortcut.previousTab:
        _switchTab(-1);
      case AppShortcut.zoomIn:
        _zoom(1);
      case AppShortcut.zoomOut:
        _zoom(-1);
      case AppShortcut.zoomReset:
        setState(() => _setFontSize(null));
    }
    return KeyEventResult.handled;
  }

  /// Spawns a new terminal session in the Rust backend and activates a new tab.
  void _addTab() {
    setState(() {
      final id = addTerminal(rows: 24, cols: 80);
      if (id != 0) {
        _terminalIds.add(id);
        _titles[id] = ValueNotifier(_folderTitle(id));

        _tabController?.dispose();
        _tabController = TabController(
          length: _terminalIds.length,
          vsync: this,
          initialIndex: _terminalIds.length - 1,
        );
      }
    });
  }

  /// Closes the specified terminal session, reaps its child process in Rust,
  /// and adjusts the active tab index. If all tabs are closed, exits the app.
  void _removeTab(int id) {
    setState(() {
      final indexToRemove = _terminalIds.indexOf(id);
      if (indexToRemove == -1) return;

      final activeId =
          _tabController != null && _tabController!.index < _terminalIds.length
          ? _terminalIds[_tabController!.index]
          : null;

      // Drop terminal session in Rust
      removeTerminal(id: id);
      _terminalIds.remove(id);
      _titles.remove(id)?.dispose();

      // If last tab is closed, exit the application cleanly
      if (_terminalIds.isEmpty) {
        _tabController?.dispose();
        _tabController = null;
        SystemNavigator.pop();
        return;
      }

      // If active tab still exists, find its shifted index;
      // otherwise clamp to stay within valid tab bounds.
      final newIndex = (activeId == id || activeId == null)
          ? indexToRemove.clamp(0, _terminalIds.length - 1)
          : _terminalIds.indexOf(activeId).clamp(0, _terminalIds.length - 1);

      _tabController?.dispose();
      _tabController = TabController(
        length: _terminalIds.length,
        vsync: this,
        initialIndex: newIndex,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_terminalIds.isEmpty) {
      return const Scaffold(body: SizedBox.shrink());
    }

    final buttonStyle = ButtonStyle(
      splashFactory: NoSplash.splashFactory,
      overlayColor: WidgetStateProperty.resolveWith<Color?>((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.pressed)) {
          return Colors.white.withValues(alpha: 0.2);
        }
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return Colors.white.withValues(alpha: 0.05);
        }
        return null;
      }),
    );

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleShortcut,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 52,
          titleSpacing: 0,
          actionsPadding: const EdgeInsets.symmetric(horizontal: 8.0),
          title: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelPadding: const EdgeInsets.symmetric(horizontal: 8.0),
            tabs: _terminalIds
                .asMap()
                .entries
                .map(
                  (e) => Tab(
                    key: ValueKey('tab_${e.value}'),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(width: 8),
                        _TabTitle(title: _titles[e.value]!),
                        IconButton(
                          iconSize: 16,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          icon: const Icon(Icons.close),
                          onPressed: () => _removeTab(e.value),
                          tooltip: 'Close Tab',
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
          actions: [
            IconButton(
              style: buttonStyle,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.add),
              onPressed: _addTab,
              tooltip: 'Add Tab',
            ),
            IconButton(
              style: buttonStyle,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.settings),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    fullscreenDialog: true,
                    builder: (_) => TerminalSettingsPage(
                      settings: widget.settings,
                      onSettingsChanged: widget.onSettingsChanged,
                    ),
                  ),
                );
              },
              tooltip: 'Settings',
            ),
          ],
        ),

        body: TabBarView(
          controller: _tabController,
          physics: const NeverScrollableScrollPhysics(),
          children: _terminalIds.asMap().entries.map((entry) {
            return TerminalView(
              key: ValueKey('term_${entry.value}'),
              terminalId: entry.value,
              settings: _viewSettings,
              tabController: _tabController!,
              index: entry.key,
              terminalStream: widget.terminalStream,
              onClosed: () => _removeTab(entry.value),
            );
          }).toList(),
        ),
      ),
    );
  }
}

/// A tab's label: the title its shell or program set, or [_fallback].
class _TabTitle extends StatelessWidget {
  const _TabTitle({required this.title});

  final ValueListenable<String> title;

  static const String _fallback = 'Terminal';

  /// Long titles end in an ellipsis so one tab cannot crowd out the others.
  static const double _maxWidth = 180;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _maxWidth),
      child: ValueListenableBuilder<String>(
        valueListenable: title,
        builder: (context, title, _) => Text(
          title.isEmpty ? _fallback : title,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
