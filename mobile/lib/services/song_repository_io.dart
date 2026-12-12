
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/song_models.dart';

class SongRepository {
  static const String defaultServerUrl =
      'https://hawks011-karaoke.hf.space';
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
        final m =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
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

  Future<Directory> _getZipExtractCacheDir() async {
    final tmp = await getTemporaryDirectory();
    final cacheDir = Directory('${tmp.path}/karaogo_local_zips');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  String _dirSlug(Directory dir) {
    final parts = dir.path
        .split(RegExp(r'[\\/]'))
        .where((s) => s.isNotEmpty)
        .toList();
    return parts.isNotEmpty ? parts.last : 'unknown_song';
  }

  Future<bool> _isValidSongDir(Directory dir) async {
    final hasLyrics = await File('${dir.path}/lyrics.json').exists();
    final hasMelody = await File('${dir.path}/melody.json').exists();
    if (!hasLyrics || !hasMelody) return false;

    for (final ext in ['ogg', 'wav', 'mp3']) {
      if (await File('${dir.path}/instrumental.$ext').exists()) {
        return true;
      }
    }
    return false;
  }

  Future<Directory?> _extractLocalZipIfNeeded(File zipFile) async {
    try {
      final rawName = zipFile.path.split(RegExp(r'[\\/]')).last;
      final slug =
          rawName.replaceAll(RegExp(r'\.zip$', caseSensitive: false), '');
      if (slug.isEmpty) return null;

      final cacheRoot = await _getZipExtractCacheDir();
      final targetDir = Directory('${cacheRoot.path}/$slug');

      if (await _isValidSongDir(targetDir)) {
        return targetDir;
      }

      if (await targetDir.exists()) {
        await targetDir.delete(recursive: true);
      }
      await targetDir.create(recursive: true);

      final bytes = await zipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      for (final file in archive) {
        if (!file.isFile) continue;
        final fileName = file.name.split('/').last.split('\\').last;
        if (fileName.isEmpty) continue;
        await File('${targetDir.path}/$fileName')
            .writeAsBytes(file.content as List<int>, flush: true);
      }

      if (await _isValidSongDir(targetDir)) {
        return targetDir;
      }
    } catch (_) {}
    return null;
  }

  Future<Map<String, Directory>> _discoverAllLocalSongDirs() async {
    final found = <String, Directory>{};
    final roots = await _getActiveSearchRoots();

    for (final root in roots) {
      if (!await root.exists()) continue;

      if (await _isValidSongDir(root)) {
        final slug = _dirSlug(root);
        found.putIfAbsent(slug, () => root);
      }

      try {
        await for (final entity
            in root.list(recursive: true, followLinks: false)) {
          if (entity is Directory) {
            if (await _isValidSongDir(entity)) {
              final slug = _dirSlug(entity);
              found.putIfAbsent(slug, () => entity);
            }
          } else if (entity is File &&
              entity.path.toLowerCase().endsWith('.zip')) {
            final extractedDir = await _extractLocalZipIfNeeded(entity);
            if (extractedDir != null) {
              final slug = _dirSlug(extractedDir);
              found.putIfAbsent(slug, () => extractedDir);
            }
          }
        }
      } catch (_) {}
    }

    return found;
  }

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    final List<SongMetadata> result = [];
    final songDirs = await _discoverAllLocalSongDirs();

    for (final entry in songDirs.entries) {
      final slug = entry.key;
      final dir = entry.value;
      final metaFile = File('${dir.path}/meta.json');
      final coverFile = File('${dir.path}/cover.jpg');

      Map<String, dynamic> metaMap = {};
      if (await metaFile.exists()) {
        try {
          metaMap =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
        } catch (_) {}
      }

      final resolvedSlug =
          (metaMap['slug']?.toString().trim().isNotEmpty ?? false)
              ? metaMap['slug'].toString().trim()
              : slug;

      result.add(
        SongMetadata.fromJson(
          metaMap,
          resolvedSlug,
          coverPath: await coverFile.exists() ? coverFile.path : null,
        ),
      );
    }

    return result;
  }

  Future<void> deleteLocalSong(String slug) async {
    final songDirs = await _discoverAllLocalSongDirs();
    final target = songDirs[slug];
    if (target != null && await target.exists()) {
      try {
        await target.delete(recursive: true);
      } catch (_) {}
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

  Future<SongBundleData> loadSongData(
    String slug,
    String serverUrl,
  ) async {
    final songDirs = await _discoverAllLocalSongDirs();
    final songDir = songDirs[slug];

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
          Map<String, dynamic> metaMap = {};
          final metaFile = File('${songDir.path}/meta.json');

          if (await metaFile.exists()) {
            try {
              metaMap = jsonDecode(await metaFile.readAsString())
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

    final lyricsRaw =
        await rootBundle.loadString('assets/songs/$slug/lyrics.json');

    final melodyRaw =
        await rootBundle.loadString('assets/songs/$slug/melody.json');

    final audioAsset = await _resolveAssetAudioPath(slug);

    Map<String, dynamic> metaMap = {};

    try {
      metaMap = jsonDecode(
        await rootBundle.loadString('assets/songs/$slug/meta.json'),
      ) as Map<String, dynamic>;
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
        durationSec:
            double.tryParse(m['duration_sec']?.toString() ?? '0') ?? 0,
        sizeMb: double.tryParse(m['size_mb']?.toString() ?? '0') ?? 0,
        source: m['source']?.toString() ?? 'temp',
        hasCover: m['has_cover'] == true,
      );
    }).toList();
  }

  Future<void> downloadAndInstallSong(
    String serverUrl,
    String slug,
  ) async {
    final base = _normalizeBaseUrl(serverUrl);
    final dir = await _getSongsDirectory(verifyWrite: true);
    final songDir = Directory('${dir.path}/$slug');

    if (await songDir.exists()) {
      await songDir.delete(recursive: true);
    }

    await songDir.create(recursive: true);

    final zipResp = await http
        .get(Uri.parse('$base/api/songs/$slug/download'))
        .timeout(const Duration(seconds: 120));

    if (zipResp.statusCode != 200 || zipResp.bodyBytes.isEmpty) {
      throw Exception(
        'Falha ao baixar bundle.zip (${zipResp.statusCode})',
      );
    }

    final archive = ZipDecoder().decodeBytes(zipResp.bodyBytes);

    for (final file in archive) {
      if (!file.isFile) continue;

      final fileName = file.name.split('/').last;
      if (fileName.isEmpty) continue;

      final outFile = File('${songDir.path}/$fileName');

      await outFile.writeAsBytes(
        file.content as List<int>,
        flush: true,
      );
    }

    if (!await File('${songDir.path}/cover.jpg').exists()) {
      try {
        final coverResp = await http
            .get(Uri.parse('$base/api/songs/$slug/cover'))
            .timeout(const Duration(seconds: 30));

        if (coverResp.statusCode == 200 && coverResp.bodyBytes.isNotEmpty) {
          await File('${songDir.path}/cover.jpg')
              .writeAsBytes(coverResp.bodyBytes, flush: true);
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
  }
}
