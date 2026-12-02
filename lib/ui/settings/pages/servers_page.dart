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
    if (authenticated || !context.mounted) return;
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
                    for (var i = 0; i < servers.length; i++)
                      ListTile(
                        leading: Icon(
                          servers[i].id == viewModel.activeServerId
                              ? Icons.check_circle
                              : Icons.dns_outlined,
                        ),
                        title: Text(servers[i].uri.host),
                        subtitle: Text(
                          viewModel.isAuthenticated(servers[i].id)
                              ? "Signed in"
                              : "Not signed in",
                        ),
                        trailing: i < servers.length - 1
                            ? IconButton(
                                icon: const Icon(Icons.delete_outline),
                                tooltip: "Remove server",
                                onPressed: () => _remove(context, servers[i]),
                              )
                            : null,
                        onTap: () => _select(context, viewModel, servers[i]),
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
