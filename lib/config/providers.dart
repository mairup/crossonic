/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:background_downloader/background_downloader.dart' as bd;
import 'package:crossonic/config/boot_report.dart';
import 'package:crossonic/data/repositories/androidauto/androidauto_repository.dart';
import 'package:crossonic/data/repositories/audio/casting/device_manager.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/players/android_player.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/audio/players/mediakit_player.dart';
import 'package:crossonic/data/repositories/audio/players/player.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/linking/song_authority.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_fallback.dart';
import 'package:crossonic/data/repositories/local_library/local_library_folder_wiring.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/prefetch/queue_prefetcher.dart';
import 'package:crossonic/data/repositories/scrobble/scrobbler.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/repositories/themeManager/theme_manager.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:crossonic/data/services/media_integration/android.dart';
import 'package:crossonic/data/services/media_integration/media_integration.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/data/services/opensubsonic/composite_subsonic_service.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/data/services/upnp/upnp_service.dart';
import 'package:crossonic/system_integration.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:crossonic/utils/exit.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:optimize_battery/optimize_battery.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

Future<List<SingleChildWidget>> createProviders({
  required MethodChannelService methodChannelService,
  required LogRepository logRepository,
  BootReport? bootReport,
}) async {
  // Every startup step runs through the boot report: a failure or a
  // timeout degrades that feature with a log entry, it never prevents
  // the first frame (the beta+46 black screen came from an unguarded
  // step that threw or hung before runApp).
  final boot = bootReport ?? BootReport.instance;

  final webServerConfig = await boot.run(
    "web server config",
    loadWebServerConfig,
  );

  final databaseResult = await boot.run(
    "database",
    () => openDatabaseWithRecovery(createDatabase: Database.new),
    timeout: BootReport.databaseTimeout,
  );
  // The recovery wrapper is internally bounded and never throws; if the
  // stage backstop still fired, wire the lazy instance anyway — every
  // database-backed stage below degrades on its own instead of hanging
  // startup (the beta+46 failure mode). Record a failed recovery report so
  // the user still sees the recovery banner instead of a silently broken
  // database.
  if (databaseResult == null) {
    DatabaseRecovery.instance.recordStageBackstopFailure();
  }
  final database = databaseResult?.database ?? Database();

  await boot.run(
    "log persistence",
    () => logRepository.enablePersistence(database),
  );

  if (!kIsWeb) {
    await boot.run(
      "downloader storage",
      () => DownloaderStorage.register(database),
    );
    bd.FileDownloader().configure(
      globalConfig: [
        // limit concurrent downloads per group to 5
        (bd.Config.holdingQueue, (null, null, 5)),
      ],
      iOSConfig: (bd.Config.excludeFromCloudBackup, true),
    );
  }

  final keyValueRepository = KeyValueRepository(database: database);

  final localLibrary = LocalLibrarySource(database: database);
  final localSubsonic = LocalSubsonicService(
    database: database,
    library: localLibrary,
    keyValue: keyValueRepository,
  );
  // Typed as the base class so Provider.value registers Provider<SubsonicService>,
  // which is what every reader (Scrobbler, repositories) asks provider lookups for.
  final SubsonicService subsonicService = CompositeSubsonicService(
    localServerId: AuthRepository.localServerId,
    local: localSubsonic,
  );

  final authRepository = AuthRepository(
    openSubsonicService: subsonicService,
    keyValueRepository: keyValueRepository,
    database: database,
  );
  // A failed or timed-out auth load degrades to the sign-in screen; it
  // must not kill the process. The old code called exit(1) here, which
  // on Android left the splash screen and then a black screen forever.
  await boot.run(
    "auth",
    () => authRepository.loadState(),
    timeout: BootReport.authTimeout,
  );

  final favoritesRepository = FavoritesRepository(
    auth: authRepository,
    subsonic: subsonicService,
    database: database,
  );
  await boot.run(
    "favorites",
    () => favoritesRepository.load(),
    timeout: BootReport.favoritesTimeout,
  );

  final songRepository = SongRepository(
    db: database,
    favorites: favoritesRepository,
  );

  final musicFoldersRepo = MusicFoldersRepository(
    auth: authRepository,
    subsonic: subsonicService,
    keyValue: keyValueRepository,
  );
  await boot.run("music folders", () => musicFoldersRepo.load());

  final subsonicRepository = SubsonicRepository(
    authRepository: authRepository,
    subsonicService: subsonicService,
    favoritesRepository: favoritesRepository,
    songRepository: songRepository,
    musicFoldersRepository: musicFoldersRepo,
  );

  // the merged multi-source reads: the home sections (and later the list
  // pages) read the local library and every authenticated server as ONE view.
  // The song authority resolves which side owns a merged song's metadata: a
  // synced (linked) local file renders as the server's item, so its star
  // state and playlist slots come from the server view.
  final songAuthority = SongAuthority(
    database: database,
    links: SongLinkRepository(database: database),
    songs: songRepository,
  );
  final multiSourceLibrary = MultiSourceLibrary(
    authRepository: authRepository,
    subsonicRepository: subsonicRepository,
    songAuthority: songAuthority,
  );

  // the home snapshot cache: the persisted render payload of every home
  // section, so a cold start paints the home from the database instead of
  // waiting for a fan-out over every source
  final homeSnapshotStore = HomeSnapshotStore(
    database: database,
    keyValue: keyValueRepository,
    auth: authRepository,
  );

  final settings = SettingsRepository(
    authRepository: authRepository,
    keyValueRepository: keyValueRepository,
    subsonic: subsonicRepository,
  );
  await boot.run("settings", () => settings.load());

  final songDownloader = SongDownloader(
    db: database,
    auth: authRepository,
    subsonic: subsonicService,
    subsonicRepo: subsonicRepository,
    keyValue: keyValueRepository,
    favorites: favoritesRepository,
  );
  if (!kIsWeb) {
    await boot.run(
      "downloader init",
      () => songDownloader.init(),
      timeout: BootReport.downloaderTimeout,
    );
    localLibrary.folder = songDownloader.syncFolder;
    if (localLibrary.folder != null) {
      // the scan of a large folder can outlive the timeout; it keeps
      // running in the background, startup does not wait for it
      await boot.run("local library refresh", () => localLibrary.refresh());
    }
    wireLocalLibraryToSyncFolder(
      downloader: songDownloader,
      library: localLibrary,
      onScan: () => MainPage.homeViewModel?.refresh(false),
    );
    Log.debug("resuming download tasks from background");
    await boot.run(
      "downloader resume",
      () => bd.FileDownloader().resumeFromBackground(),
      timeout: BootReport.downloaderTimeout,
    );
    Timer(const Duration(seconds: 5), () {
      Log.debug("rescheduling killed download tasks");
      bd.FileDownloader().rescheduleKilledTasks();
    });
  }

  final queueManager = QueueManager(
    db: database,
    keyValue: keyValueRepository,
    songRepo: songRepository,
  );
  await boot.run(
    "queue",
    () => queueManager.init(),
    timeout: BootReport.queueTimeout,
  );

  final queuePrefetcher = QueuePrefetcher(
    auth: authRepository,
    subsonic: subsonicService,
    songDownloader: songDownloader,
    queue: queueManager,
    settings: settings.prefetch,
    transcoding: settings.transcoding,
  );
  if (!kIsWeb) {
    await boot.run("prefetch", () => queuePrefetcher.init());
  }

  final CompositeLocalSource compositeLocalSource = CompositeLocalSource([
    localLibrary,
    songDownloader,
    queuePrefetcher,
  ]);

  late final CoverRepository coverRepository;
  late final LocalCoverFallback localCoverFallback;
  coverRepository = CoverRepository(
    authRepository: authRepository,
    subsonicRepository: subsonicRepository,
    database: database,
    // covers of local songs come from the library's own cover store, the same
    // one the scanner writes into; a miss re-derives the art from the music
    // files (embedded art first, the album's cover.jpg as the last resort)
    localProvider: (coverId, size) =>
        localCoverFallback.readCoverBytes(coverId, size),
  );
  localCoverFallback = LocalCoverFallback(
    cache: coverRepository,
    database: database,
    library: localLibrary,
  );
  localSubsonic.covers = localCoverFallback;
  // the library scan writes the art it finds (embedded, or an album's
  // cover.jpg) into the same cover store the UI reads
  localLibrary.coverStore = coverRepository;
  // folder art: the sync layout writer writes the album's server cover into
  // the album directory as cover.jpg, so the art lives with the music
  songDownloader.coverBytes = (coverId) =>
      coverRepository.loadCoverBytes(coverId, 1024);

  final playlistRepository = PlaylistRepository(
    subsonic: subsonicService,
    auth: authRepository,
    db: database,
    coverRepository: coverRepository,
    songDownloader: songDownloader,
    songRepository: songRepository,
  );

  final MediaIntegration mediaIntegration;
  if (!kIsWeb && Platform.isWindows) {
    Log.debug("initializing audio service");
    final smtc = SMTCIntegration();
    mediaIntegration = smtc;
  } else {
    if (!kIsWeb &&
        Platform.isAndroid &&
        !(const bool.fromEnvironment("PLAYSTORE", defaultValue: false))) {
      // the battery-optimization prompt is a convenience, not a startup
      // dependency: a failure or a hang here must not keep the app from
      // rendering
      await boot.run("battery optimization", () async {
        if (!await OptimizeBattery.isIgnoringBatteryOptimizations()) {
          Log.info("battery optimization is not disabled, asking user...");
          await OptimizeBattery.stopOptimizingBatteryUsage();
        } else {
          Log.info("battery optimization is disabled");
        }
      });
    }

    Log.debug("initializing audio service");
    if (!kIsWeb && Platform.isAndroid) {
      mediaIntegration = MediaIntegrationAndroid(
        methodChannel: methodChannelService,
        coverRepo: coverRepository,
      );
    } else {
      final audioService = await boot.run(
        "audio service",
        () => AudioService.init(
          builder: () => AudioServiceIntegration(),
          config: const AudioServiceConfig(
            androidNotificationChannelId: "org.crossonic.app",
            androidNotificationChannelName: "Music playback",
            androidNotificationIcon: "drawable/ic_stat_crossonic",
            androidNotificationChannelDescription: "Playback notification",
          ),
          cacheManager: kIsWeb ? null : coverRepository,
        ),
      );
      if (audioService == null) {
        // no integration means no playback provider: the bootstrapper
        // shows the error text instead of a black screen
        throw StateError(
          "audio service failed to initialize (see the startup report)",
        );
      }
      mediaIntegration = audioService;
    }
  }

  final AudioPlayer localPlayer;
  if (!kIsWeb && Platform.isAndroid) {
    localPlayer = AudioPlayerAndroid(
      methodChannel: methodChannelService,
      coverRepository: coverRepository,
      downloader: compositeLocalSource,
      settings: settings,
    );
  } else {
    final player = AudioPlayerMediaKit(
      downloader: compositeLocalSource,
      integration: mediaIntegration,
    );
    // a failed init degrades playback, it does not block the first frame
    await boot.run("player init", () => player.init());
    localPlayer = player;
  }

  final playerManager = PlayerManager(localPlayer: localPlayer);

  final upnpService = UpnpService();

  final deviceManager = DeviceManager(
    localSource: compositeLocalSource,
    upnpService: upnpService,
  );

  final playbackManager = PlaybackManager(
    authRepository: authRepository,
    playerManager: playerManager,
    queueManager: queueManager,
    deviceManager: deviceManager,
    settingsRepository: settings,
    subsonicRepository: subsonicRepository,
    favoritesRepository: favoritesRepository,
    integration: mediaIntegration,
    methodChannel: methodChannelService,
    queuePrefetcher: queuePrefetcher,
    localSource: compositeLocalSource,
  );

  return [
    Provider.value(value: methodChannelService),
    Provider.value(value: logRepository),
    Provider<WebServerConfig?>.value(value: webServerConfig),
    Provider.value(value: playbackManager),
    ChangeNotifierProvider(
      create: (context) => ThemeManager(
        keyValue: keyValueRepository,
        appearanceSettings: settings.appearanceSettings,
      ),
      lazy: false,
    ),
    Provider.value(value: database),
    Provider.value(value: keyValueRepository),
    Provider(
      create: (context) => GitHubService(config: systemIntegrationConfig),
    ),
    Provider(
      create: (context) => VersionRepository(
        config: systemIntegrationConfig,
        github: context.read(),
        keyValue: keyValueRepository,
        settings: settings.versionChecking,
      ),
    ),
    Provider.value(value: subsonicService),
    Provider.value(value: localLibrary),
    ChangeNotifierProvider.value(value: authRepository),
    ChangeNotifierProvider.value(value: musicFoldersRepo),
    ChangeNotifierProvider.value(value: favoritesRepository),
    ChangeNotifierProvider.value(value: songDownloader),
    ChangeNotifierProvider.value(value: queuePrefetcher),
    Provider.value(value: compositeLocalSource),
    Provider.value(value: subsonicRepository),
    Provider.value(value: multiSourceLibrary),
    Provider.value(value: homeSnapshotStore),
    Provider.value(value: songRepository),
    Provider.value(value: settings),
    Provider.value(value: coverRepository),
    Provider(
      create: (context) => Scrobbler.enable(
        playbackManager: context.read(),
        authRepository: context.read(),
        database: context.read(),
        subsonicService: context.read(),
      ),
      dispose: (context, value) => value.dispose(),
      lazy: false,
    ),
    if (!kIsWeb && Platform.isAndroid)
      Provider(
        create: (context) => AndroidAutoRepository(
          methodChannel: methodChannelService,
          playlistRepo: playlistRepository,
          coverRepository: coverRepository,
          playbackManager: context.read(),
        ),
        lazy: false,
      ),
    ChangeNotifierProvider.value(value: playlistRepository),
    ChangeNotifierProvider(
      create: (context) => VersionCheckerViewModel(
        keyValue: keyValueRepository,
        versionRepo: context.read(),
        settings: settings.versionChecking,
      )..check(),
    ),
    if (AppImageRepository.isAppImage)
      Provider(
        create: (context) => AppImageRepository(
          config: systemIntegrationConfig,
          keyValue: keyValueRepository,
        ),
      ),
    if (AppImageRepository.isAppImage)
      ChangeNotifierProvider(
        create: (context) =>
            IntegrateAppImageViewModel(appImageRepository: context.read())
              ..check(),
      ),
    if (AutoUpdateRepository.autoUpdatesSupported(systemIntegrationConfig))
      ChangeNotifierProvider(
        create: (context) => AutoUpdateRepository(
          config: systemIntegrationConfig,
          versionRepository: context.read(),
          github: context.read(),
          beforeExit: exitApp,
        ),
      ),
  ];
}
