import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import '../models/song_models.dart';

class SongRepository {
  static final Map<String, dynamic> _webConfig = {
    'user_name': 'Luis',
    'server_url': 'http://127.0.0.1:3000',
    'sd_path': '',
    'music_volume': 0.85,
    'vocal_gain': 1.25,
    'latency_ms': 0.0,
  };

  static final List> _webCatalog = [];
  static bool _assetsLoaded = false;
  static final Map<String, SongBundleData> _webBundles = {};

  Future<void> _ensureBundledAssetsLoaded() async {
    if (_assetsLoaded) return;
    _assetsLoaded = true;
    try {
      final rawCatalog = await rootBundle.loadString('assets/songs/catalog.json');
      final list = jsonDecode(rawCatalog) as List<dynamic>;
      for (final item in list) {
        final slug = item.toString();
        Map<String, dynamic> metaMap = {'slug': slug, 'title': slug, 'requested_by': 'Offline'};
        try {
          final metaStr = await rootBundle.loadString('assets/songs/$slug/meta.json');
          metaMap = jsonDecode(metaStr) as Map<String, dynamic>;
        } catch (_) {}
        metaMap['slug'] = slug;
        metaMap['is_asset'] = true;
        if (!_webCatalog.any((e) => e['slug'] == slug)) {
          _webCatalog.add(metaMap);
        }
      }
    } catch (_) {}
  }

  Future<Map<String, dynamic>> loadAppConfig() async => Map<String, dynamic>.from(_webConfig);

  Future<void> saveAppConfig({
    String? userName,
    String? serverUrl,
    String? sdPath,
    double? musicVolume,
    double? vocalGain,
    double? latencyOffsetMs,
  }) async {
    if (userName != null) _webConfig['user_name'] = userName;
    if (serverUrl != null) _webConfig['server_url'] = serverUrl;
    if (sdPath != null) _webConfig['sd_path'] = sdPath;
    if (musicVolume != null) _webConfig['music_volume'] = musicVolume;
    if (vocalGain != null) _webConfig['vocal_gain'] = vocalGain;
    if (latencyOffsetMs != null) _webConfig['latency_ms'] = latencyOffsetMs;
  }

  Future<String> getActiveStoragePath() async => 'Assets Offline + Memória Web';

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    await _ensureBundledAssetsLoaded();
    return _webCatalog
        .map((e) => SongMetadata.fromJson(e, e['slug'] as String))
        .toList();
  }

  Future<void> deleteLocalSong(String slug) async {
    _webCatalog.removeWhere((e) => e['slug'] == slug && e['is_asset'] != true);
    _webBundles.remove(slug);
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
    await _ensureBundledAssetsLoaded();
    if (_webBundles.containsKey(slug)) {
      return _webBundles[slug]!;
    }

    final assetEntry = _webCatalog.cast?>().firstWhere(
          (e) => e?['slug'] == slug && e?['is_asset'] == true,
          orElse: () => null,
        );

    if (assetEntry != null) {
      final lyricsRaw = await rootBundle.loadString('assets/songs/$slug/lyrics.json');
      final melodyRaw = await rootBundle.loadString('assets/songs/$slug/melody.json');
      final audioAsset = await _resolveAssetAudioPath(slug);
      final meta = SongMetadata.fromJson(assetEntry, slug);
      return SongBundleData(
        meta: meta,
        lyricsRaw: lyricsRaw,
        melodyRaw: melodyRaw,
        audioUri: audioAsset,
        isAsset: true,
      );
    }

    await downloadAndInstallSong(serverUrl, slug);
    return _webBundles[slug]!;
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

    final meta = SongMetadata.fromJson(metaMap, slug);
    _webBundles[slug] = SongBundleData(
      meta: meta,
      lyricsRaw: utf8.decode(lyricsResp.bodyBytes),
      melodyRaw: utf8.decode(melodyResp.bodyBytes),
      audioUri: '',
      audioBytes: Uint8List.fromList(audioResp.bodyBytes),
      isAsset: false,
    );

    _webCatalog.removeWhere((e) => e['slug'] == slug);
    _webCatalog.add({
      'slug': meta.slug,
      'title': meta.title,
      'requested_by': meta.requestedBy,
      'language': meta.language,
      'duration_sec': meta.durationSec,
      'is_asset': false,
    });
  }
}


