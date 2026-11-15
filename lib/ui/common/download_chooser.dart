/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/ui/common/download_chooser_viewmodel.dart';
import 'package:material_ui/material_ui.dart';

class DownloadChooser {
  static const double _wideBreakpoint = 600;
  static const double _margin = 8;

  /// Opens the chooser for [choices] and resolves to the choice that was saved,
  /// or null when the user dismissed it. One extra press commits.
  ///
  /// [cursor] is the global position of the pointer press that opened the
  /// chooser; it is used by the wide layout only (the narrow bottom sheet is
  /// unaffected).
  ///
  /// [subtitle] is the muted attribution line under [title] (`Artist · Album`),
  /// omitted when the song names neither.
  static Future<DownloadChoice?> show(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<DownloadChoice> choices,
    required DownloadTransfer transfer,
    Rect? anchor,
    Offset? cursor,
  }) {
    return _show(
      context,
      title: title,
      subtitle: subtitle,
      choices: choices,
      transfer: transfer,
      anchor: anchor,
      cursor: cursor,
    );
  }

  /// One format on offer, so there is nothing to choose: the card opens
  /// straight into the transfer and stays up while the bytes arrive. Without it
  /// a single-choice save is silent until the platform save dialog appears, and
  /// a server-side transcode leaves the user looking at an unchanged screen for
  /// as long as the transfer takes. Cancel, the retry after a failure and the
  /// byte progress are the same card as the chooser's.
  static Future<DownloadChoice?> showSaving(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<DownloadChoice> choices,
    required DownloadTransfer transfer,
    Rect? anchor,
    Offset? cursor,
  }) {
    assert(choices.length == 1);
    return _show(
      context,
      title: title,
      subtitle: subtitle,
      choices: choices,
      transfer: transfer,
      anchor: anchor,
      cursor: cursor,
      autoStart: choices.first,
    );
  }

  static Future<DownloadChoice?> _show(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<DownloadChoice> choices,
    required DownloadTransfer transfer,
    Rect? anchor,
    Offset? cursor,
    DownloadChoice? autoStart,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    // a transfer in flight is not a question to dismiss with a stray tap
    final dismissible = autoStart == null;
    if (width < _wideBreakpoint) {
      return showModalBottomSheet<DownloadChoice>(
        context: context,
        backgroundColor: Colors.transparent,
        isDismissible: dismissible,
        enableDrag: dismissible,
        builder: (context) {
          return _DownloadChooserContent(
            title: title,
            subtitle: subtitle,
            choices: choices,
            transfer: transfer,
            wide: false,
            autoStart: autoStart,
          );
        },
      );
    }

    return showGeneralDialog<DownloadChoice>(
      context: context,
      barrierDismissible: dismissible,
      barrierLabel: title,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (context, animation, secondaryAnimation) {
        return _DownloadChooserLayout(
          cursor: cursor,
          anchor: anchor,
          child: _DownloadChooserContent(
            title: title,
            subtitle: subtitle,
            choices: choices,
            transfer: transfer,
            wide: true,
            autoStart: autoStart,
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        return FadeTransition(opacity: animation, child: child);
      },
    );
  }
}

/// Places the card at [cursor] (or below [anchor], or centred) on the wide
/// layout, clamped into the screen.
class _DownloadChooserLayout extends StatelessWidget {
  final Rect? anchor;
  final Offset? cursor;
  final Widget child;

  const _DownloadChooserLayout({
    required this.anchor,
    required this.cursor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return CustomSingleChildLayout(
      delegate: _OverlayPositionDelegate(cursor: cursor, anchor: anchor),
      child: child,
    );
  }
}

class _OverlayPositionDelegate extends SingleChildLayoutDelegate {
  final Rect? anchor;
  final Offset? cursor;

  const _OverlayPositionDelegate({required this.anchor, required this.cursor});

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    const margin = DownloadChooser._margin;
    return BoxConstraints.loose(constraints.biggest)
        .deflate(const EdgeInsets.all(margin));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const margin = DownloadChooser._margin;
    final cursor = this.cursor;
    if (cursor != null) {
      // centred under the pointer, flipped above it when it would overflow the
      // bottom, and clamped into the screen in both axes
      var top = cursor.dy + 12;
      if (top + childSize.height > size.height - margin) {
        top = cursor.dy - childSize.height - 12;
      }
      return Offset(
        (cursor.dx - childSize.width / 2).clamp(
          margin,
          size.width - childSize.width - margin,
        ),
        top.clamp(margin, size.height - childSize.height - margin),
      );
    }
    final anchor = this.anchor;
    final double left;
    final double top;
    if (anchor == null) {
      left = (size.width - childSize.width) / 2;
      top = (size.height - childSize.height) / 2;
    } else {
      final onRightHalf = anchor.center.dx > size.width / 2;
      left = onRightHalf ? anchor.right - childSize.width : anchor.left;
      top = anchor.bottom + margin;
    }
    return Offset(
      left.clamp(margin, size.width - childSize.width - margin),
      top.clamp(margin, size.height - childSize.height - margin),
    );
  }

  @override
  bool shouldRelayout(_OverlayPositionDelegate oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.cursor != cursor;
}

class _DownloadChooserContent extends StatefulWidget {
  final String title;

  /// The muted attribution line under the title (`Artist · Album`), null when
  /// the song names neither.
  final String? subtitle;
  final List<DownloadChoice> choices;
  final DownloadTransfer transfer;

  /// Wide: equal boxes side by side. Narrow: full-width rows stacked.
  final bool wide;

  /// Starts the transfer as soon as the card is up (single-choice saves have
  /// nothing to ask first).
  final DownloadChoice? autoStart;

  const _DownloadChooserContent({
    required this.title,
    this.subtitle,
    required this.choices,
    required this.transfer,
    required this.wide,
    this.autoStart,
  });

  @override
  State<_DownloadChooserContent> createState() =>
      _DownloadChooserContentState();
}

class _DownloadChooserContentState extends State<_DownloadChooserContent> {
  late final DownloadChooserViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = DownloadChooserViewModel(
      title: widget.title,
      choices: widget.choices,
      transfer: widget.transfer,
    );
    _viewModel.addListener(_onChanged);
    final autoStart = widget.autoStart;
    if (autoStart != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _viewModel.save(autoStart);
      });
    }
  }

  @override
  void dispose() {
    _viewModel.removeListener(_onChanged);
    _viewModel.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    if (widget.autoStart != null &&
        _viewModel.phase == DownloadChooserPhase.idle) {
      // the transfer was cancelled: there is no choice left to offer
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pop();
      });
      return;
    }
    setState(() {});
    if (_viewModel.phase == DownloadChooserPhase.done) {
      final choice = _viewModel.choice;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pop(choice);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = Material(
      color: theme.colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _buildBody(context),
        ),
      ),
    );

    if (widget.wide) {
      // no Align here: the card must keep its intrinsic width so the layout
      // delegate can place it against the pressed row
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: card,
      );
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(DownloadChooser._margin),
        child: card,
      ),
    );
  }

  List<Widget> _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    switch (_viewModel.phase) {
      case DownloadChooserPhase.idle:
        return [
          Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    if (widget.subtitle case final subtitle?)
                      _subtitleLine(context, subtitle),
                  ],
                ),
              ),
              IconButton(
                // dismissal is not only the barrier tap: the card is a popup
                tooltip: "Close",
                icon: const Icon(Icons.close, size: 18),
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (widget.wide)
            _buildChoicesRow(context)
          else
            _buildChoicesColumn(context),
        ];
      case DownloadChooserPhase.saving:
      case DownloadChooserPhase.done:
        return _buildSaving(context);
      case DownloadChooserPhase.error:
        return _buildError(context);
    }
  }

  /// The muted attribution line under the title: one line, so a long
  /// artist/album ellipsises instead of wrapping or crowding the close button.
  Widget _subtitleLine(BuildContext context, String subtitle) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _choiceBox(BuildContext context, DownloadChoice choice, Widget label) {
    final theme = Theme.of(context);
    final hint = downloadSizeHint(choice);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _viewModel.save(choice),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              label,
              if (hint != null) ...[
                const SizedBox(height: 2),
                Text(hint, style: theme.textTheme.bodySmall),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChoicesRow(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < widget.choices.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 150),
              child: _choiceBox(
                context,
                widget.choices[i],
                Text(
                  widget.choices[i].label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildChoicesColumn(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widget.choices.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          _choiceBox(
            context,
            widget.choices[i],
            Text(widget.choices[i].label, style: theme.textTheme.titleMedium),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildSaving(BuildContext context) {
    final theme = Theme.of(context);
    final label = _viewModel.choice?.label ?? widget.title;
    final progress = _viewModel.progress;
    final total = _viewModel.totalBytes;
    final received = _formatBytes(_viewModel.receivedBytes);
    final bytesText = total == null
        ? received
        : '$received / ${_formatBytes(total)}';
    return [
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall,
      ),
      // the card keeps the song's identity while the bytes arrive
      if (widget.subtitle case final subtitle?)
        _subtitleLine(context, subtitle),
      const SizedBox(height: 12),
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(value: progress),
      ),
      const SizedBox(height: 8),
      Text(bytesText, style: theme.textTheme.bodySmall),
      const SizedBox(height: 4),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: _viewModel.cancel,
          child: const Text("Cancel"),
        ),
      ),
    ];
  }

  List<Widget> _buildError(BuildContext context) {
    final theme = Theme.of(context);
    return [
      Text(_viewModel.errorMessage ?? "", style: theme.textTheme.bodyMedium),
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            // dismiss closes the chooser: the user does not want to retry
            onPressed: () {
              _viewModel.dismissError();
              Navigator.of(context).pop();
            },
            child: const Text("Dismiss"),
          ),
          TextButton(onPressed: _viewModel.retry, child: const Text("Retry")),
        ],
      ),
    ];
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} kB';
  }
}
