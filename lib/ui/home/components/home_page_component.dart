/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';

/// The subtle "updating" state of a home section painted from a stale
/// snapshot: a thin indeterminate bar above the content while the background
/// refresh settles. The content stays fully painted — the bar never replaces
/// it, and a section whose snapshot is fresh (or whose content came from the
/// load itself) renders unchanged.
Widget withHomeSnapshotUpdatingBar({
  required bool stale,
  required Widget sliver,
}) {
  if (!stale) return sliver;
  return SliverMainAxisGroup(
    slivers: [
      const SliverToBoxAdapter(
        child: SizedBox(
          height: 3,
          child: LinearProgressIndicator(minHeight: 3),
        ),
      ),
      sliver,
    ],
  );
}

class HomePageComponent extends StatelessWidget {
  final String text;
  final PageRouteInfo? route;
  final Widget sliver;

  const HomePageComponent({
    super.key,
    required this.text,
    required this.route,
    required this.sliver,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: TextButton(
            onPressed: route != null
                ? () {
                    context.router.push(route!);
                  }
                : null,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.onSurface,
              textStyle: theme.textTheme.headlineSmall!.copyWith(fontSize: 20),
            ),
            child: Row(
              children: [
                Text(
                  text,
                  style: theme.textTheme.headlineSmall!.copyWith(fontSize: 20),
                ),
                if (route != null)
                  Icon(
                    Icons.arrow_forward_ios,
                    color: theme.colorScheme.onSurface,
                  ),
              ],
            ),
          ),
        ),
        sliver,
      ],
    );
  }
}
