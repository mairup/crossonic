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
// the Flutter form. The widget owns the DOM form's lifecycle and keeps it
// positioned strictly within this widget's measured screen rectangle.
import 'package:crossonic/ui/auth/login/dom_login_form_spec.dart';
import 'package:crossonic/ui/auth/login/login_viewmodel.dart';
import 'package:crossonic/ui/auth/login/web_login_form.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

class DomLoginFormHost extends StatefulWidget {
  final void Function(String username, String password) onSubmit;

  /// Overrides whether this widget reserves vertical layout space and reports
  /// its screen bounds. Defaults to [kIsWeb]; exposed for VM tests.
  final bool? reserveSpace;

  const DomLoginFormHost({
    super.key,
    required this.onSubmit,
    this.reserveSpace,
  });

  @override
  State<DomLoginFormHost> createState() => _DomLoginFormHostState();
}

class _DomLoginFormHostState extends State<DomLoginFormHost>
    with WidgetsBindingObserver {
  final GlobalKey _boxKey = GlobalKey();
  bool _mountedForm = false;
  bool _boundsScheduled = false;
  ScrollPosition? _scrollPosition;

  bool get _reserveSpace => widget.reserveSpace ?? kIsWeb;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    _syncScrollPosition();
    if (isCurrent) {
      if (!_mountedForm) {
        _mountedForm = true;
        mountDomLoginForm(onSubmit: widget.onSubmit);
      }
      _scheduleBoundsUpdate();
    } else if (_mountedForm) {
      _mountedForm = false;
      domLoginFormBounds.value = null;
      unmountDomLoginForm();
    }
  }

  @override
  void didChangeMetrics() {
    if (_mountedForm) {
      _scheduleBoundsUpdate();
    }
  }

  void _syncScrollPosition() {
    final next = Scrollable.maybeOf(context)?.position;
    if (next == _scrollPosition) return;
    _scrollPosition?.removeListener(_scheduleBoundsUpdate);
    _scrollPosition = next;
    _scrollPosition?.addListener(_scheduleBoundsUpdate);
  }

  void _scheduleBoundsUpdate() {
    if (!_reserveSpace || !_mountedForm || _boundsScheduled) return;
    _boundsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _boundsScheduled = false;
      if (!mounted || !_mountedForm) return;
      final renderObject = _boxKey.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;
      final offset = renderObject.localToGlobal(Offset.zero);
      final size = renderObject.size;
      if (size.width <= 0 || size.height <= 0) return;
      domLoginFormBounds.value = DomLoginFormBounds(
        left: offset.dx,
        top: offset.dy,
        width: size.width,
        height: size.height,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.removeListener(_scheduleBoundsUpdate);
    _scrollPosition = null;
    if (_mountedForm) {
      _mountedForm = false;
      unmountDomLoginForm();
    }
    domLoginFormBounds.value = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_mountedForm) {
      _scheduleBoundsUpdate();
    }
    if (!_reserveSpace) {
      return SizedBox.shrink(key: _boxKey);
    }
    return SizedBox(
      key: _boxKey,
      width: double.infinity,
      height: domLoginFormHeight,
    );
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
