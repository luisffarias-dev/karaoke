class SongMetadata {
  final String slug;
  final String title;
  final String requestedBy;
  final String genre;
  final String language;
  final double durationSec;
  final String? coverPath;

  SongMetadata({
    required this.slug,
    required this.title,
    required this.requestedBy,
    this.genre = 'Outros',
    this.language = '',
    this.durationSec = 0,
    this.coverPath,
  });

  factory SongMetadata.fromJson(Map<String, dynamic> json, String fallbackSlug, {String? coverPath}) {
    return SongMetadata(
      slug: (json['slug'] as String?) ?? fallbackSlug,
      title: (json['title'] as String?) ?? fallbackSlug,
      requestedBy: (json['requested_by'] as String?) ?? 'Sistema',
      genre: (json['genre'] as String?)?.trim().isNotEmpty == true
          ? (json['genre'] as String).trim()
          : 'Outros',
      language: (json['language'] as String?) ?? '',
      durationSec: ((json['duration_sec'] ?? 0) as num).toDouble(),
      coverPath: coverPath,
    );
  }
}

class LyricWord {
  final String word;
  final double start;
  final double end;

  LyricWord({
    required this.word,
    required this.start,
    required this.end,
  });

  factory LyricWord.fromJson(Map<String, dynamic> json) {
    return LyricWord(
      word: (json['word'] as String?) ?? '',
      start: ((json['start'] ?? 0) as num).toDouble(),
      end: ((json['end'] ?? 0) as num).toDouble(),
    );
  }
}

class LyricLine {
  final double start;
  final double end;
  final String text;
  final List<LyricWord> words;

  LyricLine({
    required this.start,
    required this.end,
    required this.text,
    required this.words,
  });

  factory LyricLine.fromJson(Map<String, dynamic> json) {
    final rawWords = (json['words'] as List<dynamic>?) ?? [];
    return LyricLine(
      start: ((json['start'] ?? 0) as num).toDouble(),
      end: ((json['end'] ?? 0) as num).toDouble(),
      text: (json['text'] as String?) ?? '',
      words: rawWords
          .map((w) => LyricWord.fromJson(w as Map<String, dynamic>))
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
      time: ((json['time'] ?? 0) as num).toDouble(),
      duration: ((json['duration'] ?? 0) as num).toDouble(),
      midi: ((json['midi'] ?? 0) as num).toInt(),
      note: (json['note'] as String?) ?? '',
    );
  }
}

class SongBundleData {
  final SongMetadata meta;
  final String lyricsRaw;
  final String melodyRaw;
  final String audioUri;
  final bool isAsset;
  final List<int>? audioBytes;

  SongBundleData({
    required this.meta,
    required this.lyricsRaw,
    required this.melodyRaw,
    required this.audioUri,
    required this.isAsset,
    this.audioBytes,
  });
}

class RemoteSongInfo {
  final String slug;
  final String title;
  final String requestedBy;
  final String genre;
  final String language;
  final double durationSec;
  final double sizeMb;
  final String source;
  final bool hasCover;

  RemoteSongInfo({
    required this.slug,
    required this.title,
    required this.requestedBy,
    this.genre = 'Outros',
    required this.language,
    required this.durationSec,
    required this.sizeMb,
    this.source = 'temp',
    this.hasCover = false,
  });
}

class YouTubeJobStatus {
  final String jobId;
  final String status;
  final int progress;
  final String message;
  final String? slug;
  final String? title;
  final String? error;

  YouTubeJobStatus({
    required this.jobId,
    required this.status,
    required this.progress,
    required this.message,
    this.slug,
    this.title,
    this.error,
  });

  factory YouTubeJobStatus.fromJson(Map<String, dynamic> json) {
    return YouTubeJobStatus(
      jobId: (json['job_id'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'queued',
      progress: ((json['progress'] ?? 0) as num).toInt(),
      message: (json['message'] as String?) ?? '',
      slug: json['slug'] as String?,
      title: json['title'] as String?,
      error: json['error'] as String?,
    );
  }
}
