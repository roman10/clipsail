import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/shared/widgets/page_content.dart';

void main() {
  testWidgets('reflows at narrow widths and large text with focus intact', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1280);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final scale = ValueNotifier(TextScaler.noScaling);
    addTearDown(scale.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => ValueListenableBuilder(
          valueListenable: scale,
          child: child,
          builder: (context, textScaler, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: PageContent.media(
            header: const [Text('Header')],
            primary: [
              Builder(
                builder: (context) => Text(
                  usesWideMediaLayout(context) ? 'Wide preview' : 'Preview',
                ),
              ),
            ],
            secondary: [TextField(focusNode: focus)],
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    final widePreview = find.text('Wide preview');
    expect(tester.getTopLeft(widePreview).dy, tester.getTopLeft(field).dy);
    expect(
      tester.getTopLeft(widePreview).dx,
      lessThan(tester.getTopLeft(field).dx),
    );
    await tester.tap(field);
    await tester.enterText(field, 'Retained draft');
    await tester.pump();

    tester.view.physicalSize = const Size(420, 800);
    await tester.pump();
    final preview = find.text('Preview');
    expect(tester.getTopLeft(preview).dx, tester.getTopLeft(field).dx);
    expect(
      tester.getBottomLeft(preview).dy,
      lessThanOrEqualTo(tester.getTopLeft(field).dy),
    );
    expect(focus.hasFocus, isTrue);
    expect(find.text('Retained draft'), findsOneWidget);

    tester.view.physicalSize = const Size(800, 1280);
    scale.value = const TextScaler.linear(2);
    await tester.pump();
    expect(tester.getTopLeft(preview).dx, tester.getTopLeft(field).dx);
    expect(
      tester.getBottomLeft(preview).dy,
      lessThanOrEqualTo(tester.getTopLeft(field).dy),
    );
    expect(focus.hasFocus, isTrue);
    expect(find.text('Retained draft'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
