import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mechanix_terminal/core/utils/constants.dart';
import 'package:mechanix_terminal/features/data/settings.dart';
import 'package:mechanix_terminal/features/data/terminal_screen.dart';
import 'package:mechanix_terminal/features/screen/terminal_tabs_screen.dart';
import 'package:mechanix_terminal/features/widgets/terminal_painter.dart';
import 'package:mechanix_terminal/features/widgets/terminal_search_bar.dart';
import 'package:mechanix_terminal/features/widgets/terminal_view.dart';
import 'package:mechanix_terminal/src/rust/frb_generated.dart';
import 'package:mechanix_terminal/src/rust/terminal.dart';

TerminalRow _plainRow(int index, String text, int cols) => TerminalRow(
  index: index,
  text: text,
  fgColors: Uint32List(cols),
  bgColors: Uint32List(cols),
  flags: Uint16List(cols),
);

TerminalUpdate _fullUpdate({
  required int rows,
  required int cols,
  required String Function(int) line,
  bool isClosed = false,
}) => TerminalUpdate(
  rows: rows,
  cols: cols,
  full: true,
  changedRows: List.generate(rows, (i) => _plainRow(i, line(i), cols)),
  cursorX: 0,
  cursorY: 0,
  cursorVisible: true,
  isClosed: isClosed,
);

class MockRustLibApi implements RustLibApi {
  final StreamController<int> streamController = StreamController<int>.broadcast();
  TerminalUpdate? currentUpdate;
  final Map<int, TerminalUpdate> updates = {};
  int _nextId = 1;

  @override
  int crateApiSimpleAddTerminal({required int rows, required int cols, String? cwd}) {
    final id = _nextId++;
    if (currentUpdate != null) {
      updates[id] = currentUpdate!;
    }
    return id;
  }

  @override
  Stream<int> crateApiSimpleCreateTerminalStream() => streamController.stream;

  String? cwdValue = '/home/test';

  @override
  String? crateApiSimpleGetTerminalCwd({required int id}) => cwdValue;

  @override
  TerminalUpdate? crateApiSimpleGetTerminalUpdate({required int id, required bool forceFull}) =>
      updates[id] ?? currentUpdate;

  @override
  Future<void> crateApiSimpleInitApp() async {}

  @override
  bool crateApiSimpleIsTerminalClosed({required int id}) =>
      updates[id]?.isClosed ?? currentUpdate?.isClosed ?? false;

  @override
  void crateApiSimplePasteTerminal({required int id, required String input}) {
    pastes.add(input);
  }

  final List<String> pastes = [];

  // Fake search: [searchTotal] matches, match i is on screen row i - 1, cols 2..4.
  int searchTotal = 3;
  int _searchIndex = 0;
  final List<String> searches = [];
  final List<bool> searchSteps = [];
  int searchClears = 0;

  SearchResult _searchResult() => _searchIndex == 0
      ? const SearchResult(index: 0, total: 0, startRow: 0, startCol: 0, endRow: 0, endCol: 0)
      : SearchResult(
          index: _searchIndex,
          total: searchTotal,
          startRow: _searchIndex - 1,
          startCol: 2,
          endRow: _searchIndex - 1,
          endCol: 4,
        );

  @override
  SearchResult crateApiSimpleSearchTerminal({required int id, required String query}) {
    searches.add(query);
    _searchIndex = searchTotal > 0 ? 1 : 0;
    return _searchResult();
  }

  @override
  SearchResult crateApiSimpleSearchTerminalStep({required int id, required bool backward}) {
    searchSteps.add(backward);
    if (searchTotal > 0) {
      _searchIndex = backward ? (_searchIndex + searchTotal - 2) % searchTotal + 1 : _searchIndex % searchTotal + 1;
    }
    return _searchResult();
  }

  @override
  void crateApiSimpleClearTerminalSearch({required int id}) {
    searchClears++;
  }

  @override
  void crateApiSimpleRemoveTerminal({required int id}) {}

  @override
  void crateApiSimpleResizeTerminal({required int id, required int rows, required int cols}) {}

  @override
  void crateApiSimpleScrollTerminal({required int id, required int lines}) {}

  bool isAppCursorValue = false;
  bool isAltScreenValue = false;
  final List<({int id, String input})> sentInputs = [];
  final List<({int id, String normalSeq, String appSeq})> sentKeys = [];

  void clearRecords() {
    searchTotal = 3;
    _searchIndex = 0;
    searches.clear();
    searchSteps.clear();
    searchClears = 0;
    pastes.clear();
    sentInputs.clear();
    sentKeys.clear();
  }

  @override
  bool crateApiSimpleIsTerminalAppCursor({required int id}) => isAppCursorValue;

  @override
  bool crateApiSimpleIsTerminalAltScreen({required int id}) => isAltScreenValue;

  @override
  void crateApiSimpleSendInput({required int id, required String input}) {
    sentInputs.add((id: id, input: input));
  }

  @override
  void crateApiSimpleSendKey({required int id, required String normalSeq, required String appSeq}) {
    sentKeys.add((id: id, normalSeq: normalSeq, appSeq: appSeq));
  }

  @override
  void crateApiSimpleSetActiveTerminal({required int id}) {}

  /// Title changes waiting to be read, as Rust holds them until Flutter asks.
  final Map<int, String> titles = {};

