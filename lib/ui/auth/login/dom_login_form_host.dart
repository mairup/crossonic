/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// This host exists because canvaskit renders Flutter text fields as canvas,
// so Bitwarden and Chrome's password manager find no inputs on the login
// page. On web the login form must be real DOM inputs; native platforms keep
// the Flutter form. The widget owns only the DOM form's lifecycle.
import 'package:crossonic/ui/auth/login/login_viewmodel.dart';
import 'package:crossonic/ui/auth/login/web_login_form.dart';
import 'package:material_ui/material_ui.dart';

class DomLoginFormHost extends StatefulWidget {
  final void Function(String username, String password) onSubmit;

  const DomLoginFormHost({super.key, required this.onSubmit});

  @override
  State<DomLoginFormHost> createState() => _DomLoginFormHostState();
}

class _DomLoginFormHostState extends State<DomLoginFormHost> {
  @override
  void initState() {
    super.initState();
    mountDomLoginForm(onSubmit: widget.onSubmit);
  }

  @override
  void dispose() {
    unmountDomLoginForm();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}

LoginData domLoginData({required String username, required String password}) {
  return LoginData(
    type: AuthType.usernamePassword,
    username: username,
    password: password,
    apiKey: null,
  );
}
