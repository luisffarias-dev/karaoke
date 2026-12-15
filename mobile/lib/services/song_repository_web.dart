
import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import '../models/song_models.dart';

class SongRepository {
  static const String defaultServerUrl =
      'https://hawks011-karaoke.hf.space';

  final Map<String, dynamic> _memConfig = {};

  String normalizeStoragePath(String path) {
    return path.trim();
  }

  Future<Map<String, dynamic>> loadAppConfig() async =>
      Map<String, dynamic>.from(_memConfig);

  Future<void> saveAppConfig({
    String? userName,
    String? serverUrl,
    String? sdPath,
    double? musicVolume,
    double? vocalGain,
    double? latencyOffsetMs,
    double? lobbyVolume,
  }) async {
    if (userName != null) _memConfig['user_name'] = userName;
    if (serverUrl != null) _memConfig['server_url'] = serverUrl;
    if (sdPath != null) _memConfig['sd_path'] = sdPath;
    if (musicVolume != null) _memConfig['music_volume'] = musicVolume;
    if (vocalGain != null) _memConfig['vocal_gain'] = vocalGain;
    if (latencyOffsetMs != null) {
      _memConfig['latency_ms'] = latencyOffsetMs;
    }
    if (lobbyVolume != null) _memConfig['lobby_volume'] = lobbyVolume;
  }

  Future<String> getActiveStoragePath() async =>
      'Navegador (Memória)';

  Future<List<SongMetadata>> listLocalSongsMeta() async {
    final List<SongMetadata> result = [];

    try {
      final rawCatalog =
          await rootBundle.loadString('assets/songs/catalog.json');

      final list = jsonDecode(rawCatalog) as List<dynamic>;

      for (final item in list) {
        final slug = item.toString();

        Map<String, dynamic> metaMap = {
          'slug': slug,
          'title': slug,
          'requested_by': 'Sistema',
        };

        try {
          metaMap = jsonDecode(
            await rootBundle.loadString(
              'assets/songs/$slug/meta.json',
            ),
          ) as Map<String, dynamic>;
        } catch (_) {}

        result.add(SongMetadata.fromJson(metaMap, slug));
      }
    } catch (_) {}

    return result;
  }

  Future<void> deleteLocalSong(String slug) async {}

  Future<SongBundleData> loadSongData(
    String slug,
    String serverUrl,
  ) async {
    final lyricsRaw = await rootBundle.loadString(
      'assets/songs/$slug/lyrics.json',
    );

    final melodyRaw = await rootBundle.loadString(
      'assets/songs/$slug/melody.json',
    );

    Map<String, dynamic> metaMap = {};

    try {
      metaMap = jsonDecode(
        await rootBundle.loadString(
          'assets/songs/$slug/meta.json',
        ),
      ) as Map<String, dynamic>;
    } catch (_) {}

    return SongBundleData(
      meta: SongMetadata.fromJson(metaMap, slug),
      lyricsRaw: lyricsRaw,
      melodyRaw: melodyRaw,
      audioUri: 'assets/songs/$slug/instrumental.ogg',
      isAsset: true,
    );
  }

  Future<List<RemoteSongInfo>> fetchRemoteCatalog(
    String serverUrl,
  ) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

    final resp = await http.get(
      Uri.parse('$base/api/songs'),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;

    final list = (data['songs'] as List<dynamic>?) ?? [];

    return list.map((item) {
      final m = item as Map<String, dynamic>;

      return RemoteSongInfo(
        slug: m['slug'] as String,
        title: (m['title'] as String?) ?? m['slug'] as String,
        requestedBy: (m['requested_by'] as String?) ?? 'Sistema',
        language: (m['language'] as String?) ?? '',
        durationSec: ((m['duration_sec'] ?? 0) as num).toDouble(),
        sizeMb: ((m['size_mb'] ?? 0) as num).toDouble(),
        source: (m['source'] as String?) ?? 'temp',
        hasCover: (m['has_cover'] as bool?) ?? false,
      );
    }).toList();
  }

  Future<void> downloadAndInstallSong(
    String serverUrl,
    String slug,
  ) async {}
}
