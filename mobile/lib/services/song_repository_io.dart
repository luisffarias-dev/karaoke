import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../models/song_models.dart';

class SongRepository {
  Future<File> _getConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/karaoke_config.json');
  }

  Future<Map<String, dynamic>> loadAppConfig() async {
    try {
      final file = await _getConfigFile();
      if (await file.exists()) {
        return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      }
    } catch (_) {}
    return {};
  }

  Future<void> saveAppConfig({
    String? userName,
    String? serverUrl,
    String? sdPath,
    double? musicVolume,
    double? vocalGain,
    double? latencyOffsetMs,
  }) async {
    final cfg = await loadAppConfig();
    if (userName != null) cfg['user_name'] = userName;
    if (serverUrl != null) cfg['server_url'] = serverUrl;
    if (sdPath != null) cfg['sd_path'] = sdPath;
    if (musicVolume != null) cfg['music_volume'] = musicVolume;
    if (vocalGain != null) cfg['vocal_gain'] = vocalGain;
    if (latencyOffsetMs != null) cfg['latency_ms'] = latencyOffsetMs;
    final file = await _getConfigFile();
    await file.writeAsString(jsonEncode(cfg));
  }

  Future<List<Directory>> _getCandidateSongRoots() async {
    final roots = <Directory>[];
    final cfg = await loadAppConfig();
    final customSd = (cfg['sd_path'] as String?)?.trim() ?? '';

    if (customSd.isNotEmpty) {
      final cleanSd = customSd.replaceAll(RegExp(r'[\\/]+$'), '');
      roots.add(Directory('$cleanSd/karaoke_songs'));
      roots.add(Directory(cleanSd));
    }

    if (Platform.isAndroid) {
      try {
        final storageDir = Directory('/storage');
        if (await storageDir.exists()) {
          await for (final vol in storageDir.list()) {
            if (vol is Directory) {
              final name = vol.uri.pathSegments.where((s) => s.isNotEmpty).last;
              if (name == 'emulated' || name == 'self') continue;
              roots.add(Directory('${vol.path}/karaoke_songs'));
              roots.add(vol);
            }
          }
        }
      } catch (_) {}
    }

    final appDir = await getApplicationDocumentsDirectory();
    roots.add(Directory('${appDir.path}/karaoke_songs'));
    return roots;
  }

  Future<Directory> _getSongsDirectory() async {
    final cfg = await loadAppConfig();
    final customSd = (cfg['sd_path'] as String?)?.trim() ?? '';
    if (customSd.isNotEmpty) {
      final cleanSd = customSd.replaceAll(RegExp(r'[\\/]+$'), '');
      final sdDir = Directory('$cleanSd/karaoke_songs');
      if (!await sdDir.exists()) {
        await sdDir.create(recursive: true);
      }
      return sdDir;
    }
    final appDir = await getApplicationDocumentsDirectory();
    final localDir = Directory('${appDir.path}/karaoke_songs');
    if (!await localDir.exists()) {
      await localDir.create(recursive: true);
    }
    return localDir;
  }

  Future<String> getActiveStoragePath() async {
    final dir = await _getSongsDirectory();
    return dir.path;
  }

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    final List<SongMetadata> result = [];
    final seenSlugs = <String>{};

    // 1. Varre Pendrive / Cartão SD / Armazenamento local
    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      if (!await dir.exists()) continue;
      try {
        await for (final entity in dir.list()) {
          if (entity is Directory) {
            final slug = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
            if (seenSlugs.contains(slug)) continue;
            final lyricsFile = File('${entity.path}/lyrics.json');
            final melodyFile = File('${entity.path}/melody.json');
            if (!await lyricsFile.exists() || !await melodyFile.exists()) continue;

            final metaFile = File('${entity.path}/meta.json');
            Map<String, dynamic> metaMap = {};
            if (await metaFile.exists()) {
              try {
                metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
              } catch (_) {}
            }
            result.add(SongMetadata.fromJson(metaMap, slug));
            seenSlugs.add(slug);
          }
        }
      } catch (_) {}
    }

    // 2. Carrega músicas embutidas no APK (assets/songs/catalog.json)
    try {
      final rawCatalog = await rootBundle.loadString('assets/songs/catalog.json');
      final list = jsonDecode(rawCatalog) as List<dynamic>;
      for (final item in list) {
        final slug = item.toString();
        if (seenSlugs.contains(slug)) continue;
        Map<String, dynamic> metaMap = {'slug': slug, 'title': slug, 'requested_by': 'Offline'};
        try {
          final metaStr = await rootBundle.loadString('assets/songs/$slug/meta.json');
          metaMap = jsonDecode(metaStr) as Map<String, dynamic>;
        } catch (_) {}
        result.add(SongMetadata.fromJson(metaMap, slug));
        seenSlugs.add(slug);
      }
    } catch (_) {}

    return result;
  }

  Future<void> deleteLocalSong(String slug) async {
    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      final songDir = Directory('${dir.path}/$slug');
      if (await songDir.exists()) {
        try {
          await songDir.delete(recursive: true);
        } catch (_) {}
      }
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
    // 1. Prioriza mídia externa (Pendrive / Cartão SD) ou armazenamento local
    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      final songDir = Directory('${dir.path}/$slug');
      final lyricsFile = File('${songDir.path}/lyrics.json');
      final melodyFile = File('${songDir.path}/melody.json');
      if (await lyricsFile.exists() && await melodyFile.exists()) {
        final metaFile = File('${songDir.path}/meta.json');
        final oggFile = File('${songDir.path}/instrumental.ogg');
        final wavFile = File('${songDir.path}/instrumental.wav');
        final mp3File = File('${songDir.path}/instrumental.mp3');
        final audioPath = await oggFile.exists()
            ? oggFile.path
            : (await wavFile.exists() ? wavFile.path : mp3File.path);

        Map<String, dynamic> metaMap = {};
        if (await metaFile.exists()) {
          metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
        }

        return SongBundleData(
          meta: SongMetadata.fromJson(metaMap, slug),
          lyricsRaw: await lyricsFile.readAsString(),
          melodyRaw: await melodyFile.readAsString(),
          audioUri: audioPath,
          isAsset: false,
        );
      }
    }

    // 2. Fallback exclusivo para assets internos do APK (sem chamada HTTP offline)
    final lyricsRaw = await rootBundle.loadString('assets/songs/$slug/lyrics.json');
    final melodyRaw = await rootBundle.loadString('assets/songs/$slug/melody.json');
    final audioAsset = await _resolveAssetAudioPath(slug);
    Map<String, dynamic> metaMap = {};
    try {
      metaMap = jsonDecode(await rootBundle.loadString('assets/songs/$slug/meta.json')) as Map<String, dynamic>;
    } catch (_) {}

    return SongBundleData(
      meta: SongMetadata.fromJson(metaMap, slug),
      lyricsRaw: lyricsRaw,
      melodyRaw: melodyRaw,
      audioUri: audioAsset,
      isAsset: true,
    );
  }

  Future<YouTubeJobStatus> submitYouTubeUrl(
    String serverUrl,
    String youtubeUrl, {
    String requestedBy = 'Convidado',
    String? customTitle,
  }) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final resp = await http.post(
      Uri.parse('$base/api/process-youtube'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'url': youtubeUrl.trim(),
        'requested_by': requestedBy.trim().isEmpty ? 'Convidado' : requestedBy.trim(),
        if (customTitle != null && customTitle.trim().isNotEmpty) 'custom_title': customTitle.trim(),
      }),
    );
    if (resp.statusCode != 200) {
      throw Exception('Erro ao enviar link (${resp.statusCode}): ${resp.body}');
    }
    return YouTubeJobStatus.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<YouTubeJobStatus> getJobStatus(String serverUrl, String jobId) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final resp = await http.get(Uri.parse('$base/api/jobs/$jobId'));
    if (resp.statusCode != 200) {
      throw Exception('Erro ao consultar job: ${resp.statusCode}');
    }
    return YouTubeJobStatus.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<List<RemoteSongInfo>> fetchRemoteCatalog(String serverUrl) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final resp = await http.get(Uri.parse('$base/api/songs'));
    if (resp.statusCode != 200) {
      throw Exception('Falha ao conectar no servidor (${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = (data['songs'] as List<dynamic>?) ?? [];
    return list.map((item) {
      final m = item as Map<String, dynamic>;
      return RemoteSongInfo(
        slug: m['slug'] as String,
        title: (m['title'] as String?) ?? m['slug'] as String,
        requestedBy: (m['requested_by'] as String?) ?? 'Geral',
        language: (m['language'] as String?) ?? '',
        durationSec: ((m['duration_sec'] ?? 0) as num).toDouble(),
        sizeMb: ((m['size_mb'] ?? 0) as num).toDouble(),
      );
    }).toList();
  }

  Future<void> downloadAndInstallSong(
    String serverUrl,
    String slug, {
    String? overrideRequestedBy,
  }) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final dir = await _getSongsDirectory();
    final songDir = Directory('${dir.path}/$slug');
    if (!await songDir.exists()) {
      await songDir.create(recursive: true);
    }

    final metaResp = await http.get(Uri.parse('$base/api/songs/$slug/meta'));
    final lyricsResp = await http.get(Uri.parse('$base/api/songs/$slug/lyrics'));
    final melodyResp = await http.get(Uri.parse('$base/api/songs/$slug/melody'));
    final audioResp = await http.get(Uri.parse('$base/api/songs/$slug/audio'));

    if (lyricsResp.statusCode != 200 || melodyResp.statusCode != 200 || audioResp.statusCode != 200) {
      throw Exception('Erro ao baixar arquivos da música $slug');
    }

    Map<String, dynamic> metaMap = {};
    if (metaResp.statusCode == 200) {
      metaMap = jsonDecode(metaResp.body) as Map<String, dynamic>;
    }
    if (overrideRequestedBy != null && overrideRequestedBy.trim().isNotEmpty) {
      metaMap['requested_by'] = overrideRequestedBy.trim();
    }

    await File('${songDir.path}/meta.json').writeAsString(jsonEncode(metaMap));
    await File('${songDir.path}/lyrics.json').writeAsBytes(lyricsResp.bodyBytes);
    await File('${songDir.path}/melody.json').writeAsBytes(melodyResp.bodyBytes);
    await File('${songDir.path}/instrumental.ogg').writeAsBytes(audioResp.bodyBytes);
  }
}

