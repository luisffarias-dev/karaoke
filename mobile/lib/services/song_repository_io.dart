import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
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
        final m = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final url = (m['server_url'] ?? '').toString().trim();
        if (url.isEmpty || url.contains('192.168.')) {
          m['server_url'] = 'http://localhost:3000';
        }
        return m;
      }
    } catch (_) {}
    return {'server_url': 'http://localhost:3000'};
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
    if (serverUrl != null) cfg['server_url'] = serverUrl;
    if (sdPath != null) cfg['sd_path'] = sdPath;
    if (musicVolume != null) cfg['music_volume'] = musicVolume;
    if (vocalGain != null) cfg['vocal_gain'] = vocalGain;
    if (latencyOffsetMs != null) cfg['latency_ms'] = latencyOffsetMs;
    if (lobbyVolume != null) cfg['lobby_volume'] = lobbyVolume;
    final file = await _getConfigFile();
    await file.writeAsString(jsonEncode(cfg));
  }

  Future<List<Directory>> _getCandidateSongRoots() async {
    final roots = <Directory>[];
    final cfg = await loadAppConfig();
    final customSd = (cfg['sd_path'] as String?)?.trim() ?? '';

    if (customSd.isNotEmpty) {
      final cleanSd = customSd.replaceAll(RegExp(r'[\\/]+$'), '');
      roots.add(Directory(cleanSd));
      roots.add(Directory('$cleanSd/karaoke_songs'));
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
      final sdDir = Directory(cleanSd);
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

    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      if (!await dir.exists()) continue;
      try {
        await for (final entity in dir.list()) {
          if (entity is Directory) {
            final parts = entity.path
                .split(RegExp(r'[\\/]'))
                .where((s) => s.isNotEmpty)
                .toList();
            if (parts.isEmpty) continue;
            final slug = parts.last;
            if (seenSlugs.contains(slug)) continue;

            final lyricsFile = File('${entity.path}/lyrics.json');
            final melodyFile = File('${entity.path}/melody.json');
            if (!await lyricsFile.exists() || !await melodyFile.exists()) continue;

            final metaFile = File('${entity.path}/meta.json');
            final coverFile = File('${entity.path}/cover.jpg');
            Map<String, dynamic> metaMap = {};
            if (await metaFile.exists()) {
              try {
                metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
              } catch (_) {}
            }
            result.add(SongMetadata.fromJson(
              metaMap,
              slug,
              coverPath: await coverFile.exists() ? coverFile.path : null,
            ));
            seenSlugs.add(slug);
          }
        }
      } catch (_) {}
    }

    return result;
  }

  Future<void> deleteLocalSong(String slug) async {
    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      final songDir = Directory('${dir.path}/$slug');
      if (await songDir.exists()) {
        await songDir.delete(recursive: true);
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
    final roots = await _getCandidateSongRoots();
    for (final dir in roots) {
      final songDir = Directory('${dir.path}/$slug');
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
              metaMap = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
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

  Future<List<RemoteSongInfo>> fetchRemoteCatalog(String serverUrl) async {
    final rawBase = serverUrl.trim().isNotEmpty ? serverUrl.trim() : 'http://localhost:3000';
    final base = rawBase.replaceAll(RegExp(r'/+$'), '');
    final resp = await http
        .get(Uri.parse('$base/api/songs'))
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode} em $base/api/songs');
    }
    final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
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
    final rawBase = serverUrl.trim().isNotEmpty ? serverUrl.trim() : 'http://localhost:3000';
    final base = rawBase.replaceAll(RegExp(r'/+$'), '');
    final dir = await _getSongsDirectory();
    final songDir = Directory('${dir.path}/$slug');
    if (await songDir.exists()) {
      await songDir.delete(recursive: true);
    }
    await songDir.create(recursive: true);

    final zipResp = await http.get(Uri.parse('$base/api/songs/$slug/download'));
    if (zipResp.statusCode != 200 || zipResp.bodyBytes.isEmpty) {
      throw Exception('Falha ao baixar bundle.zip (${zipResp.statusCode})');
    }

    final archive = ZipDecoder().decodeBytes(zipResp.bodyBytes);
    for (final file in archive) {
      if (!file.isFile) continue;
      final fileName = file.name.split('/').last;
      if (fileName.isEmpty) continue;
      final outFile = File('${songDir.path}/$fileName');
      await outFile.writeAsBytes(file.content as List<int>);
    }

    if (!await File('${songDir.path}/cover.jpg').exists()) {
      try {
        final coverResp = await http.get(Uri.parse('$base/api/songs/$slug/cover'));
        if (coverResp.statusCode == 200 && coverResp.bodyBytes.isNotEmpty) {
          await File('${songDir.path}/cover.jpg').writeAsBytes(coverResp.bodyBytes);
        }
      } catch (_) {}
    }

    if (!await File('${songDir.path}/meta.json').exists()) {
      await File('${songDir.path}/meta.json').writeAsString(
        jsonEncode({'slug': slug, 'title': slug, 'requested_by': 'KaraoGO!', 'genre': 'Outros'}),
      );
    }

    final hasLyrics = await File('${songDir.path}/lyrics.json').exists();
    final hasMelody = await File('${songDir.path}/melody.json').exists();
    final hasAudio = await File('${songDir.path}/instrumental.ogg').exists() ||
        await File('${songDir.path}/instrumental.wav').exists() ||
        await File('${songDir.path}/instrumental.mp3').exists();

    if (!hasLyrics || !hasMelody || !hasAudio) {
      await songDir.delete(recursive: true);
      throw Exception('Pacote incompleto (lyrics=$hasLyrics, melody=$hasMelody, audio=$hasAudio)');
    }
  }
}