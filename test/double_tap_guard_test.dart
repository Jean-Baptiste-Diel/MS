import 'package:booking_system_flutter/utils/double_tap_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Detail extends StatelessWidget {
  const _Detail();
  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('detail'));
}

void main() {
  late BuildContext ctx;
  Widget app() => MaterialApp(
        navigatorObservers: [DoubleTapRouteGuard()],
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: Text('home'));
        }),
      );

  testWidgets('deux fois la même fiche : une seule reste ouverte', (tester) async {
    await tester.pumpWidget(app());
    final first = showModalBottomSheet<bool>(context: ctx, builder: (_) => const Text('fiche'));
    final second = showModalBottomSheet<bool>(context: ctx, builder: (_) => const Text('fiche'));
    await tester.pumpAndSettle();
    expect(find.text('fiche'), findsOneWidget);
    expect(await second, isNull);
    Navigator.of(ctx).pop(true);
    await tester.pumpAndSettle();
    expect(await first, isTrue);
  });

  testWidgets('deux fois la même page : une seule reste ouverte', (tester) async {
    await tester.pumpWidget(app());
    Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const _Detail()));
    Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const _Detail()));
    await tester.pumpAndSettle();
    Navigator.of(ctx).pop();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('fiche rouverte après fermeture : autorisée', (tester) async {
    await tester.pumpWidget(app());
    showModalBottomSheet<bool>(context: ctx, builder: (_) => const Text('fiche'));
    await tester.pumpAndSettle();
    Navigator.of(ctx).pop();
    await tester.pumpAndSettle();
    showModalBottomSheet<bool>(context: ctx, builder: (_) => const Text('fiche'));
    await tester.pumpAndSettle();
    expect(find.text('fiche'), findsOneWidget);
  });
}
