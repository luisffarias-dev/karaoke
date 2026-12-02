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

  Future<Directory> _getSongsDirectory() async {
    final cfg = await loadAppConfig();
    final customSd = (cfg['sd_path'] as String?)?.trim() ?? '';
    if (customSd.isNotEmpty) {
      final sdDir = Directory('$customSd/karaoke_songs');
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
    final List<SongMetadata> result = [
      SongMetadata(
        slug: 'demo_track',
        title: 'Demo Track (Offline)',
        requestedBy: 'Sistema',
        durationSec: 30.0,
      ),
    ];

    final dir = await _getSongsDirectory();
    if (!await dir.exists()) return result;

    await for (final entity in dir.list()) {
      if (entity is Directory) {
        final slug = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        final metaFile = File('${entity.path}/meta.json');
        final lyricsFile = File('${entity.path}/lyrics.json');
        if (!await lyricsFile.exists()) continue;

        Map<String, dynamic> metaMap = {};
        if (await metaFile.exists()) {
          try {
            metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          } catch (_) {}
        }
        result.add(SongMetadata.fromJson(metaMap, slug));
      }
    }
    return result;
  }

  Future<void> deleteLocalSong(String slug) async {
    if (slug == 'demo_track') return;
    final dir = await _getSongsDirectory();
    final songDir = Directory('${dir.path}/$slug');
    if (await songDir.exists()) {
      await songDir.delete(recursive: true);
    }
  }

  Future<SongBundleData> loadSongData(String slug, String serverUrl) async {
    if (slug == 'demo_track') {
      final lyricsRaw = await rootBundle.loadString('assets/songs/demo_track/lyrics.json');
      final melodyRaw = await rootBundle.loadString('assets/songs/demo_track/melody.json');
      return SongBundleData(
        meta: SongMetadata(
          slug: 'demo_track',
          title: 'Demo Track (Offline)',
          requestedBy: 'Sistema',
        ),
        lyricsRaw: lyricsRaw,
        melodyRaw: melodyRaw,
        audioUri: 'assets/songs/demo_track/instrumental.ogg',
        isAsset: true,
      );
    }

    final dir = await _getSongsDirectory();
    final songDir = Directory('${dir.path}/$slug');
    final metaFile = File('${songDir.path}/meta.json');
    final lyricsFile = File('${songDir.path}/lyrics.json');
    final melodyFile = File('${songDir.path}/melody.json');
    final audioFile = File('${songDir.path}/instrumental.ogg');

    Map<String, dynamic> metaMap = {};
    if (await metaFile.exists()) {
      metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    }

    return SongBundleData(
      meta: SongMetadata.fromJson(metaMap, slug),
      lyricsRaw: await lyricsFile.readAsString(),
      melodyRaw: await melodyFile.readAsString(),
      audioUri: audioFile.path,
      isAsset: false,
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
