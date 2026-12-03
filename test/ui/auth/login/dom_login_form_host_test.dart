/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/auth/login/dom_login_form_host.dart';
import 'package:crossonic/ui/auth/login/login_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('builds without a visible child on the VM', (tester) async {
    var calls = 0;
    final host = DomLoginFormHost(onSubmit: (username, password) => calls++);

    await tester.pumpWidget(MaterialApp(home: host));

    expect(tester.takeException(), isNull);
    expect(find.byType(DomLoginFormHost), findsOneWidget);
    final box = tester.widget<SizedBox>(
      find.descendant(
        of: find.byType(DomLoginFormHost),
        matching: find.byType(SizedBox),
      ),
    );
    expect(box.child, isNull);
    expect(calls, 0);
  });

  testWidgets('passes its callback through to the host widget', (tester) async {
    void onSubmit(String username, String password) {}
    final host = DomLoginFormHost(onSubmit: onSubmit);

    await tester.pumpWidget(MaterialApp(home: host));

    expect(
      tester.widget<DomLoginFormHost>(find.byType(DomLoginFormHost)).onSubmit,
      same(onSubmit),
    );
  });

  test('maps a DOM submit to the existing username/password LoginData', () {
    final data = domLoginData(username: 'u', password: 'p');

    expect(data.type, AuthType.usernamePassword);
    expect(data.username, 'u');
    expect(data.password, 'p');
    expect(data.apiKey, isNull);
  });
}
