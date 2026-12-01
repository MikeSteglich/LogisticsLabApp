/// The selected edge of the network: highlighted as a connection of the solution (orange) - a tap on the header of
/// the edge table removes the highlight, as in the tables of the solution.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:logisticslab_app/app_state.dart';
import 'package:logisticslab_app/main.dart';
import 'package:logisticslab_app/model/scenario.dart';
import 'package:logisticslab_app/ui/map_view.dart';
import 'package:logisticslab_app/ui/theme.dart';

void main() {
  testWidgets('the highlight of an edge: orange, removed by a tap on the table header', (tester) async {
    MapView.showTiles = false;
    SharedPreferences.setMockInitialValues({'language': 'de'});
    tester.view.physicalSize = const Size(1440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = (await tester.runAsync(AppState.create))!;
    state.openScenario(Scenario.parse(File('assets/examples/brandenburg.llab').readAsStringSync()));
    state.scenario.matrix['matrixSource'] = 'beeline';
    await tester.pumpWidget(LogisticsLabApp(state: state));
    state.newNetwork('Direkt');
    await tester.pump();
    await tester.tap(find.text('Alle Verbindungen anlegen'));
    await tester.pump();

    Iterable<Polyline> highlighted() => [
      for (final l in tester.widgetList<PolylineLayer>(find.byWidgetPredicate((w) => w is PolylineLayer)))
        for (final p in l.polylines)
          if (p.color == Ui.highlightMap) p,
    ];

    state.selectEdge(1);
    await tester.pump();
    expect(highlighted().length, 1);

    await tester.tap(find.textContaining('Von '));
    await tester.pump();
    expect(state.selectedEdge, isNull);
    expect(highlighted(), isEmpty);
  });
}
