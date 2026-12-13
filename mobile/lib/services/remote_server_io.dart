import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import '../models/song_models.dart';

class RemoteServer {
  RemoteServer({
    required this.catalog,
    required this.status,
    required this.queue,
    required this.submit,
  });
  final List<SongMetadata> Function() catalog;
  final Map<String, dynamic> Function() status;
  final List<Map<String, dynamic>> Function() queue;
  final Map<String, dynamic> Function(String, String, bool) submit;
  HttpServer? _server;
  bool _closed = false;

  Future<void> start() async {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 8080);
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen(_handle);
  }

  Future<void> close() async {
    _closed = true;
    await _server?.close(force: true);
  }

  Map<String, dynamic> _song(SongMetadata s) => {
    'slug': s.slug,
    'title': s.title,
    'genre': s.genre,
    'requested_by': s.requestedBy,
    'language': s.language,
    'duration_sec': s.durationSec,
    'cover_url': s.coverPath == null
        ? null
        : '/api/cover/${Uri.encodeComponent(s.slug)}',
  };

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    void json(Object value, [int code = 200]) {
      res.statusCode = code;
      res.headers.contentType = ContentType.json;
      res.headers.set('Cache-Control', 'no-store');
      res.write(jsonEncode(value));
    }

    try {
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/api/catalog') {
        json({'songs': catalog().map(_song).toList()});
      } else if (req.method == 'GET' && path == '/api/status') {
        json(status());
      } else if (req.method == 'GET' && path == '/api/queue') {
        json({'queue': queue()});
      } else if (req.method == 'POST' &&
          (path == '/api/play' || path == '/api/queue')) {
        final origin = req.headers.value('origin');
        final host = req.headers.value('host');
        if (origin != null && origin != 'http://$host') {
          json({'message': 'Origem não autorizada.'}, 403);
          return;
        }
        if (req.headers.contentType?.mimeType != 'application/json') {
          json({'message': 'JSON obrigatório.'}, 415);
          return;
        }
        final bytes = <int>[];
        await for (final chunk in req.timeout(const Duration(seconds: 5))) {
          if (bytes.length + chunk.length > 4096) {
            json({'message': 'Solicitação muito grande.'}, 413);
            return;
          }
          bytes.addAll(chunk);
        }
        final data = jsonDecode(utf8.decode(bytes));
        if (data is! Map ||
            data['slug'] is! String ||
            data['singer_name'] is! String) {
          json({'message': 'Dados inválidos.'}, 400);
          return;
        }
        final singer = (data['singer_name'] as String).trim();
        if (singer.isEmpty || singer.length > 60) {
          json({'message': 'Informe um nome válido.'}, 400);
          return;
        }
        final result = submit(
          data['slug'] as String,
          singer,
          path == '/api/play',
        );
        json(result, result['success'] == true ? 200 : 409);
      } else if (req.method == 'GET' &&
          req.uri.pathSegments.length == 3 &&
          req.uri.pathSegments[0] == 'api' &&
          req.uri.pathSegments[1] == 'cover') {
        final slug = req.uri.pathSegments[2];
        final matches = catalog().where((s) => s.slug == slug);
        final cover = matches.isEmpty ? null : matches.first.coverPath;
        if (cover == null || !await File(cover).exists()) {
          json({'message': 'Capa indisponível.'}, 404);
          return;
        }
        res.headers.contentType = ContentType('image', 'jpeg');
        res.headers.set('Cache-Control', 'private, max-age=300');
        await res.addStream(File(cover).openRead());
      } else if (req.method == 'GET' && !path.startsWith('/api/')) {
        final segments = req.uri.pathSegments;
        if (segments.any(
          (s) => s == '..' || s.contains('\\') || s.contains('/'),
        )) {
          json({'message': 'Caminho inválido.'}, 400);
          return;
        }
        final asset = path == '/' ? 'index.html' : segments.join('/');
        final types = {
          'html': 'text/html',
          'js': 'application/javascript',
          'css': 'text/css',
          'png': 'image/png',
          'webp': 'image/webp',
          'svg': 'image/svg+xml',
          'ico': 'image/x-icon',
        };
        final type = types[asset.split('.').last];
        if (type == null) {
          json({'message': 'Não encontrado.'}, 404);
          return;
        }
        ByteData data;
        try {
          data = await rootBundle.load('assets/remote/$asset');
        } catch (_) {
          json({'message': 'Arquivo não encontrado.'}, 404);
          return;
        }
        res.headers.set('Content-Type', type);
        res.add(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      } else {
        json({'message': 'Não encontrado.'}, 404);
      }
    } on FormatException {
      json({'message': 'JSON inválido.'}, 400);
    } catch (e) {
      try {
        json({'message': 'Falha na solicitação.'}, 500);
      } catch (_) {}
    } finally {
      await res.close();
    }
  }
}
