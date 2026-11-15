import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:flutter_test/flutter_test.dart';

const _config = SystemIntegrationConfig(
  appName: "Test",
  executableName: "test",
  envPrefix: "TEST",
  githubOwner: "owner",
  githubRepo: "repo",
  desktopId: "org.example.test",
  desktopIconAsset: "assets/icon.png",
  desktopCategories: ["Utility"],
);

class _MemoryKeyValueStore implements KeyValueStore {
  final Map<String, Object?> values = {};

  @override
  Future<void> store<T>(String key, T value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  Future<String?> loadString(String key) async => values[key] as String?;

  @override
  Future<bool?> loadBool(String key) async => values[key] as bool?;

  @override
  Future<DateTime?> loadDateTime(String key) async => values[key] as DateTime?;

  @override
  Future<T?> loadObject<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async => values[key] as T?;
}

void main() {
  const channelKey = "version_checking.include_prereleases";

  late _MemoryKeyValueStore keyValue;

  setUp(() {
    keyValue = _MemoryKeyValueStore();
  });

  VersionCheckingSettings build() =>
      VersionCheckingSettings(config: _config, keyValue: keyValue);

  test('prereleases are off by default', () async {
    final settings = build();
    expect(settings.includePrereleases, isFalse);

    await settings.load();
    expect(settings.includePrereleases, isFalse);
  });

  test('loads the stored channel', () async {
    await keyValue.store(channelKey, true);

    final settings = build();
    await settings.load();
    expect(settings.includePrereleases, isTrue);
  });

  test('setting the channel notifies and persists', () async {
    final settings = build();
    var notifications = 0;
    settings.addListener(() => notifications++);

    settings.includePrereleases = true;
    expect(settings.includePrereleases, isTrue);
    expect(notifications, 1);
    // store is not awaited by the setter
    await Future<void>.delayed(Duration.zero);
    expect(keyValue.values[channelKey], isTrue);

    // an unchanged value notifies nobody
    settings.includePrereleases = true;
    expect(notifications, 1);

    final reloaded = build();
    await reloaded.load();
    expect(reloaded.includePrereleases, isTrue);
  });

  test('reset restores the default and drops the stored channel', () async {
    await keyValue.store(channelKey, true);
    final settings = build();
    await settings.load();
    expect(settings.includePrereleases, isTrue);

    settings.reset();
    expect(settings.includePrereleases, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(keyValue.values.containsKey(channelKey), isFalse);
  });
}
