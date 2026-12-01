/// A paste of addresses with a server that refuses the API key: the app asks for the key instead of skipping every
/// row as "address not found" - nothing is pasted; another error of the server is shown.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:logisticslab_app/app_state.dart';
import 'package:logisticslab_app/backend/backend.dart';
import 'package:logisticslab_app/main.dart';
import 'package:logisticslab_app/model/scenario.dart';
import 'package:logisticslab_app/ui/map_view.dart';

void main() {
  testWidgets('a paste with a refused API key: the key asked for, nothing pasted', (tester) async {
    HttpOverrides.global = null; // real requests to the server of the test
    MapView.showTiles = false;
    SharedPreferences.setMockInitialValues({'language': 'de'});
    tester.view.physicalSize = const Size(1440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final keys = <String?>[];
    var status = 401; // the answer of the server
    final server = (await tester.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      keys.add(r.headers.value('X-API-Key'));
      await r.drain<void>();
      r.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'message': status == 401 ? 'invalid api key' : 'internal error'}));
      await r.response.close();
    });

    final state = (await tester.runAsync(AppState.create))!;
    await tester.runAsync(
      () => state.setBackendSettings(
        defaultBackendSettings().copyWith(remote: true, url: 'http://127.0.0.1:${server.port}/v1/', apiKey: ''),
      ),
    );
    state.openScenario(Scenario.parse(File('assets/examples/brandenburg.llab').readAsStringSync()));
    state.scenario.matrix['matrixSource'] = 'beeline';
    final before = state.scenario.nodes.length;

    // the dialog: the key asked for
    state.tab = DataTab.nodes;
    await tester.pumpWidget(LogisticsLabApp(state: state));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.table_view_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Knoten einfügen (aus Excel) …'));
    for (var i = 0; i < 10 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }
    await tester.enterText(
      find.byType(TextField).last,
      'Name\tAdresse\tBedarf\nTH Wildau\tHochschulring 1, Wildau\t5\n',
    );
    await tester.pumpAndSettle();

    // the request answered (a new one: [asked]) and the next dialog over the paste dialog
    Future<void> settle({int asked = 0}) async {
      for (var i = 0; i < 60 && (keys.length <= asked || find.byType(AlertDialog).evaluate().length < 2); i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      // the dialog before closed, the new one opened
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.tap(find.text('Übernehmen'));
    await settle();
    expect(find.textContaining('Der Server verlangt einen API-Key'), findsOneWidget);
    expect(find.text('Übernehmen und Adressen suchen'), findsOneWidget);

    // a wrong key: sent, refused again
    await tester.enterText(find.byType(TextField).last, 'falsch');
    final asked = keys.length;
    await tester.tap(find.text('Übernehmen und Adressen suchen'));
    await settle(asked: asked);
    expect(keys.last, 'falsch');
    expect(find.textContaining('nicht angenommen'), findsOneWidget);
    await tester.tap(find.text('Abbrechen').last);
    await tester.pump(const Duration(milliseconds: 400));
    // the paste dialog still open, nothing pasted
    expect(find.text('Knoten einfügen (aus Excel) …'), findsOneWidget);
    expect(state.scenario.nodes.length, before);

    // another error of the server: shown, not "address not found"
    status = 500;
    final before500 = keys.length;
    await tester.tap(find.text('Übernehmen'));
    await settle(asked: before500);
    expect(find.textContaining('Die Adressen konnten nicht gesucht werden'), findsOneWidget);
    expect(find.textContaining('Es wurde nichts eingefügt.'), findsOneWidget);
    expect(state.scenario.nodes.length, before);
    await tester.runAsync(() => state.setBackendSettings(defaultBackendSettings()));
  });
}
