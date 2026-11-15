/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/form_page_body.dart';
import 'package:crossonic/ui/playlists/update/update_playlist_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:form_builder_validators/form_builder_validators.dart';
import 'package:provider/provider.dart';

@RoutePage()
class UpdatePlaylistPage extends StatefulWidget {
  final String playlistId;
  final String playlistName;
  final String playlistDescription;

  const UpdatePlaylistPage({
    super.key,
    @PathParam("id") required this.playlistId,
    this.playlistName = "",
    this.playlistDescription = "",
  });

  @override
  State<UpdatePlaylistPage> createState() => _UpdatePlaylistPageState();
}

class _UpdatePlaylistPageState extends State<UpdatePlaylistPage> {
  final _formKey = GlobalKey<FormBuilderState>();

  late final UpdatePlaylistViewModel _viewModel;

  bool _loadedValuesApplied = false;

  @override
  void initState() {
    super.initState();
    _viewModel = UpdatePlaylistViewModel(
      playlistRepository: context.read(),
      playlistId: widget.playlistId,
    );
    // initialValues only cover the args path of an in-app push. On a cold
    // boot of /playlist/update/<id> the args are empty, so the form gets
    // filled from the playlist the view model loads.
    _viewModel.addListener(_applyLoadedValues);
  }

  @override
  void dispose() {
    _viewModel.removeListener(_applyLoadedValues);
    _viewModel.dispose();
    super.dispose();
  }

  void _applyLoadedValues() {
    if (_loadedValuesApplied || _viewModel.loading) {
      return;
    }
    final form = _formKey.currentState;
    if (form == null) {
      return;
    }
    _loadedValuesApplied = true;
    form.patchValue({
      "name": _viewModel.oldName,
      "description": _viewModel.oldDescription,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: FormPageBody(
        formKey: _formKey,
        initialValues: {
          "name": widget.playlistName,
          "description": widget.playlistDescription,
        },
        children: [
          FormBuilderTextField(
            name: "name",
            restorationId: "update_playlist_name",
            decoration: const InputDecoration(
              labelText: "Name",
              prefixIcon: Icon(Icons.title),
              border: OutlineInputBorder(),
            ),
            validator: FormBuilderValidators.required(),
            onSubmitted: (_) => _submit(context),
          ),
          FormBuilderTextField(
            name: "description",
            restorationId: "create_playlist_description",
            decoration: const InputDecoration(
              labelText: "Description",
              prefixIcon: Icon(Icons.description_outlined),
              border: OutlineInputBorder(),
            ),
            minLines: 1,
            maxLines: 8,
            onSubmitted: (_) => _submit(context),
          ),
          SubmitButton(
            onPressed: !_viewModel.loading ? () => _submit(context) : null,
            child: const Text("Update"),
          ),
        ],
      ),
    );
  }

  Future<void> _submit(BuildContext context) async {
    if (_formKey.currentState == null || _viewModel.loading) {
      return;
    }
    if (!_formKey.currentState!.saveAndValidate()) {
      return;
    }
    final result = await _viewModel.update(
      _formKey.currentState!.value["name"],
      _formKey.currentState!.value["description"] ?? "",
    );
    if (context.mounted) {
      switch (result) {
        case Err():
          toastResult(context, result);
        case Ok():
          context.router.back();
      }
    }
  }
}
