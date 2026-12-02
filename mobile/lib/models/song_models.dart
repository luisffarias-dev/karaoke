class WordTimestamp {
  final String word;
  final double start;
  final double end;

  WordTimestamp({required this.word, required this.start, required this.end});

  factory WordTimestamp.fromJson(Map<String, dynamic> json) {
    return WordTimestamp(
      word: json['word'] as String,
      start: (json['start'] as num).toDouble(),
      end: (json['end'] as num).toDouble(),
    );
  }
}

class LyricLine {
  final double start;
  final double end;
  final String text;
  final List<WordTimestamp> words;

  LyricLine({
    required this.start,
    required this.end,
    required this.text,
    required this.words,
  });

  factory LyricLine.fromJson(Map<String, dynamic> json) {
    return LyricLine(
      start: (json['start'] as num).toDouble(),
      end: (json['end'] as num).toDouble(),
      text: json['text'] as String,
      words: (json['words'] as List<dynamic>? ?? [])
          .map((w) => WordTimestamp.fromJson(w as Map<String, dynamic>))
          .toList(),
    );
  }
}

class MelodyNote {
  final double time;
  final double duration;
  final int midi;
  final String note;

  MelodyNote({
    required this.time,
    required this.duration,
    required this.midi,
    required this.note,
  });

  factory MelodyNote.fromJson(Map<String, dynamic> json) {
    return MelodyNote(
      time: (json['time'] as num).toDouble(),
      duration: (json['duration'] as num).toDouble(),
      midi: (json['midi'] as num).toInt(),
      note: json['note'] as String,
    );
  }
}

class SongMetadata {
  final String slug;
  final String title;
  final String requestedBy;
  final String language;
  final double durationSec;

  SongMetadata({
    required this.slug,
    required this.title,
    required this.requestedBy,
    this.language = '',
    this.durationSec = 0.0,
  });

  factory SongMetadata.fromJson(Map<String, dynamic> json, String fallbackSlug) {
    return SongMetadata(
      slug: (json['slug'] as String?) ?? fallbackSlug,
      title: (json['title'] as String?) ?? fallbackSlug.replaceAll('_', ' '),
      requestedBy: (json['requested_by'] as String?) ?? 'Geral',
      language: (json['language'] as String?) ?? '',
      durationSec: ((json['duration_sec'] ?? 0) as num).toDouble(),
    );
  }
}

class RemoteSongInfo {
  final String slug;
  final String title;
  final String requestedBy;
  final String language;
  final double durationSec;
  final double sizeMb;

  RemoteSongInfo({
    required this.slug,
    required this.title,
    required this.requestedBy,
    required this.language,
    this.durationSec = 0.0,
    this.sizeMb = 0.0,
  });
}

class YouTubeJobStatus {
  final String jobId;
  final String status;
  final int progress;
  final String message;
  final String? slug;
  final String? title;
  final String? requestedBy;
  final String? error;

  YouTubeJobStatus({
    required this.jobId,
    required this.status,
    required this.progress,
    required this.message,
    this.slug,
    this.title,
    this.requestedBy,
    this.error,
  });

  factory YouTubeJobStatus.fromJson(Map<String, dynamic> json) {
    return YouTubeJobStatus(
      jobId: json['job_id'] as String,
      status: json['status'] as String,
      progress: (json['progress'] ?? 0) as int,
      message: (json['message'] ?? '') as String,
      slug: json['slug'] as String?,
      title: json['title'] as String?,
      requestedBy: json['requested_by'] as String?,
      error: json['error'] as String?,
    );
  }
}

class SongBundleData {
  final SongMetadata meta;
  final String lyricsRaw;
  final String melodyRaw;
  final String audioUri;
  final List<int>? audioBytes;
  final bool isAsset;

  SongBundleData({
    required this.meta,
    required this.lyricsRaw,
    required this.melodyRaw,
    required this.audioUri,
    this.audioBytes,
    required this.isAsset,
  });
}
