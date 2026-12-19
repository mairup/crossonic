/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/common/dialogs/confirmation.dart';
import 'package:crossonic/ui/settings/pages/servers_viewmodel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class ServersPage extends StatelessWidget {
  const ServersPage({super.key});

  /// Makes [server] the active server. A server that is not signed in takes
  /// the user to the login page, whose login runs against the server just
  /// activated and returns to the app once it succeeds.
  Future<void> _select(
    BuildContext context,
    ServersViewModel viewModel,
    ServerConfig server,
  ) async {
    final authenticated = viewModel.isAuthenticated(server.id);
    await viewModel.setActive(server.id);
    if (authenticated || server.isLocal) return;
    // Allow reevaluateListenable / AuthGuard to complete its redirect before
    // deciding whether we still need to push LoginRoute.
    await Future<void>.microtask(() {});
    if (!context.mounted) return;
    if (context.router.stack.any((r) => r.name == LoginRoute.name)) return;
    await context.router.push(const LoginRoute());
  }

  Future<void> _remove(BuildContext context, ServerConfig server) async {
    final confirmed = await ConfirmationDialog.showYesNo(
      context,
      title: "Remove server?",
      message: "Crossonic will forget ${server.label} and its login.",
    );
    if (!(confirmed ?? false) || !context.mounted) return;
    await context.read<ServersViewModel>().remove(server.id);
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (context) => ServersViewModel(authRepository: context.read()),
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text("Servers")),
          body: SafeArea(
            child: Consumer<ServersViewModel>(
              builder: (context, viewModel, _) {
                final servers = viewModel.servers;
                return ListView(
                  children: [
                    for (final server in servers)
                      ListTile(
                        leading: Icon(
                          server.id == viewModel.activeServerId
                              ? Icons.check_circle
                              : server.isLocal
                              ? Icons.folder_outlined
                              : Icons.dns_outlined,
                        ),
                        title: Text(
                          server.isLocal ? server.label : server.uri.host,
                        ),
                        subtitle: Text(
                          server.isLocal
                              ? "On this device"
                              : viewModel.isAuthenticated(server.id)
                              ? "Signed in"
                              : "Not signed in",
                        ),
                        trailing: !server.isLocal
                            ? IconButton(
                                icon: const Icon(Icons.delete_outline),
                                tooltip: "Remove server",
                                onPressed: () => _remove(context, server),
                              )
                            : null,
                        onTap: () => _select(context, viewModel, server),
                      ),
                    const Divider(),
                    ListTile(
                      leading: const Icon(Icons.add),
                      title: const Text("Add server"),
                      onTap: () =>
                          context.router.push(const ConnectServerRoute()),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}
