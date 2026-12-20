/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Captures native desktop back/forward inputs:
/// - Mouse thumb Back/Forward buttons ([kBackMouseButton], [kForwardMouseButton])
/// - Trackpad two-finger horizontal swipes (both [PointerPanZoomUpdateEvent]
///   and smooth horizontal [PointerScrollEvent] emitted by Linux GTK3)
/// - Desktop keyboard shortcuts (Alt+Left/Right, BrowserBack/BrowserForward)
///
/// Horizontal swipes over a horizontally scrollable child (e.g. album
/// carousels) are ignored so normal scrolling is never hijacked.
class DesktopNavigationGestures extends StatefulWidget {
  final VoidCallback onBack;
  final VoidCallback onForward;
  final bool Function() canGoBack;
  final bool Function() canGoForward;
  final Widget child;

  const DesktopNavigationGestures({
    super.key,
    required this.onBack,
    required this.onForward,
    required this.canGoBack,
    required this.canGoForward,
    required this.child,
  });

  @override
  State<DesktopNavigationGestures> createState() =>
      _DesktopNavigationGesturesState();
}

enum _SwipeDirection { back, forward }

class _DesktopNavigationGesturesState extends State<DesktopNavigationGestures> {
  static const double _activationDeadzone = 18.0;
  static const double _triggerThreshold = 90.0;
  static const double _horizontalRatio = 1.5;
  static const Duration _scrollIdleTimeout = Duration(milliseconds: 140);
  static const Duration _cooldownDuration = Duration(milliseconds: 350);

  double _dx = 0;
  double _dy = 0;
  bool _panZoomActive = false;
  bool _horizontalScrollConsumed = false;
  Timer? _scrollIdleTimer;
  Timer? _cooldownTimer;
  bool _inCooldown = false;

  _SwipeDirection? _indicatorDirection;
  double _indicatorProgress = 0;

  @override
  void dispose() {
    _scrollIdleTimer?.cancel();
    _cooldownTimer?.cancel();
    super.dispose();
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    _inCooldown = true;
    _cooldownTimer = Timer(_cooldownDuration, () {
      _inCooldown = false;
    });
  }

  void _triggerBack() {
    if (!widget.canGoBack()) return;
    _startCooldown();
    widget.onBack();
  }

  void _triggerForward() {
    if (!widget.canGoForward()) return;
    _startCooldown();
    widget.onForward();
  }

  void _resetGesture() {
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = null;
    _dx = 0;
    _dy = 0;
    _horizontalScrollConsumed = false;
    if (_indicatorDirection != null || _indicatorProgress != 0) {
      setState(() {
        _indicatorDirection = null;
        _indicatorProgress = 0;
      });
    }
  }

  void _accumulateDelta(double deltaX, double deltaY) {
    if (_inCooldown || _horizontalScrollConsumed) return;
    _dx += deltaX;
    _dy += deltaY.abs();

    if (_dx.abs() < _activationDeadzone || _dx.abs() <= _dy * _horizontalRatio) {
      if (_indicatorDirection != null) {
        setState(() {
          _indicatorDirection = null;
          _indicatorProgress = 0;
        });
      }
      return;
    }

    final direction = _dx > 0 ? _SwipeDirection.back : _SwipeDirection.forward;
    final allowed = direction == _SwipeDirection.back
        ? widget.canGoBack()
        : widget.canGoForward();
    if (!allowed) {
      if (_indicatorDirection != null) {
        setState(() {
          _indicatorDirection = null;
          _indicatorProgress = 0;
        });
      }
      return;
    }

    final progress = (_dx.abs() / _triggerThreshold).clamp(0.0, 1.0);
    if (_indicatorDirection != direction ||
        (_indicatorProgress - progress).abs() > 0.01) {
      setState(() {
        _indicatorDirection = direction;
        _indicatorProgress = progress;
      });
    }
  }

  void _finishGesture() {
    final shouldTrigger =
        !_inCooldown &&
        !_horizontalScrollConsumed &&
        _dx.abs() >= _triggerThreshold &&
        _dx.abs() > _dy * _horizontalRatio;
    final direction = _dx > 0 ? _SwipeDirection.back : _SwipeDirection.forward;
    _resetGesture();
    if (!shouldTrigger) return;
    if (direction == _SwipeDirection.back) {
      _triggerBack();
    } else {
      _triggerForward();
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons & kBackMouseButton != 0) {
      _triggerBack();
    } else if (event.buttons & kForwardMouseButton != 0) {
      _triggerForward();
    }
  }

  void _onPointerPanZoomStart(PointerPanZoomStartEvent event) {
    _panZoomActive = true;
    _resetGesture();
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (!_panZoomActive) return;
    _accumulateDelta(event.panDelta.dx, event.panDelta.dy);
  }

  void _onPointerPanZoomEnd(PointerPanZoomEndEvent event) {
    if (!_panZoomActive) return;
    _panZoomActive = false;
    _finishGesture();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollInertiaCancelEvent) {
      _resetGesture();
      return;
    }
    if (event is! PointerScrollEvent || _panZoomActive) return;
    if (event.scrollDelta.dx == 0 && _dx == 0) return;

    // On Linux GTK3, smooth trackpad horizontal scroll emits scrollDelta.dx
    // with opposite sign to panDelta.dx (negative dx = fingers moving right =
    // navigate back under natural scrolling).
    _accumulateDelta(-event.scrollDelta.dx, event.scrollDelta.dy);
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(_scrollIdleTimeout, _finishGesture);
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis == Axis.horizontal &&
        notification is ScrollUpdateNotification &&
        (notification.scrollDelta?.abs() ?? 0) > 0) {
      _horizontalScrollConsumed = true;
      if (_indicatorDirection != null) {
        setState(() {
          _indicatorDirection = null;
          _indicatorProgress = 0;
        });
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            _triggerBack,
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            _triggerForward,
        const SingleActivator(LogicalKeyboardKey.browserBack): _triggerBack,
        const SingleActivator(LogicalKeyboardKey.goBack): _triggerBack,
        const SingleActivator(LogicalKeyboardKey.browserForward):
            _triggerForward,
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointerDown,
          onPointerPanZoomStart: _onPointerPanZoomStart,
          onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
          onPointerPanZoomEnd: _onPointerPanZoomEnd,
          onPointerSignal: _onPointerSignal,
          child: Stack(
            children: [
              widget.child,
              if (_indicatorDirection != null)
                _SwipeEdgeIndicator(
                  direction: _indicatorDirection!,
                  progress: _indicatorProgress,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwipeEdgeIndicator extends StatelessWidget {
  final _SwipeDirection direction;
  final double progress;

  const _SwipeEdgeIndicator({required this.direction, required this.progress});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ready = progress >= 1.0;
    final isBack = direction == _SwipeDirection.back;
    final offset = -28.0 + (44.0 * progress);

    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: isBack ? Alignment.centerLeft : Alignment.centerRight,
          child: Transform.translate(
            offset: Offset(isBack ? offset : -offset, 0),
            child: Opacity(
              opacity: (0.35 + 0.65 * progress).clamp(0.0, 1.0),
              child: Transform.scale(
                scale: 0.8 + 0.2 * progress,
                child: Material(
                  elevation: ready ? 4 : 2,
                  shape: const CircleBorder(),
                  color: ready
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHigh,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Icon(
                      isBack
                          ? Icons.arrow_back_rounded
                          : Icons.arrow_forward_rounded,
                      size: 22,
                      color: ready
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
