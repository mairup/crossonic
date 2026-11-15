import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/src/config.dart';
import 'package:flutter_system_integration/src/key_value_store.dart';
import 'package:flutter_system_integration/src/log.dart';

final _log = createLogger("VersionCheckingSettings");

class VersionCheckingSettings extends ChangeNotifier {
  static const String _enabledKey = "version_checking.enabled";
  static const String _includePrereleasesKey =
      "version_checking.include_prereleases";

  final SystemIntegrationConfig _config;
  final KeyValueStore _keyValue;

  bool get _enabledDefault => !_config.versionCheckExternallyDisabled;

  late bool _enabled = _enabledDefault;

  bool get enabled => _enabled;

  late bool _includePrereleases = false;

  /// Whether prerelease tags (the fork's open beta channel, e.g.
  /// `v0.5.3-beta+23`) count as update candidates. Off means stable releases
  /// only.
  bool get includePrereleases => _includePrereleases;

  bool get externallyDisabled => _config.versionCheckExternallyDisabled;

  VersionCheckingSettings({required this._config, required this._keyValue});

  Future<void> load() async {
    _log.finest("loading version checking settings");
    _enabled =
        (await _keyValue.loadBool(_enabledKey) ?? _enabledDefault) &&
        !_config.versionCheckExternallyDisabled;
    _includePrereleases =
        await _keyValue.loadBool(_includePrereleasesKey) ?? false;
    notifyListeners();
  }

  void reset() {
    _log.fine("resetting version checking settings");
    _enabled = _enabledDefault;
    _includePrereleases = false;
    notifyListeners();
    _keyValue.remove(_enabledKey);
    _keyValue.remove(_includePrereleasesKey);
  }

  set enabled(bool enabled) {
    if (enabled == _enabled || _config.versionCheckExternallyDisabled) return;
    _log.fine("version checking enabled: $enabled");
    _enabled = enabled;
    notifyListeners();
    _keyValue.store(_enabledKey, enabled);
  }

  set includePrereleases(bool includePrereleases) {
    if (includePrereleases == _includePrereleases) return;
    _log.fine("include prereleases: $includePrereleases");
    _includePrereleases = includePrereleases;
    notifyListeners();
    _keyValue.store(_includePrereleasesKey, includePrereleases);
  }
}
