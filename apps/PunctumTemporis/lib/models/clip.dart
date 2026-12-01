import 'storage_asset.dart';

export 'storage_asset.dart';

// Sentinel used by copyWith to distinguish "not provided" from
// "explicitly null". Must be a top-level const so it qualifies as a
// compile-time constant (required for default parameter values).
const _sentinel = Object();

enum ClipType {
  video,
  photo,
  imported,
}

class Clip {
  final String id;
  final String date; // YYYY-MM-DD format

  /// Portable logical filename within [StorageScope.clips], e.g. `<id>.mp4`.
  final String mediaAsset;

  /// Portable logical filename within [StorageScope.thumbnails], e.g. `<id>.jpg`.
  final String? thumbnailAsset;

  /// Runtime-resolved path for the active device or web sandbox.
  /// Never serialized as a raw absolute path in [toJson].
  final String filePath;

  /// Runtime-resolved thumbnail path for the active device or web sandbox.
  /// Never serialized as a raw absolute path in [toJson].
  final String? thumbnailPath;

  final ClipType type;
  final DateTime createdAt;
  final DateTime? capturedAt;
  final String? notes;
  final double? duration; // in seconds
  final String? exifDate; // YYYY-MM-DD original media creation date
  final List<String> tags;
  final double? latitude;
  final double? longitude;
  final String? locationLabel; // e.g. "Paris" or "Brooklyn, NY"
  final List<String> detectedFaces; // person names from face recognition

  bool get hasDateMismatch => exifDate != null && exifDate != date;

  Clip({
    required this.id,
    required this.date,
    String? mediaAsset,
    String? thumbnailAsset,
    String? filePath,
    String? thumbnailPath,
    required this.type,
    required this.createdAt,
    this.capturedAt,
    this.notes,
    this.duration,
    this.exifDate,
    this.tags = const [],
    this.latitude,
    this.longitude,
    this.locationLabel,
    this.detectedFaces = const [],
  })  : assert(mediaAsset != null || filePath != null,
            'Either mediaAsset or filePath must be provided'),
        mediaAsset = safeAssetBasename(
            mediaAsset ?? filePath ?? '$id.mp4', '$id.mp4'),
        thumbnailAsset = thumbnailAsset != null
            ? safeAssetBasename(thumbnailAsset, '$id.jpg')
            : (thumbnailPath != null
                ? safeAssetBasename(thumbnailPath, '$id.jpg')
                : null),
        filePath = filePath ??
            'clips/${safeAssetBasename(mediaAsset ?? '$id.mp4', '$id.mp4')}',
        thumbnailPath = thumbnailPath ??
            (thumbnailAsset != null
                ? 'thumbnails/${safeAssetBasename(thumbnailAsset, '$id.jpg')}'
                : null);

  /// Returns a copy with runtime-resolved physical paths while keeping the
  /// portable [mediaAsset] and [thumbnailAsset] intact.
  Clip withResolvedPaths({
    required String filePath,
    String? thumbnailPath,
  }) {
    return Clip(
      id: id,
      date: date,
      mediaAsset: mediaAsset,
      thumbnailAsset: thumbnailAsset,
      filePath: filePath,
      thumbnailPath: thumbnailAsset != null ? thumbnailPath : null,
      type: type,
      createdAt: createdAt,
      capturedAt: capturedAt,
      notes: notes,
      duration: duration,
      exifDate: exifDate,
      tags: tags,
      latitude: latitude,
      longitude: longitude,
      locationLabel: locationLabel,
      detectedFaces: detectedFaces,
    );
  }

