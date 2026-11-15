class InvalidVersion implements Exception {
  final String version;

  const InvalidVersion(this.version);

  @override
  String toString() => "InvalidVersion: $version";
}

class Version implements Comparable<Version> {
  final int major;
  final int minor;
  final int patch;

  /// Fork release counter from the build metadata (0.5.3+19 = upstream
  /// 0.5.3 plus fork build 19). pub forbids a 4th numeric component, so the
  /// fork tracks its own releases in the +build part and it is compared
  /// instead of ignored. 0 when absent or non-numeric.
  final int revision;

  final bool isFullVersion;

  /// Prerelease label from the version core (`0.5.3-beta+23` => `beta`), null
  /// for a full release. Display only: [isFullVersion] and [revision] decide
  /// the ordering.
  final String? prerelease;

  const Version({
    required this.major,
    this.minor = 0,
    this.patch = 0,
    this.revision = 0,
    this.isFullVersion = true,
    this.prerelease,
  });

  factory Version.parse(String version) {
    var v = version.trim();
    if (v.startsWith("v") && v.length > 1) {
      v = v.substring(1);
    }
    final buildIndex = v.indexOf("+");
    final build = buildIndex == -1 ? null : v.substring(buildIndex + 1);
    if (buildIndex != -1) {
      v = v.substring(0, buildIndex);
    }
    final revision = int.tryParse(build ?? "") ?? 0;
    final prereleaseIndex = v.indexOf("-");
    final core = prereleaseIndex == -1 ? v : v.substring(0, prereleaseIndex);
    final prerelease = prereleaseIndex == -1
        ? null
        : v.substring(prereleaseIndex + 1);
    final parts = core.split(".");
    if (parts.length > 3) {
      throw InvalidVersion(version);
    }
    final numbers = parts.map(int.tryParse).toList();
    if (numbers.any((n) => n == null || n < 0)) {
      throw InvalidVersion(version);
    }
    return Version(
      major: numbers[0]!,
      minor: numbers.length > 1 ? numbers[1]! : 0,
      patch: numbers.length > 2 ? numbers[2]! : 0,
      revision: revision,
      isFullVersion: prereleaseIndex == -1,
      prerelease: prerelease,
    );
  }

  bool operator >(Version other) {
    if (major > other.major) return true;
    if (major < other.major) return false;
    if (minor > other.minor) return true;
    if (minor < other.minor) return false;
    if (patch > other.patch) return true;
    if (patch < other.patch) return false;
    if (revision > other.revision) return true;
    if (revision < other.revision) return false;
    return isFullVersion && !other.isFullVersion;
  }

  bool operator <(Version other) => other > this;

  bool operator >=(Version other) => !(this < other);

  bool operator <=(Version other) => !(this > other);

  @override
  bool operator ==(Object other) {
    if (other is! Version) return false;
    return major == other.major &&
        minor == other.minor &&
        patch == other.patch &&
        revision == other.revision &&
        isFullVersion == other.isFullVersion;
  }

  @override
  int get hashCode => Object.hash(major, minor, patch, revision, isFullVersion);

  @override
  int compareTo(Version other) {
    if (this == other) return 0;
    return this < other ? -1 : 1;
  }

  @override
  String toString() {
    var v = "$major.$minor.$patch";
    final label = prerelease;
    if (label != null) v += "-$label";
    if (revision > 0) v += "+$revision";
    return v;
  }

  factory Version.fromJson(Map<String, dynamic> json) => Version(
    major: (json["major"] as num).toInt(),
    minor: (json["minor"] as num?)?.toInt() ?? 0,
    patch: (json["patch"] as num?)?.toInt() ?? 0,
    revision: (json["revision"] as num?)?.toInt() ?? 0,
    isFullVersion: json["isFullVersion"] as bool? ?? true,
    // the current version is persisted as JSON between launches, so the label
    // has to survive the round trip or a prerelease would come back full
    prerelease: json["prerelease"] as String?,
  );

  Map<String, dynamic> toJson() => {
    "major": major,
    "minor": minor,
    "patch": patch,
    "revision": revision,
    "isFullVersion": isFullVersion,
    "prerelease": prerelease,
  };
}
