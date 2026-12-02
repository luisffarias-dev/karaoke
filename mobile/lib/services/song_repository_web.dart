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

  static final List<Map<String, dynamic>> _webCatalog = [
    {
      'slug': 'demo_track',
      'title': 'Demo Track (Offline)',
      'requested_by': 'Sistema',
      'language': 'pt',
      'duration_sec': 30.0,
      'is_asset': true,
    },
  ];

  static final Map<String, SongBundleData> _webBundles = {};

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

  Future<String> getActiveStoragePath() async => 'Memória do Navegador (Web)';

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    return _webCatalog
        .map((e) => SongMetadata.fromJson(e, e['slug'] as String))
        .toList();
  }

  Future<void> deleteLocalSong(String slug) async {
    if (slug == 'demo_track') return;
    _webCatalog.removeWhere((e) => e['slug'] == slug);
    _webBundles.remove(slug);
  }

  Future<SongBundleData> loadSongData(String slug, String serverUrl) async {
    if (_webBundles.containsKey(slug)) {
      return _webBundles[slug]!;
    }
    if (slug == 'demo_track') {
      final lyricsRaw = await rootBundle.loadString('assets/songs/demo_track/lyrics.json');
      final melodyRaw = await rootBundle.loadString('assets/songs/demo_track/melody.json');
      final meta = SongMetadata(
        slug: 'demo_track',
        title: 'Demo Track (Offline)',
        requestedBy: 'Sistema',
      );
      return SongBundleData(
        meta: meta,
        lyricsRaw: lyricsRaw,
        melodyRaw: melodyRaw,
        audioUri: 'assets/songs/demo_track/instrumental.ogg',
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
