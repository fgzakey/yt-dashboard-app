import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Client for the Phil's Library backend (the Hugging Face Space).
///
/// Auth: the dashboard's middleware accepts a `book_auth=<password>` cookie, so
/// after validating the password once via POST /api/login we simply attach
/// that cookie header to every request — no cookie jar needed.
class ApiClient {
  String baseUrl; // e.g. https://<user>-<space>.hf.space  (no trailing slash)
  String password;

  /// Optional OpenRouter key.
  String apiKey;

  /// Optional Google Gemini API key.
  String geminiApiKey;

  ApiClient({
    this.baseUrl = '',
    this.password = '',
    this.apiKey = '',
    this.geminiApiKey = '',
  });

  // The server URL ships prefilled, so "configured" means the password has
  // been entered too — first run lands on Settings asking only for it.
  bool get configured => baseUrl.isNotEmpty && password.isNotEmpty;

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: query);

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (password.isNotEmpty) 'Cookie': 'book_auth=$password',
      };

  Never _fail(http.Response res) {
    String msg = 'HTTP ${res.statusCode}';
    try {
      final j = jsonDecode(res.body);
      if (j is Map && j['error'] != null) msg = j['error'].toString();
    } catch (_) {}
    throw ApiException(msg, res.statusCode);
  }

  Map<String, dynamic> _json(http.Response res) {
    if (res.statusCode < 200 || res.statusCode >= 300) _fail(res);
    return Map<String, dynamic>.from(jsonDecode(res.body));
  }

  /// Validates the password. Throws on failure.
  Future<void> login() async {
    final res = await http.post(
      _uri('/api/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'password': password}),
    );
    if (res.statusCode != 200) _fail(res);
  }

  // ---- Transcript ----

  Future<Video> fetchTranscript(String url, {String? lang, String method = 'auto'}) async {
    final res = await http
        .get(_uri('/api/transcript', {
          'url': url,
          if (lang != null && lang.isNotEmpty) 'lang': lang,
          'method': method,
        }), headers: _headers)
        .timeout(const Duration(seconds: 150));
    final j = _json(res);
    if (j['error'] != null) throw ApiException(j['error'].toString(), res.statusCode);
    return Video.fromJson(j);
  }

  // ---- Playlist ----

  Future<PlaylistInfo> expandPlaylist(String url, {int limit = 0}) async {
    final res = await http.get(
      _uri('/api/playlist', {
        'url': url,
        if (limit > 0) 'limit': '$limit',
      }),
      headers: _headers,
    );
    final j = _json(res);
    if (j['error'] != null) {
      throw ApiException(j['error'].toString(), res.statusCode);
    }
    return PlaylistInfo.fromJson(j);
  }

  Stream<Map<String, dynamic>> streamPlaylistImport(
    String url, {
    String? lang,
    String method = 'auto',
    bool replace = false,
    bool allowTruncated = false,
    int limit = 0,
  }) async* {
    final client = http.Client();
    try {
      final request = http.Request(
        'GET',
        _uri('/api/playlist', {
          'url': url,
          'stream': '1',
          if (lang != null && lang.isNotEmpty) 'lang': lang,
          'method': method,
          if (replace) 'replace': '1',
          if (allowTruncated) 'allowTruncated': '1',
          if (limit > 0) 'limit': '$limit',
        }),
      );
      request.headers.addAll(_headers);
      final streamedRes = await client.send(request);
      if (streamedRes.statusCode != 200) {
        final body = await streamedRes.stream.bytesToString();
        throw ApiException(
            'Playlist import failed ($body)', streamedRes.statusCode);
      }

      var buffer = '';
      await for (final chunk in streamedRes.stream.transform(utf8.decoder)) {
        buffer += chunk;
        final lines = buffer.split('\n');
        buffer = lines.removeLast(); // Keep incomplete line

        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.startsWith('data:')) {
            final data = trimmed.substring(5).trim();
            if (data.isNotEmpty) {
              try {
                final decoded = jsonDecode(data);
                if (decoded is Map<String, dynamic>) {
                  yield decoded;
                }
              } catch (_) {}
            }
          }
        }
      }
    } finally {
      client.close();
    }
  }

  // ---- Videos ----

  Future<List<Video>> listVideos() async {
    final res = await http.get(_uri('/api/db/videos'), headers: _headers);
    final j = _json(res);
    return ((j['videos'] as List?) ?? [])
        .map((v) => Video.fromJson(Map<String, dynamic>.from(v)))
        .toList();
  }

  Future<Video> getVideo(String videoId) async {
    final res = await http.get(_uri('/api/db/videos', {'id': videoId}),
        headers: _headers);
    final j = _json(res);
    final v = j['video'];
    if (v == null) throw ApiException('Video not found.', 404);
    return Video.fromJson(Map<String, dynamic>.from(v));
  }

  Future<void> saveVideo(Video v) async {
    final res = await http.post(_uri('/api/db/videos'),
        headers: _headers, body: jsonEncode(v.toJson()));
    _json(res);
  }

  Future<void> deleteVideo(String videoId) async {
    final res = await http.delete(_uri('/api/db/videos', {'id': videoId}),
        headers: _headers);
    _json(res);
  }

  /// Stamps `last_opened_at` and nothing else. Deliberately NOT a saveVideo:
  /// an upsert would also bump `updated_at`, so merely opening a video would
  /// reorder every "last modified" list in the web dashboard and both siblings.
  /// Returns the new timestamp (epoch ms), or null if the server didn't say.
  Future<int?> touchVideo(String videoId) async {
    final res = await http.patch(_uri('/api/db/videos', {'touch': videoId}),
        headers: _headers);
    final j = _json(res);
    return (j['openedAt'] as num?)?.toInt();
  }

  // ---- Prompts ----

  Future<List<PromptTemplate>> listPrompts() async {
    final res = await http.get(_uri('/api/db/prompts'), headers: _headers);
    final j = _json(res);
    return ((j['prompts'] as List?) ?? [])
        .map((p) => PromptTemplate.fromJson(Map<String, dynamic>.from(p)))
        .toList();
  }

  /// Built-in default prompts (requires the /api/prompts/defaults route on the
  /// dashboard). Returns [] if the route doesn't exist yet.
  Future<List<PromptTemplate>> listDefaultPrompts() async {
    try {
      final res = await http.get(_uri('/api/prompts/defaults'), headers: _headers);
      if (res.statusCode != 200) return [];
      final j = _json(res);
      return ((j['prompts'] as List?) ?? [])
          .map((p) => PromptTemplate.fromJson(Map<String, dynamic>.from(p)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePrompt(PromptTemplate p) async {
    final res = await http.post(_uri('/api/db/prompts'),
        headers: _headers, body: jsonEncode(p.toJson()));
    _json(res);
  }

  Future<void> deletePrompt(String id) async {
    final res = await http.delete(_uri('/api/db/prompts', {'id': id}),
        headers: _headers);
    _json(res);
  }

  // ---- Results (video results live in the merged dashboard's `results` table,
  // served by /api/db/video-results; /api/db/results is the BOOK table) ----

  Future<List<SavedResult>> listResults({String query = '', String? videoId}) async {
    final res = await http.get(
        _uri('/api/db/video-results', {
          // Dart 3.10 null-aware map element: the `?` goes on the VALUE, so
          // the entry is dropped when videoId is null.
          'videoId': ?videoId,
          if (query.isNotEmpty) 'q': query,
        }),
        headers: _headers);
    final j = _json(res);
    return ((j['results'] as List?) ?? [])
        .map((r) => SavedResult.fromJson(Map<String, dynamic>.from(r)))
        .toList();
  }

  Future<void> saveResult({
    required String content,
    String? videoId,
    String? videoTitle,
    String? promptName,
    String? model,
    String? cost,
  }) async {
    final res = await http.post(_uri('/api/db/video-results'),
        headers: _headers,
        body: jsonEncode({
          'content': content,
          'videoId': videoId,
          'videoTitle': videoTitle,
          'promptName': promptName,
          'model': model,
          'cost': cost,
        }));
    _json(res);
  }

  Future<SavedResult> getVideoResult(dynamic id) async {
    final res = await http.get(_uri('/api/db/video-results', {'id': '$id'}),
        headers: _headers);
    final j = _json(res);
    final r = j['result'];
    if (r == null) throw ApiException('Video result not found.', 404);
    return SavedResult.fromJson(Map<String, dynamic>.from(r));
  }

  /// Downloads/decodes the full audio bytes (.mp3) for a given video result row.
  Future<Uint8List?> fetchVideoResultAudioBytes(dynamic id) async {
    final r = await getVideoResult(id);
    final audioStr = r.audio;
    if (audioStr == null || audioStr.isEmpty) return null;
    if (audioStr.startsWith('data:')) {
      final comma = audioStr.indexOf(',');
      if (comma != -1) {
        return base64Decode(audioStr.substring(comma + 1));
      }
    }
    return base64Decode(audioStr);
  }

  Future<void> deleteVideoResult(dynamic id) async {
    final res = await http.delete(
        _uri('/api/db/video-results', {'id': '$id'}),
        headers: _headers);
    _json(res);
  }

  Future<void> deleteVideoResults(String videoId, {bool includeGraph = true}) async {
    final res = await http.delete(
        _uri('/api/db/video-results', {
          'videoId': videoId,
          if (includeGraph) 'includeGraph': '1',
        }),
        headers: _headers);
    _json(res);
  }

  // ---- Models & chat ----

  Future<List<ModelInfo>> listModels({bool refresh = false}) async {
    final res = await http.get(
        _uri('/api/models', {if (refresh) 'refresh': '1'}),
        headers: _headers);
    final j = _json(res);
    return ((j['models'] as List?) ?? [])
        .map((m) => ModelInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  // ---- Syntopical essays ----

  Future<List<Essay>> listEssays() async {
    final res = await http.get(_uri('/api/essays'), headers: _headers);
    final j = _json(res);
    return ((j['essays'] as List?) ?? [])
        .map((e) => Essay.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<ChatResponse> chat({
    required String model,
    required List<Map<String, String>> messages,
    double temperature = 0.4,
  }) async {
    final res = await http
        .post(_uri('/api/chat'),
            headers: _headers,
            body: jsonEncode({
              'model': model,
              'messages': messages,
              'temperature': temperature,
              if (apiKey.isNotEmpty) 'apiKey': apiKey,
              if (geminiApiKey.isNotEmpty) 'geminiApiKey': geminiApiKey,
            }))
        .timeout(const Duration(minutes: 5));
    final j = _json(res);
    return ChatResponse(
      content: j['content'] as String? ?? '',
      model: j['model'] as String?,
      usage: j['usage'] == null ? null : Map<String, dynamic>.from(j['usage']),
    );
  }

  // ---- Workspaces / Databases ----

  Future<WorkspacesResponse> listWorkspaces() async {
    final res = await http.get(_uri('/api/db/workspaces'), headers: _headers);
    return WorkspacesResponse.fromJson(_json(res));
  }

  Future<void> switchWorkspace(String name, {String? owner}) async {
    final res = await http.post(_uri('/api/db/workspaces'),
        headers: _headers,
        body: jsonEncode({
          'action': 'switch',
          'name': name,
          'owner': ?owner,
        }));
    _json(res);
  }

  // ---- Mnemonic scenes ----

  Future<List<MnemonicSource>> listMnemonicSources() async {
    final res = await http.get(_uri('/api/mnemonic', {'sources': '1'}),
        headers: _headers);
    final j = _json(res);
    return ((j['sources'] as List?) ?? [])
        .map((s) => MnemonicSource.fromJson(Map<String, dynamic>.from(s)))
        .toList();
  }

  Future<List<MnemonicScene>> listMnemonicScenes(
      String sourceKind, String sourceId) async {
    final res = await http.get(
        _uri('/api/mnemonic', {'sourceKind': sourceKind, 'sourceId': sourceId}),
        headers: _headers);
    final j = _json(res);
    return ((j['images'] as List?) ?? [])
        .map((m) => MnemonicScene.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<MnemonicScene> getMnemonicScene(dynamic id) async {
    final res = await http
        .get(_uri('/api/mnemonic', {'id': '$id'}), headers: _headers)
        .timeout(const Duration(minutes: 3));
    final j = _json(res);
    final row = j['image'];
    if (row == null) throw ApiException('Scene not found.', 404);
    return MnemonicScene.fromJson(Map<String, dynamic>.from(row));
  }

  // ---- Discover Videos ----

  Future<DiscoverStatsResponse> getDiscoverStats() async {
    final res = await http
        .get(_uri('/api/discover'), headers: _headers)
        .timeout(const Duration(seconds: 60));
    return DiscoverStatsResponse.fromJson(_json(res));
  }

  Future<DiscoverRunResponse> runDiscover({
    required List<String> themes,
    int minMinutes = 20,
    int perTheme = 5,
    int maxPerBook = 2,
    bool includeRss = true,
    DiscoverOverrides? overrides,
  }) async {
    final res = await http
        .post(
          _uri('/api/discover'),
          headers: _headers,
          body: jsonEncode({
            'themes': themes,
            'minMinutes': minMinutes,
            'perTheme': perTheme,
            'maxPerBook': maxPerBook,
            'includeRss': includeRss,
            'overrides': (overrides ?? const DiscoverOverrides()).toJson(),
            if (apiKey.isNotEmpty) 'apiKey': apiKey,
          }),
        )
        .timeout(const Duration(seconds: 150));
    return DiscoverRunResponse.fromJson(_json(res));
  }

  // ---- Search All (cross-library catalog) ----

  Future<CatalogResponse> getWorkspacesCatalog() async {
    final res = await http
        .get(_uri('/api/db/workspaces/catalog'), headers: _headers)
        .timeout(const Duration(seconds: 60));
    return CatalogResponse.fromJson(_json(res));
  }

  Future<CatalogResponse> refreshWorkspacesCatalog() async {
    final res = await http
        .post(
          _uri('/api/db/workspaces/catalog'),
          headers: _headers,
          body: jsonEncode({'action': 'refresh'}),
        )
        .timeout(const Duration(minutes: 3));
    return CatalogResponse.fromJson(_json(res));
  }

  Future<String> createVideoShareToken(
    String videoId, {
    String? library,
    String? owner,
  }) async {
    final res = await http.post(
      _uri('/api/share/video'),
      headers: _headers,
      body: jsonEncode({
        'videoId': videoId,
        'enable': true,
        'library': ?library,
        if (owner != null && owner.isNotEmpty) 'owner': owner,
      }),
    );
    final j = _json(res);
    final token = j['token']?.toString();
    if (token == null || token.isEmpty) {
      throw ApiException('Could not create share link.', res.statusCode);
    }
    return token;
  }
}

class ApiException implements Exception {
  final String message;
  final int status;
  ApiException(this.message, this.status);
  @override
  String toString() => message;
}
