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

/// Management only: the merged home renders every source, so there is no
/// browsing source to pick here. The page lists each source's sign-in state
/// read-only and offers adding (which starts the new server's login) and
/// removing servers.
@RoutePage()
class ServersPage extends StatelessWidget {
  const ServersPage({super.key});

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
                        // read-only state row: no tap-to-activate, no
                        // selection marker — the home does not depend on a
                        // chosen source
                        leading: Icon(
                          server.isLocal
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