  Clip copyWith({
    String? id,
    String? date,
    String? mediaAsset,
    Object? thumbnailAsset = _sentinel,
    String? filePath,
    Object? thumbnailPath = _sentinel,
    ClipType? type,
    DateTime? createdAt,
    Object? capturedAt = _sentinel,
    Object? notes = _sentinel,
    Object? duration = _sentinel,
    Object? exifDate = _sentinel,
    List<String>? tags,
    Object? latitude = _sentinel,
    Object? longitude = _sentinel,
    Object? locationLabel = _sentinel,
    List<String>? detectedFaces,
  }) {
    final nextId = id ?? this.id;
    final nextFilePath = filePath ?? this.filePath;
    final nextMediaAsset = mediaAsset ??
        (filePath != null
            ? safeAssetBasename(filePath, this.mediaAsset)
            : this.mediaAsset);

    final String? nextThumbPath = thumbnailPath == _sentinel
        ? this.thumbnailPath
        : thumbnailPath as String?;
    final String? nextThumbAsset;
    if (thumbnailAsset != _sentinel) {
      nextThumbAsset = thumbnailAsset as String?;
    } else if (thumbnailPath != _sentinel) {
      nextThumbAsset = nextThumbPath != null
          ? safeAssetBasename(nextThumbPath, '$nextId.jpg')
          : null;
    } else {
      nextThumbAsset = this.thumbnailAsset;
    }

    return Clip(
      id: nextId,
      date: date ?? this.date,
      mediaAsset: nextMediaAsset,
      thumbnailAsset: nextThumbAsset,
      filePath: nextFilePath,
      thumbnailPath: nextThumbPath,
      type: type ?? this.type,
      createdAt: createdAt ?? this.createdAt,
      capturedAt:
          capturedAt == _sentinel ? this.capturedAt : capturedAt as DateTime?,
      notes: notes == _sentinel ? this.notes : notes as String?,
      duration: duration == _sentinel ? this.duration : duration as double?,
      exifDate: exifDate == _sentinel ? this.exifDate : exifDate as String?,
      tags: tags ?? this.tags,
      latitude: latitude == _sentinel ? this.latitude : latitude as double?,
      longitude: longitude == _sentinel ? this.longitude : longitude as double?,
      locationLabel: locationLabel == _sentinel
          ? this.locationLabel
          : locationLabel as String?,
      detectedFaces: detectedFaces ?? this.detectedFaces,
    );
  }

  /// Serializes only portable logical asset identifiers (no raw OS or OPFS
  /// absolute paths).
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'date': date,
      'mediaAsset': mediaAsset,
      'thumbnailAsset': thumbnailAsset,
      'type': type.name,
      'createdAt': createdAt.toIso8601String(),
      'capturedAt': capturedAt?.toIso8601String(),
      'notes': notes,
      'duration': duration,
      'exifDate': exifDate,
      'tags': tags,
      'latitude': latitude,
      'longitude': longitude,
      'locationLabel': locationLabel,
      'detectedFaces': detectedFaces,
    };
  }

  /// Loads both portable v2+ rows (`mediaAsset` / `thumbnailAsset`) and legacy
  /// rows (`filePath` / `thumbnailPath`).
  factory Clip.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final date = json['date'] as String;
    final rawMedia =
        json['mediaAsset'] as String? ?? json['filePath'] as String?;
    if (rawMedia == null || rawMedia.isEmpty) {
      throw const FormatException('Clip missing mediaAsset/filePath');
    }
    final mediaAsset = safeAssetBasename(rawMedia, '$id.mp4');
    final rawThumb =
        json['thumbnailAsset'] as String? ?? json['thumbnailPath'] as String?;
    final thumbnailAsset = (rawThumb != null && rawThumb.isNotEmpty)
        ? safeAssetBasename(rawThumb, '$id.jpg')
        : null;

    return Clip(
      id: id,
      date: date,
      mediaAsset: mediaAsset,
      thumbnailAsset: thumbnailAsset,
      type: ClipType.values.firstWhere(
        (e) => e.name == json['type'],
        orElse: () => ClipType.video,
      ),
      createdAt: DateTime.parse(json['createdAt'] as String),
      capturedAt: json['capturedAt'] != null
          ? DateTime.parse(json['capturedAt'] as String)
          : null,
      notes: json['notes'] as String?,
      duration: (json['duration'] as num?)?.toDouble(),
      exifDate: json['exifDate'] as String?,
      tags: (json['tags'] as List?)?.cast<String>() ?? [],
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      locationLabel: json['locationLabel'] as String?,
      detectedFaces: (json['detectedFaces'] as List?)?.cast<String>() ?? [],
    );
  }

  @override
  String toString() {
    return 'Clip(id: $id, date: $date, type: ${type.name})';
  }
}

