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
    await tester.pump(DoubleTapRouteGuard.shieldDuration);
  });

  testWidgets('deux fois la même page : une seule reste ouverte', (tester) async {
    await tester.pumpWidget(app());
    Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const _Detail()));
    Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const _Detail()));
    await tester.pumpAndSettle();
    Navigator.of(ctx).pop();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    await tester.pump(DoubleTapRouteGuard.shieldDuration);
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
    await tester.pump(DoubleTapRouteGuard.shieldDuration);
  });

  testWidgets("2e appui juste après l'ouverture d'une page : ignoré", (tester) async {
    var confirms = 0;
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [DoubleTapRouteGuard()],
      builder: (_, child) => TapShield(child: child!),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(c).push(MaterialPageRoute(
                builder: (_) => Scaffold(
                  body: Center(
                    child: ElevatedButton(onPressed: () => confirms++, child: const Text('confirmer')),
                  ),
                ),
              )),
              child: const Text('continuer'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('continuer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300)); // page ouverte, protection active
    expect(find.text('confirmer'), findsOneWidget);
    await tester.tap(find.text('confirmer'), warnIfMissed: false);
    expect(confirms, 0);
    await tester.pumpAndSettle(const Duration(milliseconds: 200)); // protection levée
    await tester.tap(find.text('confirmer'));
    expect(confirms, 1);
    await tester.pump(DoubleTapRouteGuard.shieldDuration);
  });
}