  @override
  String? crateApiSimpleTakeTerminalTitle({required int id}) => titles.remove(id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mockApi = MockRustLibApi();

  setUpAll(() {
    RustLib.initMock(api: mockApi);
  });

  group('Terminal Rendering Tests', () {
    test('TerminalScreen keeps unchanged rows identical across partial updates', () {
      final screen = TerminalScreen()
        ..apply(_fullUpdate(rows: 3, cols: 5, line: (i) => 'Row $i'));
      final row0 = screen.lines[0];
      final row2 = screen.lines[2];

      screen.apply(
        TerminalUpdate(
          rows: 3,
          cols: 5,
          full: false,
          changedRows: [_plainRow(1, 'Edit!', 5)],
          cursorX: 4,
          cursorY: 1,
          cursorVisible: false,
          isClosed: false,
        ),
      );

      expect(identical(screen.lines[0], row0), isTrue);
      expect(identical(screen.lines[2], row2), isTrue);
      expect(screen.lines[1]!.text, 'Edit!');
      expect((screen.cursorX, screen.cursorY), (4, 1));
      expect(screen.cursorVisible, isFalse);
    });

    test('TerminalScreen drops held rows on a full update with a new size', () {
      final screen = TerminalScreen()
        ..apply(_fullUpdate(rows: 3, cols: 5, line: (i) => 'Row $i'));
      screen.apply(_fullUpdate(rows: 2, cols: 4, line: (i) => 'New$i'));

      expect((screen.rows, screen.cols), (2, 4));
      expect(screen.lines.map((r) => r!.text), ['New0', 'New1']);
    });

    testWidgets('TerminalRowPainter paints styled ANSI runs with custom palette', (
      WidgetTester tester,
    ) async {
      final rows = [
        TerminalRow(
          index: 0,
          text: 'RedFg',
          fgColors: Uint32List.fromList([0x01000001, 0x01000001, 0x01000001, 0x01000001, 0x01000001]), // Tagged Red
          bgColors: Uint32List(5),
          flags: Uint16List.fromList([1, 1, 1, 1, 1]), // bold
        ),
        TerminalRow(
          index: 1,
          text: 'BgClr',
          fgColors: Uint32List(5),
          bgColors: Uint32List.fromList([0x01000004, 0x01000004, 0x01000004, 0, 0]), // Tagged Blue
          flags: Uint16List(5),
        ),
        TerminalRow(
          index: 2,
          text: 'Under',
          fgColors: Uint32List.fromList([0x01000006, 0x01000006, 0x01000006, 0x01000006, 0x01000006]), // Tagged Cyan
          bgColors: Uint32List(5),
          flags: Uint16List.fromList([4, 4, 4, 4, 4]), // underline
        ),
      ];

      final customPalette = Uint32List.fromList([
        0x1E1E2E, // 0: Black
        0xF38BA8, // 1: Red (Catppuccin Pinkish Red)
        0xA6E3A1, // 2: Green
        0xF9E2AF, // 3: Yellow
        0x89B4FA, // 4: Blue
        0xF5C2E7, // 5: Magenta
        0x94E2D5, // 6: Cyan
        0xBAC2DE, // 7: White
        0x585B70, // 8: Bright Black
        0xF38BA8, // 9: Bright Red
        0xA6E3A1, // 10: Bright Green
        0xF9E2AF, // 11: Bright Yellow
        0x89B4FA, // 12: Bright Blue
        0xF5C2E7, // 13: Bright Magenta
        0x94E2D5, // 14: Bright Cyan
        0xA6ADC8, // 15: Bright White
      ]);

      final style = TerminalPaintStyle(
        fontSize: 14.0,
        cellWidth: 8.4,
        cellHeight: 16.8,
        textColor: Colors.white,
        backgroundColor: const Color(0xFF1E1E2E),
        cursorColor: Colors.pink,
        fontFamily: 'monospace',
        terminalId: 1,
        colorPalette: customPalette,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final row in rows)
                      CustomPaint(
                        size: const Size(200, 16.8),
                        painter: TerminalRowPainter(row, style),
                      ),
                  ],
                ),
                CustomPaint(
                  size: const Size(200, 100),
                  painter: TerminalSelectionPainter(
                    selectionStart: (col: 0, row: 0),
                    selectionEnd: (col: 3, row: 0),
                    rows: 3,
                    cols: 5,
                    cellWidth: 8.4,
                    cellHeight: 16.8,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is TerminalRowPainter,
        ),
        findsNWidgets(3),
      );
    });

    test('TerminalRowPainter repaints only when its row or style changes', () {
      TerminalPaintStyle style({double fontSize = 14.0}) => TerminalPaintStyle(
        fontSize: fontSize,
        cellWidth: 8.0,
        cellHeight: 16.0,
        textColor: Colors.white,
        backgroundColor: Colors.black,
        cursorColor: Colors.pink,
        fontFamily: 'monospace',
        terminalId: 1,
      );
      final row = _plainRow(0, 'A', 1);

      final painter = TerminalRowPainter(row, style());
      expect(painter.shouldRepaint(TerminalRowPainter(row, style())), isFalse);
      expect(painter.shouldRepaint(TerminalRowPainter(_plainRow(0, 'A', 1), style())), isTrue);
      expect(painter.shouldRepaint(TerminalRowPainter(row, style(fontSize: 16.0))), isTrue);
    });

    testWidgets('TerminalView renders and handles symmetric padding', (
      WidgetTester tester,
    ) async {
      final settings = AppSettings(
        fontSize: 14.0,
        fontFamily: 'monospace',
        colorForeground: '#CDD6F4',
        colorBackground: '#1E1E2E',
      );
      final tabController = TabController(length: 1, vsync: const TestVSync());

      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i              ');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 400,
              child: TerminalView(
                terminalId: 1,
                settings: settings,
                tabController: tabController,
                index: 0,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TerminalView), findsOneWidget);
      // One isolated layer per row, so a row change damages only that row.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is RepaintBoundary &&
              w.child is CustomPaint &&
              (w.child as CustomPaint).painter is TerminalRowPainter,
        ),
        findsNWidgets(10),
      );
    });

    testWidgets('TerminalView invokes onClosed when terminalStream emits closed terminal', (
      WidgetTester tester,
    ) async {
      final settings = AppSettings(
        fontSize: 14.0,
        fontFamily: 'monospace',
      );
      final tabController = TabController(length: 1, vsync: const TestVSync());

      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i              ');

      bool closedCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 400,
              child: TerminalView(
                terminalId: 1,
                settings: settings,
                tabController: tabController,
                index: 0,
                terminalStream: mockApi.streamController.stream,
                onClosed: () {
                  closedCalled = true;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(closedCalled, isFalse);

      // Now simulate terminal process exit
      mockApi.currentUpdate = _fullUpdate(
        rows: 10,
        cols: 20,
        line: (i) => 'Line $i              ',
        isClosed: true,
      );

      mockApi.streamController.add(1);
      await tester.pump();

      expect(closedCalled, isTrue);
    });

    testWidgets('TerminalTabs removes tab when terminal process terminates', (
      WidgetTester tester,
    ) async {
      final settings = AppSettings(
        fontSize: 14.0,
        fontFamily: 'monospace',
      );

      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i              ');

      await tester.pumpWidget(
        MaterialApp(
          home: TerminalTabs(
            settings: settings,
            onSettingsChanged: (_) {},
            terminalStream: mockApi.streamController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tabs are found by their key ('tab_<id>'); labels show titles now.
      expect(find.byKey(const ValueKey('tab_1')), findsOneWidget);

      // Add a second tab
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tab_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('tab_2')), findsOneWidget);

      // Now close Tab 2 via shell exit simulation
      mockApi.updates[2] = _fullUpdate(
        rows: 10,
        cols: 20,
        line: (i) => 'Line $i              ',
        isClosed: true,
      );

      mockApi.streamController.add(2);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tab_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('tab_2')), findsNothing);
    });

    testWidgets('Inactive TerminalView does not update frame until tab becomes active', (
      WidgetTester tester,
    ) async {
      final settings = AppSettings(
        fontSize: 14.0,
        fontFamily: 'monospace',
      );
      final tabController = TabController(length: 2, vsync: const TestVSync(), initialIndex: 0);

      final initialUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Initial $i           ');
      final updatedUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Updated $i           ');

      bool firstRowStartsWith(Widget widget, String prefix) {
        if (widget is CustomPaint && widget.painter is TerminalRowPainter) {
          final row = (widget.painter as TerminalRowPainter).row;
          return row != null && row.index == 0 && row.text.startsWith(prefix);
        }
        return false;
      }

      mockApi.updates[2] = initialUpdate;

      // Mount Tab 2 with index = 1 (inactive, tabController.index == 0)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 2,
              settings: settings,
              tabController: tabController,
              index: 1,
              terminalStream: mockApi.streamController.stream,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Update mock screen in backend
      mockApi.updates[2] = updatedUpdate;

      // Stream notification for terminalId 2 while tab is inactive
      mockApi.streamController.add(2);
      await tester.pump();

      // State is NOT updated while inactive
      expect(find.byWidgetPredicate((w) => firstRowStartsWith(w, 'Initial')), findsOneWidget);

      // Now switch tab to active
      tabController.index = 1;
      await tester.pump();

      // Screen catches up immediately on active switch
      expect(find.byWidgetPredicate((w) => firstRowStartsWith(w, 'Updated')), findsOneWidget);
    });
  });

  group('Terminal Keyboard Input Resolution Tests', () {
    test('Unmodified cursor and home/end keys resolve to TerminalAppCursorInput with normal and app sequences', () {
      final up = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowUp,
        logicalKey: LogicalKeyboardKey.arrowUp,
        timeStamp: Duration.zero,
      ));
      expect(up, isA<TerminalAppCursorInput>());
      final upResult = up as TerminalAppCursorInput;
      expect(upResult.normalSeq, '\x1b[A');
      expect(upResult.appSeq, '\x1bOA');

      final down = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowDown,
        logicalKey: LogicalKeyboardKey.arrowDown,
        timeStamp: Duration.zero,
      )) as TerminalAppCursorInput;
      expect(down.normalSeq, '\x1b[B');
      expect(down.appSeq, '\x1bOB');

      final right = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowRight,
        logicalKey: LogicalKeyboardKey.arrowRight,
        timeStamp: Duration.zero,
      )) as TerminalAppCursorInput;
      expect(right.normalSeq, '\x1b[C');
      expect(right.appSeq, '\x1bOC');

      final left = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowLeft,
        logicalKey: LogicalKeyboardKey.arrowLeft,
        timeStamp: Duration.zero,
      )) as TerminalAppCursorInput;
      expect(left.normalSeq, '\x1b[D');
      expect(left.appSeq, '\x1bOD');

      final home = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.home,
        logicalKey: LogicalKeyboardKey.home,
        timeStamp: Duration.zero,
      )) as TerminalAppCursorInput;
      expect(home.normalSeq, '\x1b[H');
      expect(home.appSeq, '\x1bOH');

      final end = resolveTerminalInput(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.end,
        logicalKey: LogicalKeyboardKey.end,
        timeStamp: Duration.zero,
      )) as TerminalAppCursorInput;
      expect(end.normalSeq, '\x1b[F');
      expect(end.appSeq, '\x1bOF');
    });

    test('Modified arrow keys resolve to standard xterm modifier sequences', () {
      // Test Shift+ArrowUp (mod = 2)
      final shiftUp = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowUp,
          logicalKey: LogicalKeyboardKey.arrowUp,
          timeStamp: Duration.zero,
        ),
        isShift: true,
      );
      expect(shiftUp, isA<TerminalNormalInput>());
      expect((shiftUp as TerminalNormalInput).text, '\x1b[1;2A');

      // Test Shift+Tab (BackTab)
      final shiftTab = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.tab,
          logicalKey: LogicalKeyboardKey.tab,
          timeStamp: Duration.zero,
        ),
        isShift: true,
      );
      expect((shiftTab as TerminalNormalInput).text, '\x1b[Z');
    });

    // flutter-elinux reports Shift or Caps Lock letters as uppercase keys.
    const upperC = LogicalKeyboardKey(0x43);
    const upperA = LogicalKeyboardKey(0x41);

    test('Ctrl+letter sends the control character for uppercase keys too', () {
      String? send(LogicalKeyboardKey key, PhysicalKeyboardKey physical, {bool shift = false, bool alt = false}) {
        final result = resolveTerminalInput(
          KeyDownEvent(physicalKey: physical, logicalKey: key, timeStamp: Duration.zero),
          isCtrl: true,
          isShift: shift,
          isAlt: alt,
        );
        return (result as TerminalNormalInput?)?.text;
      }

      // Caps Lock on, no Shift: Ctrl+C must still stop the program.
      expect(send(upperC, PhysicalKeyboardKey.keyC), '\x03');
      // Caps Lock off, Shift held: Ctrl+Shift+A sends ^A like other terminals.
      expect(send(upperA, PhysicalKeyboardKey.keyA, shift: true), '\x01');
      expect(send(upperC, PhysicalKeyboardKey.keyC, alt: true), '\x1b\x03');
      // Lowercase keys are unchanged.
      expect(send(LogicalKeyboardKey.keyC, PhysicalKeyboardKey.keyC), '\x03');
      expect(letterOf(LogicalKeyboardKey.keyT), 't');
      expect(letterOf(const LogicalKeyboardKey(0x54)), 't');
      expect(letterOf(LogicalKeyboardKey.digit1), isNull);
      expect(letterOf(LogicalKeyboardKey.enter), isNull);
    });

    test('Critical Ctrl shortcuts for nano, vim, htop, less resolve correctly', () {
      // Ctrl+O (Nano Save)
      final ctrlO = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyO,
          logicalKey: LogicalKeyboardKey.keyO,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlO as TerminalNormalInput).text, '\x0f');

      // Ctrl+X (Nano Exit)
      final ctrlX = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyX,
          logicalKey: LogicalKeyboardKey.keyX,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlX as TerminalNormalInput).text, '\x18');

      // Ctrl+V (Vim Visual Block)
      final ctrlV = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyV,
          logicalKey: LogicalKeyboardKey.keyV,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlV as TerminalNormalInput).text, '\x16');

      // Ctrl+[ (Vim Escape)
      final ctrlEsc = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.bracketLeft,
          logicalKey: LogicalKeyboardKey.bracketLeft,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlEsc as TerminalNormalInput).text, '\x1b');

      // Ctrl+C (SIGINT)
      final ctrlC = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyC,
          logicalKey: LogicalKeyboardKey.keyC,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlC as TerminalNormalInput).text, '\x03');

      // Ctrl+D (EOF)
      final ctrlD = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyD,
          logicalKey: LogicalKeyboardKey.keyD,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlD as TerminalNormalInput).text, '\x04');

      // Ctrl+Z (SIGTSTP)
      final ctrlZ = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyZ,
          logicalKey: LogicalKeyboardKey.keyZ,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlZ as TerminalNormalInput).text, '\x1a');

      // Ctrl+L (Clear screen / redraw)
      final ctrlL = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyL,
          logicalKey: LogicalKeyboardKey.keyL,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlL as TerminalNormalInput).text, '\x0c');

      // Ctrl+ArrowUp (mod = 5)
      final ctrlUp = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowUp,
          logicalKey: LogicalKeyboardKey.arrowUp,
          timeStamp: Duration.zero,
        ),
        isCtrl: true,
      );
      expect((ctrlUp as TerminalNormalInput).text, '\x1b[1;5A');
    });

    test('Standard function keys and navigation keys resolve correctly', () {
      // F1..F4
      expect(
        (resolveTerminalInput(const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.f1,
          logicalKey: LogicalKeyboardKey.f1,
          timeStamp: Duration.zero,
        )) as TerminalNormalInput).text,
        '\x1bOP',
      );
      // F10 (htop quit)
      expect(
        (resolveTerminalInput(const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.f10,
          logicalKey: LogicalKeyboardKey.f10,
          timeStamp: Duration.zero,
        )) as TerminalNormalInput).text,
        '\x1b[21~',
      );
      // Enter and Numpad Enter
      expect(
        (resolveTerminalInput(const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        )) as TerminalNormalInput).text,
        '\r',
      );
      expect(
        (resolveTerminalInput(const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.numpadEnter,
          logicalKey: LogicalKeyboardKey.numpadEnter,
          timeStamp: Duration.zero,
        )) as TerminalNormalInput).text,
        '\r',
      );
      // Backspace
      expect(
        (resolveTerminalInput(const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        )) as TerminalNormalInput).text,
        '\x7f',
      );
    });

    test('Alt combinations prefix escape correctly', () {
      // Alt+X
      final altX = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyX,
          logicalKey: LogicalKeyboardKey.keyX,
          timeStamp: Duration.zero,
        ),
        isAlt: true,
      );
      expect((altX as TerminalNormalInput).text, '\x1bx');

      // Alt+Enter
      final altEnter = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
        isAlt: true,
      );
      expect((altEnter as TerminalNormalInput).text, '\x1b\r');

      // Alt+Backspace
      final altBk = resolveTerminalInput(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        ),
        isAlt: true,
      );
      expect((altBk as TerminalNormalInput).text, '\x1b\x7f');
    });
  });

  group('TerminalView Key Dispatch Widget Tests', () {
    testWidgets('TerminalView dispatches ArrowUp via sendKey with both normal and app sequences', (tester) async {
      mockApi.clearRecords();
      final tabController = TabController(length: 1, vsync: const TestVSync());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 1,
              index: 0,
              tabController: tabController,
              settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
              terminalStream: mockApi.streamController.stream,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();

      expect(mockApi.sentKeys.length, 1);
      expect(mockApi.sentKeys.first.normalSeq, '\x1b[A');
      expect(mockApi.sentKeys.first.appSeq, '\x1bOA');
      expect(mockApi.sentKeys.first.id, 1);
    });

    testWidgets('TerminalView dispatches F10 and Enter via sendInput', (tester) async {
      mockApi.clearRecords();
      final tabController = TabController(length: 1, vsync: const TestVSync());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 1,
              index: 0,
              tabController: tabController,
              settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
              terminalStream: mockApi.streamController.stream,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.pump();
      expect(mockApi.sentInputs.length, 1);
      expect(mockApi.sentInputs.first.input, '\x1b[21~');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(mockApi.sentInputs.length, 2);
      expect(mockApi.sentInputs.last.input, '\r');
    });
  });

  group('Multi-tap selection', () {
    late Offset origin;
    late Size cell;
    String? copied;

    // Row 0 wraps onto row 1; row 4 holds two wide characters with spacers.
    TerminalRow row(int index, String text, {bool wraps = false, List<int> spacers = const []}) {
      final flags = Uint16List(20);
      for (final x in spacers) {
        flags[x] = 512;
      }
      if (wraps) flags[19] = 128;
      // Rust sends one character per column that is not a spacer.
      return TerminalRow(
        index: index,
        text: text.padRight(20 - spacers.length),
        fgColors: Uint32List(20),
        bgColors: Uint32List(20),
        flags: flags,
      );
    }

    Future<void> pumpTerminal(WidgetTester tester) async {
      mockApi.clearRecords();
      copied = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      mockApi.currentUpdate = TerminalUpdate(
        rows: 6,
        cols: 20,
        full: true,
        changedRows: [
          row(0, 'ls -l /usr/local/bin', wraps: true),
          row(1, '/mechanix-terminal'),
          row(2, r'batman@mecha:~$ echo'),
          row(3, 'a b (feat) "x"'),
          row(4, '日本 done', spacers: [1, 3]),
          row(5, ''),
        ],
        cursorX: 0,
        cursorY: 5,
        cursorVisible: true,
        isClosed: false,
      );
      // Another test may have left a screen for terminal 1.
      mockApi.updates[1] = mockApi.currentUpdate!;
      final tabController = TabController(length: 1, vsync: const TestVSync());
      addTearDown(tabController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 1,
              index: 0,
              tabController: tabController,
              settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final first = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is TerminalRowPainter).first;
      final style = (tester.widget<CustomPaint>(first).painter! as TerminalRowPainter).style;
      origin = tester.getTopLeft(first);
      cell = Size(style.cellWidth, style.cellHeight);
    }

    Offset at(int col, int row) => origin + Offset((col + 0.5) * cell.width, (row + 0.5) * cell.height);

    Future<void> taps(WidgetTester tester, Offset position, int count, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
      for (int i = 0; i < count; i++) {
        await tester.tapAt(position, kind: kind);
      }
      await tester.pump();
    }

    TerminalSelectionPainter selection(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<TerminalSelectionPainter>()
        .single;

    ({({int col, int row})? start, ({int col, int row})? end}) selected(WidgetTester tester) =>
        (start: selection(tester).selectionStart, end: selection(tester).selectionEnd);

    testWidgets('double-tap selects a word up to spaces and separators', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(1, 0), 2);
      expect(copied, 'ls');

      await tester.pump(const Duration(milliseconds: 400));
      await taps(tester, at(8, 2), 2, kind: PointerDeviceKind.mouse);
      expect(copied, 'batman@mecha');

      await tester.pump(const Duration(milliseconds: 400));
      await taps(tester, at(6, 3), 2);
      expect(copied, 'feat');
      expect(selected(tester), (start: (col: 5, row: 3), end: (col: 8, row: 3)));
    });

    testWidgets('double-tap keeps a wrapped path whole', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(3, 1), 2);

      expect(selected(tester), (start: (col: 6, row: 0), end: (col: 17, row: 1)));
      expect(copied, '/usr/local/bin/mechanix-terminal');
    });

    testWidgets('double-tap keeps and copies a one-letter word', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(0, 3), 2);

      expect(selected(tester), (start: (col: 0, row: 3), end: (col: 0, row: 3)));
      expect(copied, 'a');
    });

    testWidgets('double-tap on a space selects nothing', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(1, 3), 2);

      expect(selected(tester), (start: null, end: null));
      expect(copied, isNull);
    });

    testWidgets('triple-tap selects the whole wrapped line', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(2, 1), 3);

      expect(selected(tester), (start: (col: 0, row: 0), end: (col: 19, row: 1)));
      expect(copied, 'ls -l /usr/local/bin/mechanix-terminal');
    });

    testWidgets('a fourth quick tap is a single tap again', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(2, 1), 4);

      expect(selected(tester), (start: null, end: null));
    });

    testWidgets('slow taps and mouse clicks on different cells do not count', (tester) async {
      await pumpTerminal(tester);

      await tester.tapAt(at(1, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(at(1, 0));
      await tester.pump();
      expect(selected(tester), (start: null, end: null));

      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(at(8, 2), kind: PointerDeviceKind.mouse);
      await tester.tapAt(at(9, 2), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(selected(tester), (start: null, end: null));
      expect(copied, isNull);
    });

    testWidgets('a second finger tap up to 100 px away still counts as a double-tap', (tester) async {
      await pumpTerminal(tester);

      // Fingers rarely land on the same spot: 40 px apart is well past the
      // 18 px a single touch may move, but within the 100 px between taps.
      await tester.tapAt(at(0, 2));
      await tester.tapAt(at(0, 2) + const Offset(40, 0));
      await tester.pump();

      expect(copied, 'batman@mecha');
    });

    testWidgets('a second finger tap more than 100 px away is a new tap', (tester) async {
      await pumpTerminal(tester);

      await tester.tapAt(at(0, 2));
      await tester.tapAt(at(0, 2) + const Offset(kDoubleTapSlop + 10, 0));
      await tester.pump();

      expect(copied, isNull);
    });

    testWidgets('the double-tap time starts when the first press is released', (tester) async {
      await pumpTerminal(tester);

      // Held for 250 ms, then pressed again 100 ms after release: 350 ms
      // between presses, but within 300 ms of the release.
      final first = await tester.startGesture(at(0, 2), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 250));
      await first.up();
      await tester.pump(const Duration(milliseconds: 100));
      final second = await tester.startGesture(at(0, 2), kind: PointerDeviceKind.mouse);
      await second.up();
      await tester.pump();

      expect(copied, 'batman@mecha');
    });

    testWidgets('a press more than 300 ms after the release is a new tap', (tester) async {
      await pumpTerminal(tester);

      await tester.tapAt(at(0, 2), kind: PointerDeviceKind.mouse);
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await tester.tapAt(at(0, 2), kind: PointerDeviceKind.mouse);
      await tester.pump();

      expect(copied, isNull);
    });

    testWidgets('moving during a double-tap does not shrink the word', (tester) async {
      await pumpTerminal(tester);

      await tester.tapAt(at(8, 2));
      final finger = await tester.startGesture(at(8, 2));
      await finger.moveTo(at(10, 2));
      await finger.up();
      await tester.pump();

      expect(selected(tester), (start: (col: 0, row: 2), end: (col: 11, row: 2)));
      expect(copied, 'batman@mecha');
    });

    testWidgets('wide characters select and copy the right text', (tester) async {
      await pumpTerminal(tester);

      await taps(tester, at(0, 4), 2);
      expect(selected(tester), (start: (col: 0, row: 4), end: (col: 3, row: 4)));
      expect(copied, '日本');

      await tester.pump(const Duration(milliseconds: 400));
      await taps(tester, at(6, 4), 2);
      expect(copied, 'done');

      // A drag across the row copies it in order, with no letters shifted.
      await tester.pump(const Duration(milliseconds: 400));
      final mouse = await tester.startGesture(at(0, 4), kind: PointerDeviceKind.mouse);
      await mouse.moveTo(at(8, 4));
      await mouse.up();
      await tester.pump();
      expect(copied, '日本 done');
    });
  });

  group('Middle-click paste', () {
    late Offset origin;
    late Size cell;
    String? clipboard;

    Future<void> pumpTerminal(WidgetTester tester, {String? text = 'echo hi'}) async {
      mockApi.clearRecords();
      clipboard = text;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return clipboard == null ? null : {'text': clipboard};
        }
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      mockApi.updates[1] = mockApi.currentUpdate!;
      final tabController = TabController(length: 1, vsync: const TestVSync());
      addTearDown(tabController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 1,
              index: 0,
              tabController: tabController,
              settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final first = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is TerminalRowPainter).first;
      final style = (tester.widget<CustomPaint>(first).painter! as TerminalRowPainter).style;
      origin = tester.getTopLeft(first);
      cell = Size(style.cellWidth, style.cellHeight);
    }

    Offset at(int col, int row) => origin + Offset((col + 0.5) * cell.width, (row + 0.5) * cell.height);

    Future<void> middleClick(WidgetTester tester, Offset position) async {
      await tester.tapAt(position, kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
      await tester.pumpAndSettle();
    }

    TerminalSelectionPainter selection(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<TerminalSelectionPainter>()
        .single;

    testWidgets('middle-click pastes the clipboard without selecting', (tester) async {
      await pumpTerminal(tester);

      await middleClick(tester, at(3, 2));

      expect(mockApi.pastes, ['echo hi']);
      expect(selection(tester).selectionStart, isNull);
    });

    testWidgets('middle-click pastes the last selected text and keeps the selection', (tester) async {
      await pumpTerminal(tester);

      final mouse = await tester.startGesture(at(0, 1), kind: PointerDeviceKind.mouse);
      await mouse.moveTo(at(5, 1));
      await mouse.up();
      await tester.pump();
      await middleClick(tester, at(10, 5));

      expect(mockApi.pastes, ['Line 1']);
      expect(selection(tester).selectionStart, (col: 0, row: 1));
      expect(selection(tester).selectionEnd, (col: 5, row: 1));
    });

    testWidgets('middle-click with an empty clipboard sends nothing', (tester) async {
      await pumpTerminal(tester, text: null);
      await middleClick(tester, at(3, 2));

      clipboard = '';
      await middleClick(tester, at(3, 2));

      expect(mockApi.pastes, isEmpty);
    });

    testWidgets('Ctrl+Shift+V still pastes', (tester) async {
      await pumpTerminal(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(mockApi.pastes, ['echo hi']);
    });
  });

  group('Tab titles', () {
    // Shells start in the home folder, so a new tab first shows "~/Work".
    final home = Platform.environment['HOME'] ?? '/home/test';
    const folder = '~/Work';

    Future<void> pumpTabs(WidgetTester tester) async {
      mockApi.cwdValue = '$home/Work';
      addTearDown(() => mockApi.cwdValue = '/home/test');
      mockApi.clearRecords();
      mockApi.updates.clear();
      mockApi.titles.clear();
      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      await tester.pumpWidget(
        MaterialApp(
          home: TerminalTabs(
            settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            onSettingsChanged: (_) {},
            terminalStream: mockApi.streamController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    TabBar tabBar(WidgetTester tester) => tester.widget<TabBar>(find.byType(TabBar));

    /// Terminal ids in tab order, read from the tab keys ('tab_<id>').
    List<int> tabIds(WidgetTester tester) => tabBar(tester)
        .tabs
        .map((t) => int.parse((t.key! as ValueKey<String>).value.substring(4)))
        .toList();

    String label(WidgetTester tester, int id) => tester
        .widget<Text>(find.descendant(of: find.byKey(ValueKey('tab_$id')), matching: find.byType(Text)))
        .data!;

    /// Rust reports a new title for [id] on the next stream event.
    Future<void> setTitle(WidgetTester tester, int id, String title) async {
      mockApi.titles[id] = title;
      mockApi.streamController.add(id);
      // Broadcast events arrive in a microtask after the first frame.
      await tester.pumpAndSettle();
    }

    Future<void> addTab(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Add Tab'));
      await tester.pumpAndSettle();
    }

    test('folder labels show the home folder as ~', () {
      expect(folderTitle('/home/ojas', '/home/ojas'), '~');
      expect(folderTitle('/home/ojas/Work/app', '/home/ojas'), '~/Work/app');
      expect(folderTitle('/home/ojas/Work', '/home/ojas/'), '~/Work');
      expect(folderTitle('/home/ojasx', '/home/ojas'), '/home/ojasx');
      expect(folderTitle('/etc', '/home/ojas'), '/etc');
      expect(folderTitle('/etc', null), '/etc');
      expect(folderTitle(null, '/home/ojas'), '');
    });

    testWidgets('a new tab shows its folder until a title is set', (tester) async {
      await pumpTabs(tester);
      expect(label(tester, tabIds(tester).single), folder);
      expect(find.textContaining('Tab 1'), findsNothing);
    });

    testWidgets('a tab whose folder is unknown is called Terminal', (tester) async {
      await pumpTabs(tester);
      mockApi.cwdValue = null;
      await addTab(tester);

      expect(label(tester, tabIds(tester).last), 'Terminal');
    });

    testWidgets('a title from the shell names only its own tab', (tester) async {
      await pumpTabs(tester);
      await addTab(tester);
      final [first, second] = tabIds(tester);

      await setTitle(tester, second, 'ojas@mecha: ~/Work');
      expect(label(tester, second), 'ojas@mecha: ~/Work');
      expect(label(tester, first), folder);
    });

    testWidgets('a background tab picks up its new title', (tester) async {
      await pumpTabs(tester);
      final first = tabIds(tester).single;
      await addTab(tester);
      expect(tabBar(tester).controller!.index, 1);

      await setTitle(tester, first, 'vim notes.txt');
      expect(label(tester, first), 'vim notes.txt');
    });

    testWidgets('an empty title goes back to the current folder', (tester) async {
      await pumpTabs(tester);
      final id = tabIds(tester).single;
      await setTitle(tester, id, 'htop');
      expect(label(tester, id), 'htop');

      // The shell moved on meanwhile; the label follows the folder it is in now.
      mockApi.cwdValue = '$home/Work/app';
      await setTitle(tester, id, '');
      expect(label(tester, id), '~/Work/app');
    });

    testWidgets('an event without a title change keeps the title', (tester) async {
      await pumpTabs(tester);
      final id = tabIds(tester).single;
      await setTitle(tester, id, '~/Work');

      mockApi.streamController.add(id);
      await tester.pumpAndSettle();
      expect(label(tester, id), '~/Work');
    });

    testWidgets('a long title stays on one line and ends in an ellipsis', (tester) async {
      await pumpTabs(tester);
      final id = tabIds(tester).single;
      await setTitle(tester, id, 'ojas@mecha: ${'/very/long/path' * 10}');

      final text = find.descendant(of: find.byKey(ValueKey('tab_$id')), matching: find.byType(Text));
      final widget = tester.widget<Text>(text);
      expect(widget.maxLines, 1);
      expect(widget.overflow, TextOverflow.ellipsis);
      expect(tester.getSize(text).width, lessThanOrEqualTo(180));
    });

    testWidgets('a title for a closed tab is ignored', (tester) async {
      await pumpTabs(tester);
      await addTab(tester);
      final [first, second] = tabIds(tester);

      await tester.tap(find.descendant(of: find.byKey(ValueKey('tab_$second')), matching: find.byTooltip('Close Tab')));
      await tester.pumpAndSettle();
      await setTitle(tester, second, 'gone');

      expect(tabIds(tester), [first]);
      expect(label(tester, first), folder);
      expect(tester.takeException(), isNull);
    });
  });

  group('Tab and zoom shortcuts', () {
    late AppSettings saved;
    int settingsSaves = 0;

    Future<void> pumpTabs(WidgetTester tester, {double fontSize = 14.0}) async {
      mockApi.clearRecords();
      mockApi.updates.clear();
      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      saved = AppSettings(fontSize: fontSize, fontFamily: 'monospace');
      settingsSaves = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: TerminalTabs(
            settings: saved,
            onSettingsChanged: (_) => settingsSaves++,
            terminalStream: mockApi.streamController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false, bool ctrl = true}) async {
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    TabBar tabBar(WidgetTester tester) => tester.widget<TabBar>(find.byType(TabBar));
    int tabCount(WidgetTester tester) => tabBar(tester).tabs.length;
    int activeTab(WidgetTester tester) => tabBar(tester).controller!.index;
    double fontSize(WidgetTester tester) =>
        tester.widgetList<TerminalView>(find.byType(TerminalView)).first.settings.fontSize;

    testWidgets('Ctrl+Shift+T opens a tab and Ctrl+Shift+W closes the current one', (tester) async {
      await pumpTabs(tester);
      expect(tabCount(tester), 1);

      await press(tester, LogicalKeyboardKey.keyT, shift: true);
      await press(tester, LogicalKeyboardKey.keyT, shift: true);
      expect(tabCount(tester), 3);
      expect(activeTab(tester), 2);

      await press(tester, LogicalKeyboardKey.keyW, shift: true);
      expect(tabCount(tester), 2);
      expect(mockApi.sentInputs, isEmpty);
    });

    testWidgets('holding Ctrl+Shift+T opens only one tab', (tester) async {
      await pumpTabs(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(tabCount(tester), 2);
    });

    testWidgets('next and previous tab wrap around', (tester) async {
      await pumpTabs(tester);
      await press(tester, LogicalKeyboardKey.keyT, shift: true);
      await press(tester, LogicalKeyboardKey.keyT, shift: true);
      expect(activeTab(tester), 2);

      await press(tester, LogicalKeyboardKey.pageDown);
      expect(activeTab(tester), 0);
      await press(tester, LogicalKeyboardKey.pageUp);
      expect(activeTab(tester), 2);
      await press(tester, LogicalKeyboardKey.tab);
      expect(activeTab(tester), 0);
      await press(tester, LogicalKeyboardKey.tab, shift: true);
      expect(activeTab(tester), 2);
      await press(tester, LogicalKeyboardKey.tab, shift: true);
      expect(activeTab(tester), 1);

      expect(mockApi.sentInputs, isEmpty);
    });

    testWidgets('zoom changes the size for all tabs without saving it', (tester) async {
      await pumpTabs(tester);

      await press(tester, LogicalKeyboardKey.equal);
      expect(fontSize(tester), 15);
      await press(tester, LogicalKeyboardKey.equal, shift: true); // Ctrl++
      expect(fontSize(tester), 16);
      await press(tester, LogicalKeyboardKey.numpadAdd);
      expect(fontSize(tester), 17);
      await press(tester, LogicalKeyboardKey.minus);
      expect(fontSize(tester), 16);

      // A new tab uses the zoomed size too.
      await press(tester, LogicalKeyboardKey.keyT, shift: true);
      expect(fontSize(tester), 16);

      await press(tester, LogicalKeyboardKey.digit0);
      expect(fontSize(tester), 14);

      expect(saved.fontSize, 14);
      expect(settingsSaves, 0);
      expect(mockApi.sentInputs, isEmpty);
    });

    testWidgets('zoom stays between 8 and 32 px', (tester) async {
      await pumpTabs(tester, fontSize: 31);
      for (int i = 0; i < 3; i++) {
        await press(tester, LogicalKeyboardKey.equal);
      }
      expect(fontSize(tester), 32);

      await pumpTabs(tester, fontSize: 9);
      for (int i = 0; i < 3; i++) {
        await press(tester, LogicalKeyboardKey.minus);
      }
      expect(fontSize(tester), 8);
    });

    testWidgets('a new size from Settings replaces the zoom; other changes keep it', (tester) async {
      await pumpTabs(tester);
      await press(tester, LogicalKeyboardKey.equal);
      await press(tester, LogicalKeyboardKey.equal);
      expect(fontSize(tester), 16);

      Future<void> applySettings(AppSettings settings) async {
        await tester.pumpWidget(
          MaterialApp(
            home: TerminalTabs(
              settings: settings,
              onSettingsChanged: (_) {},
              terminalStream: mockApi.streamController.stream,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await applySettings(AppSettings(fontSize: 14, fontFamily: 'monospace', colorForeground: '#EEEEEE'));
      expect(fontSize(tester), 16);

      await applySettings(AppSettings(fontSize: 20, fontFamily: 'monospace'));
      expect(fontSize(tester), 20);
    });

    testWidgets('other Ctrl keys still go to the shell', (tester) async {
      await pumpTabs(tester);

      await press(tester, LogicalKeyboardKey.keyL);
      await press(tester, LogicalKeyboardKey.keyC);
      await press(tester, LogicalKeyboardKey.minus, shift: true); // Ctrl+_ (undo in bash)

      expect(mockApi.sentInputs.map((s) => s.input), ['\x0c', '\x03', '\x1f']);
      expect(tabCount(tester), 1);
      expect(fontSize(tester), 14);
    });
  });

  group('Search bar', () {
    Future<void> pumpTerminal(WidgetTester tester) async {
      mockApi.clearRecords();
      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      mockApi.updates[1] = mockApi.currentUpdate!;
      final tabController = TabController(length: 1, vsync: const TestVSync());
      addTearDown(tabController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminalId: 1,
              index: 0,
              tabController: tabController,
              settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> ctrlShift(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    Future<void> openAndType(WidgetTester tester, String text) async {
      await ctrlShift(tester, LogicalKeyboardKey.keyF);
      await tester.enterText(find.byKey(const ValueKey('search_field')), text);
      await tester.pumpAndSettle();
    }

    String counter(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('search_counter'))).data!;
    bool enabled(WidgetTester tester, String name) =>
        tester
            .widget<IconButton>(
              find.descendant(of: find.byKey(ValueKey('search_$name')), matching: find.byType(IconButton)),
            )
            .onPressed !=
        null;
    TerminalSelectionPainter selection(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<TerminalSelectionPainter>()
        .single;
    double terminalHeight(WidgetTester tester) => tester.getSize(find.byType(LayoutBuilder).first).height;

    testWidgets('Ctrl+Shift+F opens the bar at the bottom, focused, and the terminal gets shorter', (tester) async {
      await pumpTerminal(tester);
      final fullHeight = terminalHeight(tester);
      expect(find.byType(TerminalSearchBar), findsNothing);

      await ctrlShift(tester, LogicalKeyboardKey.keyF);

      expect(find.byType(TerminalSearchBar), findsOneWidget);
      expect(terminalHeight(tester), fullHeight - TerminalSearchBar.height);
      expect(tester.getBottomLeft(find.byType(TerminalSearchBar)).dy, tester.getBottomLeft(find.byType(TerminalView)).dy);
      final field = tester.widget<TextField>(find.byKey(const ValueKey('search_field')));
      expect(field.focusNode!.hasFocus, isTrue);
      expect(counter(tester), '');
      expect(enabled(tester, 'previous'), isFalse);
      expect(enabled(tester, 'close'), isTrue);
    });

    testWidgets('typing searches, shows 1/n and selects the first match', (tester) async {
      await pumpTerminal(tester);

      await openAndType(tester, 'error');

      expect(mockApi.searches.last, 'error');
      expect(counter(tester), '1/3');
      expect(selection(tester).selectionStart, (col: 2, row: 0));
      expect(selection(tester).selectionEnd, (col: 4, row: 0));
      expect(enabled(tester, 'previous'), isTrue);
      expect(enabled(tester, 'next'), isTrue);
    });

    testWidgets('no result shows 0/0 and disables the arrows', (tester) async {
      await pumpTerminal(tester);
      mockApi.searchTotal = 0;

      await openAndType(tester, 'xyz');

      expect(counter(tester), '0/0');
      expect(enabled(tester, 'previous'), isFalse);
      expect(enabled(tester, 'next'), isFalse);
      expect(selection(tester).selectionStart, isNull);
    });

    testWidgets('clearing the text blanks the counter and frees the search', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');

      await tester.enterText(find.byKey(const ValueKey('search_field')), '');
      await tester.pumpAndSettle();

      expect(counter(tester), '');
      expect(mockApi.searchClears, 1);
      expect(selection(tester).selectionStart, isNull);
    });

    Future<void> enter(WidgetTester tester, {bool shift = false}) async {
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('Enter goes to the next match from the first, wrapping around', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');
      expect(counter(tester), '1/3');

      await enter(tester);
      expect(counter(tester), '2/3');
      await enter(tester);
      expect(counter(tester), '3/3');
      await enter(tester);
      expect(counter(tester), '1/3');
      expect(mockApi.searchSteps, [false, false, false]);
      expect(selection(tester).selectionStart, (col: 2, row: 0));
    });

    testWidgets('Shift+Enter goes to the previous match, wrapping around', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');

      await enter(tester, shift: true);
      expect(counter(tester), '3/3');
      await enter(tester, shift: true);
      expect(counter(tester), '2/3');
      await enter(tester);
      expect(counter(tester), '3/3');
      expect(mockApi.searchSteps, [true, true, false]);
    });

    testWidgets('the field keeps focus after Enter and "done" does not step again', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');
      final field = tester.widget<TextField>(find.byKey(const ValueKey('search_field')));

      for (int i = 0; i < 3; i++) {
        await enter(tester);
        // flutter-elinux may also report Enter to the field as "done".
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(field.focusNode!.hasFocus, isTrue);
      }

      expect(mockApi.searchSteps, [false, false, false]);
      expect(counter(tester), '1/3');
    });

    testWidgets('arrows and Ctrl+Shift+G/H move like Enter and Shift+Enter', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');

      await tester.tap(find.byKey(const ValueKey('search_next')));
      await tester.pumpAndSettle();
      expect(counter(tester), '2/3');
      await tester.tap(find.byKey(const ValueKey('search_previous')));
      await tester.pumpAndSettle();
      expect(counter(tester), '1/3');
      await ctrlShift(tester, LogicalKeyboardKey.keyG);
      expect(counter(tester), '2/3');
      await ctrlShift(tester, LogicalKeyboardKey.keyH);
      expect(counter(tester), '1/3');

      expect(mockApi.searchSteps, [false, true, false, true]);
    });

    testWidgets('Ctrl+Shift+J clears the highlight and keeps the bar open', (tester) async {
      await pumpTerminal(tester);
      await openAndType(tester, 'error');

      await ctrlShift(tester, LogicalKeyboardKey.keyJ);

      expect(selection(tester).selectionStart, isNull);
      expect(find.byType(TerminalSearchBar), findsOneWidget);
      expect(counter(tester), '1/3');
    });

    for (final close in ['button', 'Esc']) {
      testWidgets('closing with the $close restores the terminal and keeps the match selected', (tester) async {
        await pumpTerminal(tester);
        final fullHeight = terminalHeight(tester);
        await openAndType(tester, 'error');

        if (close == 'button') {
          await tester.tap(find.byKey(const ValueKey('search_close')));
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();

        expect(find.byType(TerminalSearchBar), findsNothing);
        expect(terminalHeight(tester), fullHeight);
        expect(mockApi.searchClears, 1);
        expect(selection(tester).selectionStart, (col: 2, row: 0));

        // Typing goes to the shell again.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        expect(mockApi.sentInputs.map((s) => s.input), ['a']);
      });
    }

    testWidgets('search keys never reach the shell', (tester) async {
      await pumpTerminal(tester);

      await ctrlShift(tester, LogicalKeyboardKey.keyJ);
      await ctrlShift(tester, LogicalKeyboardKey.keyG);
      await ctrlShift(tester, LogicalKeyboardKey.keyH);
      await ctrlShift(tester, LogicalKeyboardKey.keyF);

      expect(mockApi.sentInputs, isEmpty);
      expect(mockApi.sentKeys, isEmpty);
      // G and H do nothing while the bar is closed.
      expect(mockApi.searchSteps, isEmpty);
    });

    testWidgets('each tab keeps its own search', (tester) async {
      mockApi.clearRecords();
      mockApi.updates.clear();
      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      await tester.pumpWidget(
        MaterialApp(
          home: TerminalTabs(
            settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            onSettingsChanged: (_) {},
            terminalStream: mockApi.streamController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await ctrlShift(tester, LogicalKeyboardKey.keyT); // second tab, now active
      await openAndType(tester, 'error');
      expect(find.byType(TerminalSearchBar), findsOneWidget);

      Future<void> ctrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await ctrl(LogicalKeyboardKey.pageUp); // first tab: no bar
      expect(find.byType(TerminalSearchBar), findsNothing);

      await ctrl(LogicalKeyboardKey.pageDown); // back: bar and text still there
      expect(find.byType(TerminalSearchBar), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('search_field'))).controller!.text, 'error');
    });
  });

  group('Uppercase letter keys (Shift or Caps Lock on flutter-elinux)', () {
    LogicalKeyboardKey upper(String letter) => LogicalKeyboardKey(letter.codeUnitAt(0));
    PhysicalKeyboardKey physical(String letter) => switch (letter) {
      'T' => PhysicalKeyboardKey.keyT,
      'W' => PhysicalKeyboardKey.keyW,
      'F' => PhysicalKeyboardKey.keyF,
      'G' => PhysicalKeyboardKey.keyG,
      'H' => PhysicalKeyboardKey.keyH,
      'J' => PhysicalKeyboardKey.keyJ,
      'A' => PhysicalKeyboardKey.keyA,
      _ => PhysicalKeyboardKey.keyC,
    };

    Future<void> pumpTabs(WidgetTester tester) async {
      mockApi.clearRecords();
      mockApi.updates.clear();
      mockApi.currentUpdate = _fullUpdate(rows: 10, cols: 20, line: (i) => 'Line $i'.padRight(20));
      await tester.pumpWidget(
        MaterialApp(
          home: TerminalTabs(
            settings: AppSettings(fontSize: 14.0, fontFamily: 'monospace'),
            onSettingsChanged: (_) {},
            terminalStream: mockApi.streamController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Sends the uppercase key the way flutter-elinux does, with Ctrl (and Shift) held.
    Future<void> press(WidgetTester tester, String letter, {bool shift = true}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      // The 'web' tables accept any key label, so the uppercase key arrives as is.
      await tester.sendKeyEvent(upper(letter), physicalKey: physical(letter), platform: 'web');
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    int tabCount(WidgetTester tester) => tester.widget<TabBar>(find.byType(TabBar)).tabs.length;

    testWidgets('Ctrl+Shift+T and Ctrl+Shift+W open and close tabs', (tester) async {
      await pumpTabs(tester);

      await press(tester, 'T');
      expect(tabCount(tester), 2);
      await press(tester, 'W');
      expect(tabCount(tester), 1);
      expect(mockApi.sentInputs, isEmpty);
    });

    testWidgets('Ctrl+Shift+F/G/H/J control search without typing letters', (tester) async {
      await pumpTabs(tester);

      await press(tester, 'F');
      expect(find.byType(TerminalSearchBar), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('search_field')), 'error');
      await tester.pumpAndSettle();

      await press(tester, 'H');
      await press(tester, 'G');
      expect(mockApi.searchSteps, [true, false]);
      await press(tester, 'J');
      final selection = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<TerminalSelectionPainter>()
          .first;
      expect(selection.selectionStart, isNull);
      expect(mockApi.sentInputs, isEmpty);
    });

    testWidgets('Ctrl+C with Caps Lock and Ctrl+Shift+A send control characters', (tester) async {
      await pumpTabs(tester);

      await press(tester, 'C', shift: false);
      await press(tester, 'A');

      expect(mockApi.sentInputs.map((s) => s.input), ['\x03', '\x01']);
    });
  });
}