StorageScope _parseCompilationScope(Object? raw, {String? legacyPath}) {
  if (raw == StorageScope.privateApp.name) return StorageScope.privateApp;
  if (raw == StorageScope.publicMovies.name) return StorageScope.publicMovies;
  if (legacyPath != null) {
    final normalized = legacyPath.replaceAll('\\', '/');
    if (normalized.contains('/Movies/')) return StorageScope.publicMovies;
    if (normalized.contains('/compiled/') ||
        normalized.startsWith('compiled/')) {
      return StorageScope.privateApp;
    }
  }
  return StorageScope.publicMovies;
}

class Compilation {
  final String id;
  final String title;

  /// Portable filename basename within [storageScope], e.g.
  /// `2026-01-01_to_2026-01-31_1700000000000.mp4`.
  final String assetName;

  /// Typed storage root: [StorageScope.publicMovies] for newly compiled
  /// montages or [StorageScope.privateApp] for restored/private montages.
  final StorageScope storageScope;

  /// Runtime-resolved path for the active device or web sandbox.
  /// Never serialized as a raw absolute path in [toJson].
  final String filePath;

  final List<String> clipIds;
  final DateTime createdAt;
  final String? startDate;
  final String? endDate;
  final double? duration;

  /// The montage recipe: the compile-time settings needed to faithfully
  /// re-create this montage (clip-audio level and the music segments with
  /// their timing/volume). Nullable: rows compiled before these fields
  /// existed have no recipe and restore as null forever.
  final double? originalVolume;
  final List<AudioSegment>? audioSegments;

  Compilation({
    required this.id,
    required this.title,
    String? assetName,
    StorageScope? storageScope,
    String? filePath,
    required this.clipIds,
    required this.createdAt,
    this.startDate,
    this.endDate,
    this.duration,
    this.originalVolume,
    this.audioSegments,
  })  : assert(assetName != null || filePath != null,
            'Either assetName or filePath must be provided'),
        assetName = safeAssetBasename(
            assetName ?? filePath ?? '$id.mp4', '$id.mp4'),
        storageScope = storageScope == StorageScope.privateApp ||
                storageScope == StorageScope.publicMovies
            ? storageScope!
            : _parseCompilationScope(null, legacyPath: filePath),
        filePath = filePath ??
            '${((storageScope ?? _parseCompilationScope(null, legacyPath: filePath)) == StorageScope.privateApp) ? 'compiled' : 'compilations'}/${safeAssetBasename(assetName ?? '$id.mp4', '$id.mp4')}';

  /// Returns a copy with runtime-resolved paths while keeping [assetName] and
  /// [storageScope] intact.
  Compilation withResolvedPaths({
    required String filePath,
    StorageScope? storageScope,
    List<AudioSegment>? audioSegments,
  }) {
    return Compilation(
      id: id,
      title: title,
      assetName: assetName,
      storageScope: storageScope ?? this.storageScope,
      filePath: filePath,
      clipIds: clipIds,
      createdAt: createdAt,
      startDate: startDate,
      endDate: endDate,
      duration: duration,
      originalVolume: originalVolume,
      audioSegments: audioSegments ?? this.audioSegments,
    );
  }

  /// Serializes only portable logical asset identifiers and typed storage
  /// scope (no raw OS or OPFS absolute paths).
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'assetName': assetName,
      'storageScope': storageScope.name,
      'clipIds': clipIds,
      'createdAt': createdAt.toIso8601String(),
      'startDate': startDate,
      'endDate': endDate,
      'duration': duration,
      if (originalVolume != null) 'originalVolume': originalVolume,
      if (audioSegments != null)
        'audioSegments': audioSegments!.map((s) => s.toJson()).toList(),
    };
  }

  /// Loads both portable rows (`assetName` + `storageScope`) and legacy rows
  /// (`filePath`).
  factory Compilation.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final title = json['title'] as String;
    final rawAsset =
        json['assetName'] as String? ?? json['filePath'] as String?;
    if (rawAsset == null || rawAsset.isEmpty) {
      throw const FormatException('Compilation missing assetName/filePath');
    }
    final assetName = safeAssetBasename(rawAsset, '$id.mp4');
    final scope = _parseCompilationScope(
      json['storageScope'],
      legacyPath: json['filePath'] as String?,
    );

    return Compilation(
      id: id,
      title: title,
      assetName: assetName,
      storageScope: scope,
      clipIds: (json['clipIds'] as List).cast<String>(),
      createdAt: DateTime.parse(json['createdAt'] as String),
      startDate: json['startDate'] as String?,
      endDate: json['endDate'] as String?,
      duration: (json['duration'] as num?)?.toDouble(),
      originalVolume: (json['originalVolume'] as num?)?.toDouble(),
      audioSegments: (json['audioSegments'] as List?)
          ?.whereType<Map>()
          .map((s) => AudioSegment.fromJson(Map<String, dynamic>.from(s)))
          .toList(),
    );
  }
}

