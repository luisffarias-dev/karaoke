import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/song_models.dart';

class SongRepository {
  static const String defaultServerUrl = 'https://hawks011-karaoke.hf.space';
  static const String _songsFolderName = 'karaoke_songs';

  String _normalizeBaseUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty ||
        trimmed.contains('localhost') ||
        trimmed.contains('127.0.0.1') ||
        trimmed.contains('onrender.com')) {
      return defaultServerUrl;
    }

    return trimmed
        .replaceAll(RegExp(r'/api/?$'), '')
        .replaceAll(RegExp(r'/+$'), '');
  }

  String normalizeStoragePath(String? rawPath) {
    var p = (rawPath ?? '').trim();
    if (p.isEmpty) return '';

    if (p.startsWith('content://')) {
      final decoded = Uri.decodeFull(p);
      final treeIdx = decoded.lastIndexOf('/tree/');
      if (treeIdx != -1) {
        var docPart = decoded.substring(treeIdx + 6);
        final docSubIdx = docPart.indexOf('/document/');
        if (docSubIdx != -1) {
          docPart = docPart.substring(docSubIdx + 10);
        }

        final colonIdx = docPart.indexOf(':');
        if (colonIdx != -1) {
          final volume = docPart.substring(0, colonIdx);
          final relPath = docPart.substring(colonIdx + 1);

          if (volume == 'primary') {
            p = relPath.isEmpty
                ? '/storage/emulated/0'
                : '/storage/emulated/0/$relPath';
          } else if (volume.isNotEmpty) {
            p = relPath.isEmpty
                ? '/storage/$volume'
                : '/storage/$volume/$relPath';
          }
        }
      }
    }

    return p.replaceAll(RegExp(r'[\\/]+$'), '');
  }

  Future<File> _getConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/karaoke_config.json');
  }

  Future<Map<String, dynamic>> loadAppConfig() async {
    try {
      final file = await _getConfigFile();
      if (await file.exists()) {
        final m = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final url = (m['server_url'] ?? '').toString().trim();
        m['server_url'] = _normalizeBaseUrl(url);

        final rawSd = (m['sd_path'] ?? '').toString();
        m['sd_path'] = normalizeStoragePath(rawSd);
        return m;
      }
    } catch (_) {}

    return {'server_url': defaultServerUrl, 'sd_path': ''};
  }

  Future<void> saveAppConfig({
    String? userName,
    String? serverUrl,
    String? sdPath,
    double? musicVolume,
    double? vocalGain,
    double? latencyOffsetMs,
    double? lobbyVolume,
  }) async {
    final cfg = await loadAppConfig();

    if (userName != null) cfg['user_name'] = userName;
    if (serverUrl != null) {
      cfg['server_url'] = _normalizeBaseUrl(serverUrl);
    }
    if (sdPath != null) {
      cfg['sd_path'] = normalizeStoragePath(sdPath);
    }
    if (musicVolume != null) cfg['music_volume'] = musicVolume;
    if (vocalGain != null) cfg['vocal_gain'] = vocalGain;
    if (latencyOffsetMs != null) cfg['latency_ms'] = latencyOffsetMs;
    if (lobbyVolume != null) cfg['lobby_volume'] = lobbyVolume;

    final file = await _getConfigFile();
    await file.writeAsString(jsonEncode(cfg));
  }

  Future<List<Directory>> _getActiveSearchRoots() async {
    final cfg = await loadAppConfig();
    final customSd = normalizeStoragePath(cfg['sd_path'] as String?);

    if (customSd.isNotEmpty) {
      final roots = <Directory>[Directory(customSd)];
      if (!customSd.endsWith('/$_songsFolderName') &&
          !customSd.endsWith('\\$_songsFolderName')) {
        roots.add(Directory('$customSd/$_songsFolderName'));
      }
      return roots;
    }

    final appDir = await getApplicationDocumentsDirectory();
    return [Directory('${appDir.path}/$_songsFolderName')];
  }

  Future<Directory> _getSongsDirectory({bool verifyWrite = false}) async {
    final cfg = await loadAppConfig();
    final customSd = normalizeStoragePath(cfg['sd_path'] as String?);

    if (customSd.isNotEmpty) {
      final sdDir = Directory(customSd);

      try {
        if (!await sdDir.exists()) {
          await sdDir.create(recursive: true);
        }
        if (verifyWrite) {
          final probe = File('${sdDir.path}/.karaogo_write_test');
          await probe.writeAsString('ok', flush: true);
          if (await probe.exists()) {
            await probe.delete();
          }
        }
        return sdDir;
      } on FileSystemException catch (e) {
        throw Exception(
          'O Android bloqueou a gravação na pasta "$customSd". '
          'Conceda permissão "Acesso a todos os arquivos" nas configurações '
          'do app ou selecione uma pasta permitida. ($e)',
        );
      }
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localDir = Directory('${appDir.path}/$_songsFolderName');

    if (!await localDir.exists()) {
      await localDir.create(recursive: true);
    }

    return localDir;
  }

  Future<String> getActiveStoragePath() async {
    final dir = await _getSongsDirectory();
    return dir.path;
  }

  final Map<String, Directory> _songDirs = {};
  final Map<String, Map<String, dynamic>> _songMeta = {};
  String? _indexedRoot;

  String _dirSlug(Directory dir) => dir.path.split(RegExp(r'[\\/]')).last;

  bool _safeSlug(String slug) =>
      slug.isNotEmpty &&
      slug != '.' &&
      slug != '..' &&
      !slug.contains(RegExp(r'[\\/:]'));

  Future<bool> _isValidSongDir(Directory dir) async {
    if (!await File('${dir.path}/lyrics.json').exists() ||
        !await File('${dir.path}/melody.json').exists()) {
      return false;
    }
    for (final ext in ['ogg', 'wav', 'mp3']) {
      if (await File('${dir.path}/instrumental.$ext').exists()) return true;
    }
    return false;
  }

  Future<Map<String, dynamic>> _readMeta(Directory dir) async {
    try {
      return Map<String, dynamic>.from(
        jsonDecode(await File('${dir.path}/meta.json').readAsString()) as Map,
      );
    } on FileSystemException {
      return {};
    } on FormatException {
      return {};
    }
  }

  List<Directory> _candidates(
    Directory root,
    String slug,
    Map<String, dynamic> meta,
  ) {
    final paths = <String>{};
    final explicit = (meta['song_path'] ?? '').toString().replaceAll('\\', '/');
    if (explicit.isNotEmpty && explicit.split('/').every((p) => _safeSlug(p))) {
      paths.add('${root.path}/$explicit');
    }
    paths.add('${root.path}/$slug');
    final zip = (meta['zip_path'] ?? '').toString().replaceAll('\\', '/');
    final parts = zip.split('/');
    if (parts.length >= 3 &&
        parts.first == 'zips' &&
        parts.skip(1).every(_safeSlug)) {
      final genre = parts.sublist(1, parts.length - 1).join('/');
      paths.add('${root.path}/songs/$genre/$slug');
      paths.add('${root.path}/$genre/$slug');
    }
    paths.add('${root.path}/songs/$slug');
    return paths.map((p) => Directory(p)).toList();
  }

  Future<void> _scan(Directory root) async {
    if (!await root.exists()) return;
    final pending = <Directory>[root];
    var scanned = 0;
    while (pending.isNotEmpty) {
      if (++scanned % 16 == 0) await Future<void>.delayed(Duration.zero);
      final dir = pending.removeLast();
      if (await _isValidSongDir(dir)) {
        final meta = await _readMeta(dir);
        final slug = (meta['slug'] ?? _dirSlug(dir)).toString();
        if (_safeSlug(slug)) {
          _songDirs.putIfAbsent(slug, () => dir);
          _songMeta.putIfAbsent(slug, () => {...meta, 'slug': slug});
        }
        continue;
      }
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory &&
            !['zips', '.zip_cache'].contains(_dirSlug(entity).toLowerCase()) &&
            !_dirSlug(entity).startsWith('.')) {
          pending.add(entity);
        }
      }
    }
  }

  Future<void>? _indexInFlight;

  Future<void> _ensureIndex({bool refresh = false}) async {
    final previous = _indexInFlight;
    if (previous != null) {
      await previous;
      if (!refresh) return;
    }
    final task = _buildIndex(refresh: refresh);
    _indexInFlight = task;
    try {
      await task;
    } finally {
      if (identical(_indexInFlight, task)) _indexInFlight = null;
    }
  }

  Future<void> _buildIndex({bool refresh = false}) async {
    final roots = await _getActiveSearchRoots();
    final root = roots.first;
    if (!refresh && _indexedRoot == root.path) return;
    _indexedRoot = null;
    _songDirs.clear();
    _songMeta.clear();
    for (final dir in roots) {
      if (!await dir.exists()) continue;
      final catalog = File('${dir.path}/catalog.json');
      if (!await catalog.exists()) {
        await _scan(dir);
        continue;
      }
      final raw = await catalog.readAsString();
      final decoded = await Isolate.run(() => jsonDecode(raw));
      final entries = decoded is List ? decoded : (decoded as Map)['songs'];
      if (entries is! List) {
        throw FormatException('Catalogo invalido: ${catalog.path}');
      }
      final flat = <String>{};
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) flat.add(_dirSlug(entity));
      }
      var processed = 0;
      for (final item in entries) {
        if (++processed % 64 == 0) await Future<void>.delayed(Duration.zero);
        if (item is! Map) continue;
        final meta = Map<String, dynamic>.from(item);
        final slug = (meta['slug'] ?? '').toString();
        if (!_safeSlug(slug) || _songMeta.containsKey(slug)) continue;
        final candidates = _candidates(dir, slug, meta);
        final chosen = meta['song_path'] != null
            ? candidates.first
            : flat.contains(slug)
            ? Directory('${dir.path}/$slug')
            : flat.contains('songs') && candidates.length > 2
            ? candidates[1]
            : candidates.length > 2
            ? candidates[2]
            : candidates.first;
        _songDirs[slug] = chosen;
        _songMeta[slug] = meta;
      }
      // Include older downloads not yet recorded in the catalog.
      for (final slug in flat) {
        if (!_safeSlug(slug) ||
            _songMeta.containsKey(slug) ||
            ['songs', 'zips', _songsFolderName].contains(slug) ||
            slug.startsWith('.')) {
          continue;
        }
        final candidate = Directory('${dir.path}/$slug');
        if (!await _isValidSongDir(candidate)) continue;
        final meta = await _readMeta(candidate);
        final key = (meta['slug'] ?? slug).toString();
        if (!_safeSlug(key)) continue;
        _songDirs.putIfAbsent(key, () => candidate);
        _songMeta.putIfAbsent(key, () => {...meta, 'slug': key});
      }
    }
    _indexedRoot = root.path;
  }

  Future<Directory?> _resolveSongDir(String slug) async {
    await _ensureIndex();
    final cached = _songDirs[slug];
    if (cached != null && await _isValidSongDir(cached)) return cached;
    final meta = _songMeta[slug];
    if (meta == null) return null;
    for (final root in await _getActiveSearchRoots()) {
      for (final dir in _candidates(root, slug, meta)) {
        if (await _isValidSongDir(dir)) {
          _songDirs[slug] = dir;
          return dir;
        }
      }
    }
    return null;
  }

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    await _ensureIndex(refresh: true);
    return _songMeta.entries.map((entry) {
      final meta = entry.value;
      final dir = _songDirs[entry.key]!;
      return SongMetadata.fromJson(
        meta,
        entry.key,
        coverPath: meta['has_cover'] == false ? null : '${dir.path}/cover.jpg',
      );
    }).toList();
  }

  Future<void> _updateCatalog(
    Directory root,
    String slug,
    Map<String, dynamic>? meta,
  ) async {
    final file = File('${root.path}/catalog.json');
    if (!await file.exists()) return;
    final decoded = jsonDecode(await file.readAsString());
    final entries = decoded is List ? decoded : (decoded as Map)['songs'];
    if (entries is! List) throw const FormatException('Catalogo invalido');
    entries.removeWhere((item) => item is Map && item['slug'] == slug);
    if (meta != null) entries.add(meta);
    if (decoded is Map) {
      decoded['total_songs'] = entries.length;
      decoded['updated_at'] = DateTime.now().toUtc().toIso8601String();
    }
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(decoded), flush: true);
    await temp.rename(file.path);
  }

  Future<void> deleteLocalSong(String slug) async {
    if (!_safeSlug(slug)) throw ArgumentError('Slug invalido');
    final target = await _resolveSongDir(slug);
    if (target == null) return;
    await target.delete(recursive: true);
    _indexedRoot = null;
    for (final root in await _getActiveSearchRoots()) {
      await _updateCatalog(root, slug, null);
    }
  }

  Future<String> _resolveAssetAudioPath(String slug) async {
    for (final ext in ['ogg', 'wav', 'mp3']) {
      final candidate = 'assets/songs/$slug/instrumental.$ext';

      try {
        await rootBundle.load(candidate);
        return candidate;
      } catch (_) {}
    }

    return 'assets/songs/$slug/instrumental.ogg';
  }

  Future<SongBundleData> loadSongData(String slug, String serverUrl) async {
    final songDir = await _resolveSongDir(slug);

    if (songDir != null) {
      final lyricsFile = File('${songDir.path}/lyrics.json');
      final melodyFile = File('${songDir.path}/melody.json');

      if (await lyricsFile.exists() && await melodyFile.exists()) {
        File? audioFile;

        for (final ext in ['ogg', 'wav', 'mp3']) {
          final f = File('${songDir.path}/instrumental.$ext');
          if (await f.exists()) {
            audioFile = f;
            break;
          }
        }

        if (audioFile != null) {
          Map<String, dynamic> metaMap = {...?_songMeta[slug]};
          final metaFile = File('${songDir.path}/meta.json');

          if (await metaFile.exists()) {
            try {
              metaMap =
                  jsonDecode(await metaFile.readAsString())
                      as Map<String, dynamic>;
            } catch (_) {}
          }

          final coverFile = File('${songDir.path}/cover.jpg');

          return SongBundleData(
            meta: SongMetadata.fromJson(
              metaMap,
              slug,
              coverPath: await coverFile.exists() ? coverFile.path : null,
            ),
            lyricsRaw: await lyricsFile.readAsString(),
            melodyRaw: await melodyFile.readAsString(),
            audioUri: audioFile.path,
            isAsset: false,
          );
        }
      }
    }

    final lyricsRaw = await rootBundle.loadString(
      'assets/songs/$slug/lyrics.json',
    );

    final melodyRaw = await rootBundle.loadString(
      'assets/songs/$slug/melody.json',
    );

    final audioAsset = await _resolveAssetAudioPath(slug);

    Map<String, dynamic> metaMap = {};

    try {
      metaMap =
          jsonDecode(
                await rootBundle.loadString('assets/songs/$slug/meta.json'),
              )
              as Map<String, dynamic>;
    } catch (_) {}

    return SongBundleData(
      meta: SongMetadata.fromJson(metaMap, slug),
      lyricsRaw: lyricsRaw,
      melodyRaw: melodyRaw,
      audioUri: audioAsset,
      isAsset: true,
    );
  }

  Future<List<RemoteSongInfo>> fetchRemoteCatalog(String serverUrl) async {
    final base = _normalizeBaseUrl(serverUrl);

    final resp = await http
        .get(Uri.parse('$base/api/songs'))
        .timeout(const Duration(seconds: 65));

    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode} em $base/api/songs');
    }

    final data =
        jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;

    final list = (data['songs'] as List<dynamic>?) ?? [];

    return list.map((item) {
      final m = Map<String, dynamic>.from(item as Map);
      final rawGenre = m['genre']?.toString().trim() ?? '';

      return RemoteSongInfo(
        slug: m['slug']?.toString() ?? '',
        title: m['title']?.toString() ?? (m['slug']?.toString() ?? ''),
        requestedBy: m['requested_by']?.toString() ?? 'KaraoGO!',
        language: m['language']?.toString() ?? '',
        genre: rawGenre.isNotEmpty ? rawGenre : 'Outros',
        durationSec: double.tryParse(m['duration_sec']?.toString() ?? '0') ?? 0,
        sizeMb: double.tryParse(m['size_mb']?.toString() ?? '0') ?? 0,
        source: m['source']?.toString() ?? 'temp',
        hasCover: m['has_cover'] == true,
      );
    }).toList();
  }

  Future<void> downloadAndInstallSong(String serverUrl, String slug) async {
    if (!_safeSlug(slug)) throw ArgumentError('Slug invalido');
    final base = _normalizeBaseUrl(serverUrl);
    final dir = await _getSongsDirectory(verifyWrite: true);
    final destination = Directory('${dir.path}/$slug');
    final songDir = await dir.createTemp('.karaogo_download_');
    try {
      final zipResp = await http
          .get(Uri.parse('$base/api/songs/$slug/download'))
          .timeout(const Duration(seconds: 120));

      if (zipResp.statusCode != 200 || zipResp.bodyBytes.isEmpty) {
        throw Exception('Falha ao baixar bundle.zip (${zipResp.statusCode})');
      }

      final archive = ZipDecoder().decodeBytes(zipResp.bodyBytes);

      for (final file in archive) {
        if (!file.isFile) continue;

        final fileName = file.name.split('/').last;
        if (!_safeSlug(fileName)) continue;

        final outFile = File('${songDir.path}/$fileName');

        await outFile.writeAsBytes(file.content as List<int>, flush: true);
      }

      if (!await File('${songDir.path}/cover.jpg').exists()) {
        try {
          final coverResp = await http
              .get(Uri.parse('$base/api/songs/$slug/cover'))
              .timeout(const Duration(seconds: 30));

          if (coverResp.statusCode == 200 && coverResp.bodyBytes.isNotEmpty) {
            await File(
              '${songDir.path}/cover.jpg',
            ).writeAsBytes(coverResp.bodyBytes, flush: true);
          }
        } catch (_) {}
      }

      if (!await File('${songDir.path}/meta.json').exists()) {
        await File('${songDir.path}/meta.json').writeAsString(
          jsonEncode({
            'slug': slug,
            'title': slug,
            'requested_by': 'KaraoGO!',
            'genre': 'Outros',
          }),
          flush: true,
        );
      }

      final hasLyrics = await File('${songDir.path}/lyrics.json').exists();
      final hasMelody = await File('${songDir.path}/melody.json').exists();
      final hasAudio =
          await File('${songDir.path}/instrumental.ogg').exists() ||
          await File('${songDir.path}/instrumental.wav').exists() ||
          await File('${songDir.path}/instrumental.mp3').exists();

      if (!hasLyrics || !hasMelody || !hasAudio) {
        await songDir.delete(recursive: true);

        throw Exception(
          'Pacote incompleto (lyrics=$hasLyrics, melody=$hasMelody, '
          'audio=$hasAudio)',
        );
      }
      final meta = await _readMeta(songDir);
      meta['slug'] = slug;
      meta['song_path'] = slug;
      meta['has_cover'] = await File('${songDir.path}/cover.jpg').exists();
      final existing = await _resolveSongDir(slug);
      final target = existing ?? destination;
      if (await target.exists()) await target.delete(recursive: true);
      await songDir.rename(target.path);
      final relative = target.path
          .substring(dir.path.length + 1)
          .replaceAll('\\', '/');
      meta['song_path'] = relative;
      _indexedRoot = null;
      await _updateCatalog(dir, slug, meta);
    } finally {
      if (await songDir.exists()) await songDir.delete(recursive: true);
    }
  }
}
