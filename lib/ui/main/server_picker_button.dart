/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Compact server/source switcher shown in the Home AppBar title.
///
/// Lets the user switch directly between configured remote servers and the
/// on-device Local library (on native platforms), or add a new server.
class ServerPickerButton extends StatelessWidget {
  static const String _addServerValue = "__add_server__";

  const ServerPickerButton({super.key});

  String _labelOf(ServerConfig server) =>
      server.isLocal ? server.label : server.uri.host;

  Future<void> _onSelected(
    BuildContext context,
    AuthRepository auth,
    String value,
  ) async {
    if (value == _addServerValue) {
      await context.router.push(const ConnectServerRoute());
      return;
    }
    if (value == auth.activeServerId) return;
    final server = auth.servers.where((s) => s.id == value).firstOrNull;
    if (server == null) return;
    final authenticated = auth.isServerAuthenticated(server.id);
    await auth.setActiveServer(server.id);
    if (authenticated || server.isLocal) return;
    // Allow reevaluateListenable / AuthGuard to complete its redirect before
    // deciding whether we still need to push LoginRoute.
    await Future<void>.microtask(() {});
    if (!context.mounted) return;
    if (context.router.stack.any((r) => r.name == LoginRoute.name)) return;
    await context.router.push(const LoginRoute());
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.read<AuthRepository>();
    return ListenableBuilder(
      listenable: auth,
      builder: (context, _) {
        final servers = auth.servers
            .where((s) => !kIsWeb || !s.isLocal)
            .toList();
        if (servers.isEmpty) {
          return const Text("Home");
        }
        final activeId = auth.activeServerId;
        final active =
            servers.where((s) => s.id == activeId).firstOrNull ?? servers.first;
        final theme = Theme.of(context);
        return PopupMenuButton<String>(
          tooltip: "Switch server",
          position: PopupMenuPosition.under,
          onSelected: (value) => _onSelected(context, auth, value),
          itemBuilder: (context) => [
            for (final server in servers)
              PopupMenuItem<String>(
                value: server.id,
                child: Row(
                  children: [
                    Icon(
                      server.id == active.id
                          ? Icons.check
                          : server.isLocal
                          ? Icons.folder_outlined
                          : Icons.dns_outlined,
                      size: 20,
                      color: server.id == active.id
                          ? theme.colorScheme.primary
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _labelOf(server),
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (!server.isLocal &&
                              !auth.isServerAuthenticated(server.id))
                            Text(
                              "Not signed in",
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const PopupMenuDivider(),
            const PopupMenuItem<String>(
              value: _addServerValue,
              child: Row(
                children: [
                  Icon(Icons.add, size: 20),
                  SizedBox(width: 12),
                  Text("Add server"),
                ],
              ),
            ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _labelOf(active),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.arrow_drop_down),
              ],
            ),
          ),
        );
      },
    );
  }
}