class AudioSegment {
  /// Managed portable audio asset basename within [StorageScope.audio].
  final String audioAsset;

  /// Runtime-resolved path for FFmpeg execution. Never serialized as a raw
  /// OS or OPFS absolute path in [toJson].
  final String filePath;

  final String fileName;
  final double startTimeInCompilation; // seconds from start of compiled video
  final double audioOffset; // seconds into the audio file to start from
  final double?
      duration; // duration to play (null = until end of audio or compilation)
  final double volume; // 0.0 to 1.0

  AudioSegment({
    String? audioAsset,
    String? filePath,
    required this.fileName,
    this.startTimeInCompilation = 0,
    this.audioOffset = 0,
    this.duration,
    this.volume = 0.3,
  })  : assert(audioAsset != null || filePath != null,
            'Either audioAsset or filePath must be provided'),
        audioAsset = safeAssetBasename(
          audioAsset ?? filePath ?? fileName,
          safeAssetBasename(fileName, 'audio.mp3'),
        ),
        filePath = filePath ??
            'audio/${safeAssetBasename(audioAsset ?? fileName, safeAssetBasename(fileName, 'audio.mp3'))}';

  /// Returns a copy with [filePath] resolved for the active device/sandbox.
  AudioSegment withResolvedPath(String resolvedPath) {
    return AudioSegment(
      audioAsset: audioAsset,
      filePath: resolvedPath,
      fileName: fileName,
      startTimeInCompilation: startTimeInCompilation,
      audioOffset: audioOffset,
      duration: duration,
      volume: volume,
    );
  }

  /// Serializes only portable logical audio asset identity (no raw OS/OPFS
  /// absolute paths).
  Map<String, dynamic> toJson() {
    return {
      'audioAsset': audioAsset,
      'fileName': fileName,
      'startTimeInCompilation': startTimeInCompilation,
      'audioOffset': audioOffset,
      'duration': duration,
      'volume': volume,
    };
  }

  /// Loads both portable (`audioAsset`) and legacy (`filePath`) audio segments.
  factory AudioSegment.fromJson(Map<String, dynamic> json) {
    final fileName = json['fileName'] as String;
    final rawAsset =
        json['audioAsset'] as String? ?? json['filePath'] as String?;
    if (rawAsset == null || rawAsset.isEmpty) {
      throw const FormatException('AudioSegment missing audioAsset/filePath');
    }
    final audioAsset = safeAssetBasename(
      rawAsset,
      safeAssetBasename(fileName, 'audio.mp3'),
    );

    return AudioSegment(
      audioAsset: audioAsset,
      fileName: fileName,
      startTimeInCompilation:
          (json['startTimeInCompilation'] as num?)?.toDouble() ?? 0,
      audioOffset: (json['audioOffset'] as num?)?.toDouble() ?? 0,
      duration: (json['duration'] as num?)?.toDouble(),
      volume: (json['volume'] as num?)?.toDouble() ?? 0.3,
    );
  }

  AudioSegment copyWith({
    String? audioAsset,
    String? filePath,
    String? fileName,
    double? startTimeInCompilation,
    double? audioOffset,
    double? duration,
    double? volume,
  }) {
    final nextFileName = fileName ?? this.fileName;
    final nextFilePath = filePath ?? this.filePath;
    final nextAudioAsset = audioAsset ??
        (filePath != null
            ? safeAssetBasename(filePath, this.audioAsset)
            : this.audioAsset);
    return AudioSegment(
      audioAsset: nextAudioAsset,
      filePath: nextFilePath,
      fileName: nextFileName,
      startTimeInCompilation:
          startTimeInCompilation ?? this.startTimeInCompilation,
      audioOffset: audioOffset ?? this.audioOffset,
      duration: duration ?? this.duration,
      volume: volume ?? this.volume,
    );
  }
}
