import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'models.dart';

/// Tolerantly parse a JSON object from a model reply (strips code fences /
/// surrounding prose). Returns null if nothing parses.
Map<String, dynamic>? _looseJson(String? content) {
  if (content == null) return null;
  var text = content.trim().replaceAll(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
      .replaceAll(RegExp(r'```\s*$'), '').trim();
  try {
    final v = jsonDecode(text);
    if (v is Map) return Map<String, dynamic>.from(v);
  } catch (_) {}
  final m = RegExp(r'\{[\s\S]*\}').firstMatch(text);
  if (m != null) {
    try {
      final v = jsonDecode(m.group(0)!);
      if (v is Map) return Map<String, dynamic>.from(v);
    } catch (_) {}
  }
  return null;
}

/// Prefilled server address — the deployed Space. Only the app password is
/// needed on first run; override the URL in Settings to point elsewhere.
// The YT dashboard was merged into the book dashboard; the old space is gone.
const String kDefaultServerUrl = 'https://fgza-phils-library.hf.space';

/// Video-list orderings, mirroring the web dashboard's `LIBRARY_SORTS` in
/// `phils-library/app/library-search.js`. Keep the two lists in step.
///
/// [savedAt] stays the default because it is what the list has always done —
/// shipping a sort control must not silently reshuffle the library. Note it is
/// `updated_at`, bumped by ANY write (a chat reply, a scribe board), so it means
/// "last modified"; [opened] is the separate `last_opened_at`, written only when
/// a video is opened for reading.
enum VideoSort { savedAt, opened, added, extracted }

extension VideoSortLabel on VideoSort {
  String get label => switch (this) {
        VideoSort.savedAt => 'Last modified',
        VideoSort.opened => 'Last accessed',
        VideoSort.added => 'Date added',
        VideoSort.extracted => 'Last extracted',
      };

  /// The epoch-ms key this ordering sorts by. Null = the event never happened.
  int? keyOf(Video v) => switch (this) {
        VideoSort.savedAt => v.savedAt,
        VideoSort.opened => v.openedAt,
        VideoSort.added => v.addedAt,
        VideoSort.extracted => v.extractedAt,
      };
}

class AppState extends ChangeNotifier {
  final ApiClient api = ApiClient();

  bool loadedPrefs = false;
  String model = 'gemini-3.8-flash';
  double temperature = 0.4;

  // Global text scale for rendered markdown (pinch to zoom, persisted).
  double mdScale = 1.0;

  List<Video> videos = [];
  List<PromptTemplate> prompts = []; // builtins + custom, builtins first
  // The raw built-ins from /api/prompts/defaults, in DEFAULT_PROMPTS
  // order. Kept separate from [prompts] because the merge moves an
  // edited built-in to the end — results are ordered against THIS list.
  List<PromptTemplate> defaultPrompts = [];
  List<ModelInfo> models = [];
  List<Essay> essays = [];

  bool loadingVideos = false;
  String? videosError;

  // ---- Video list search + sort ----
  // The query is deliberately NOT persisted (same reasoning as the web app: a
  // forgotten filter surviving a restart looks exactly like a library that lost
  // rows). The sort IS persisted — it is visible in the control itself.
  String videoQuery = '';
  VideoSort videoSort = VideoSort.savedAt;
  bool loadingEssays = false;
  String? essaysError;

  // ---- Workspaces / Databases ----
  WorkspacesResponse? workspacesResponse;
  WorkspaceInfo? activeWorkspace;
  bool loadingWorkspaces = false;

  Future<void> loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    var savedUrl = p.getString('baseUrl');
    if (savedUrl == 'https://fgza-book-dashboard.hf.space') {
      savedUrl = kDefaultServerUrl;
      await p.setString('baseUrl', kDefaultServerUrl);
    }
    api.baseUrl = (savedUrl == null || savedUrl.isEmpty) ? kDefaultServerUrl : savedUrl;
    api.password = p.getString('password') ?? '';
    api.apiKey = p.getString('apiKey') ?? '';
    api.geminiApiKey = p.getString('geminiApiKey') ?? '';
    final savedModel = p.getString('model');
    if (savedModel != null && savedModel.isNotEmpty && savedModel != 'google/gemini-2.5-flash') {
      model = savedModel;
    } else {
      model = 'gemini-3.8-flash';
    }
    temperature = p.getDouble('temperature') ?? 0.4;
    mdScale = p.getDouble('mdScale') ?? 1.0;
    final savedSort = p.getString('videoSort');
    if (savedSort != null) {
      videoSort = VideoSort.values.firstWhere((s) => s.name == savedSort,
          orElse: () => VideoSort.savedAt);
    }
    loadedPrefs = true;
    notifyListeners();
  }

  Future<void> saveSettings({
    required String baseUrl,
    required String password,
    String? newApiKey,
    String? newGeminiApiKey,
    String? newModel,
    double? newTemperature,
  }) async {
    // Normalize: strip trailing slash.
    var url = baseUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    api.baseUrl = url;
    api.password = password.trim();
    if (newApiKey != null) api.apiKey = newApiKey.trim();
    if (newGeminiApiKey != null) api.geminiApiKey = newGeminiApiKey.trim();
    if (newModel != null) model = newModel;
    if (newTemperature != null) temperature = newTemperature;

    final p = await SharedPreferences.getInstance();
    await p.setString('baseUrl', api.baseUrl);
    await p.setString('password', api.password);
    await p.setString('apiKey', api.apiKey);
    await p.setString('geminiApiKey', api.geminiApiKey);
    await p.setString('model', model);
    await p.setDouble('temperature', temperature);
    notifyListeners();
  }

  /// Live-update the markdown text scale during a pinch (no disk write).
  /// Bump the global text size by [delta] (e.g. ±0.1) and persist.
  Future<void> bumpMdScale(double delta) async {
    mdScale = double.parse((mdScale + delta).clamp(0.6, 3.0).toStringAsFixed(2));
    notifyListeners();
    await saveMdScale();
  }

  void previewMdScale(double v) {
    mdScale = v;
    notifyListeners();
  }

  /// Persist the markdown text scale (called when the pinch ends).
  Future<void> saveMdScale() async {
    final p = await SharedPreferences.getInstance();
    await p.setDouble('mdScale', mdScale);
  }

  Future<void> setModel(String id) async {
    model = id;
    final p = await SharedPreferences.getInstance();
    await p.setString('model', id);
    notifyListeners();
  }

  // ---- Videos ----

  void setVideoQuery(String q) {
    videoQuery = q;
    notifyListeners();
  }

  Future<void> setVideoSort(VideoSort s) async {
    videoSort = s;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('videoSort', s.name);
  }

  /// The list the videos screen actually renders: [videos] filtered by
  /// [videoQuery] and ordered by [videoSort].
  ///
  /// Matching mirrors the web dashboard's `useLibrarySearch`: multi-token AND
  /// over title + author, case-folded AND accent-stripped. Accent folding is not
  /// optional here — the library is bilingual ES/EN and nobody types
  /// "Filosofía" with the accent into a search box, so a plain lowercase
  /// `contains` would silently miss half the Spanish shelf.
  List<Video> get visibleVideos {
    final tokens = _fold(videoQuery).split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
    final matched = tokens.isEmpty
        ? List<Video>.from(videos)
        : videos.where((v) {
            final hay = _fold([v.title, v.author].whereType<String>().join(' · '));
            return tokens.every(hay.contains);
          }).toList();

    matched.sort((a, b) {
      final av = videoSort.keyOf(a);
      final bv = videoSort.keyOf(b);
      // A video never opened / never extracted has no value at all. It sorts to
      // the BOTTOM rather than to 1970, so "last accessed" reads as "what I've
      // watched, newest first" and the untouched tail keeps a sane order of its
      // own instead of an arbitrary one.
      if (av == null && bv == null) return (b.savedAt ?? 0).compareTo(a.savedAt ?? 0);
      if (av == null) return 1;
      if (bv == null) return -1;
      return bv.compareTo(av);
    });
    return matched;
  }

  // Dart's core library has no Unicode normalisation (no NFD), so the web app's
  // "decompose then strip the combining marks" trick is not available here. An
  // explicit map of the Latin-1/Latin-Extended letters that actually occur in an
  // ES/EN library does the same job with no dependency.
  static const Map<String, String> _foldMap = {
    'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a', 'å': 'a',
    'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
    'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
    'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o',
    'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
    'ñ': 'n', 'ç': 'c', 'ý': 'y', 'ÿ': 'y',
  };
  static final _foldRe = RegExp('[${_foldMap.keys.join()}]');

  static String _fold(String s) => s
      .toLowerCase()
      .replaceAllMapped(_foldRe, (m) => _foldMap[m.group(0)] ?? m.group(0)!);

  /// Stamp "last accessed" when a video is opened. Fire-and-forget: it is a
  /// sort key, not data, so a failed touch must never block opening the video.
  /// The local row is patched optimistically so an "opened"-sorted list
  /// reorders at once instead of waiting for the next refresh.
  Future<void> touchVideo(String videoId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final i = videos.indexWhere((v) => v.videoId == videoId);
    if (i >= 0) {
      videos[i].openedAt = now;
      notifyListeners();
    }
    try {
      // Prefer the server's clock over the device's, so this row sorts against
      // rows stamped by the web dashboard on the same timeline.
      final serverMs = await api.touchVideo(videoId);
      if (serverMs != null && i >= 0) {
        videos[i].openedAt = serverMs;
        notifyListeners();
      }
    } catch (_) {
      // Older servers have no PATCH branch; the local stamp still stands.
    }
  }

  Future<void> refreshVideos() async {
    loadingVideos = true;
    videosError = null;
    notifyListeners();
    try {
      videos = await api.listVideos();
    } catch (e) {
      videosError = e.toString();
    }
    loadingVideos = false;
    notifyListeners();
  }

  Future<Video> addVideoFromUrl(String url) async {
    final v = await api.fetchTranscript(url);
    await api.saveVideo(v);
    await refreshVideos();
    return videos.firstWhere((x) => x.videoId == v.videoId, orElse: () => v);
  }

  Future<void> saveVideo(Video v) async {
    await api.saveVideo(v);
    notifyListeners();
  }

  Future<void> deleteVideo(String videoId) async {
    await api.deleteVideo(videoId);
    videos.removeWhere((v) => v.videoId == videoId);
    notifyListeners();
  }

  Future<void> ensureFullVideo(Video v) async {
    if (v.fullLoaded) return;
    try {
      final full = await api.getVideo(v.videoId);
      v.text = full.text;
      v.segments = full.segments;
      v.chat = full.chat;
      if (full.originalChapters != null) v.originalChapters = full.originalChapters;
      if (full.aiChapters != null) v.aiChapters = full.aiChapters;
      if (full.chapterSet != null) v.chapterSet = full.chapterSet;
      if (full.chapters.isNotEmpty && v.chapters.isEmpty) v.chapters = full.chapters;
      v.fullLoaded = true;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> switchVideoChapterSet(Video v, String targetSet) async {
    v.chapterSet = targetSet;
    v.chapters = v.activeChapterList(targetSet);
    await saveVideo(v);
    notifyListeners();
  }

  /// Generate a concise 1–2 sentence AI summary for each chapter, grounded
  /// only in that chapter's transcript. Mirrors the web dashboard. Returns how
  /// many chapters ended up with a summary.
  Future<int> summarizeChapters(Video v,
      {List<dynamic>? targetChapters,
      void Function(String status)? onProgress}) async {
    final list = targetChapters ?? v.chapters;
    if (list.isEmpty) return 0;
    final timed = v.segments.any((s) => (s as Map)['start'] != null);
    if (list.length > 1 && !timed) {
      throw ApiException(
          "This transcript has no timestamps, so text can't be mapped to chapters. Re-fetch it with timecodes.",
          400);
    }
    onProgress?.call('Summarizing chapters…');
    final merged =
        list.map((c) => Map<String, dynamic>.from(c as Map)).toList();
    final parts = <String>[];
    for (var i = 0; i < merged.length; i++) {
      final txt = v.chapterText(i, maxChars: 3500, chapterList: merged);
      parts.add(
          'Chapter $i — ${merged[i]['title']}\nTranscript: ${txt.isEmpty ? '(no transcript in range)' : txt}');
    }
    final prompt =
        "For each chapter below, write a concise 1-2 sentence summary grounded ONLY in that chapter's transcript. "
        'Return STRICT JSON only: {"summaries":[{"i":0,"summary":"..."}]}. No prose, no code fences.\n\n'
        '${parts.join('\n\n')}';
    final resp = await api.chat(
      model: model,
      messages: [{'role': 'user', 'content': prompt}],
      temperature: 0.3,
    );
    final obj = _looseJson(resp.content);
    for (final s in (obj?['summaries'] as List? ?? [])) {
      final i = (s is Map ? s['i'] : null);
      if (i is int && i >= 0 && i < merged.length) {
        final sum = s['summary']?.toString() ?? '';
        if (sum.isNotEmpty) merged[i]['summary'] = sum;
      }
    }
    final isOrigTarget = identical(list, v.originalChapters) ||
        (targetChapters == null &&
            v.originalChapters != null &&
            v.chapterSet == 'original');
    final isAiTarget = identical(list, v.aiChapters) ||
        (targetChapters == null &&
            v.aiChapters != null &&
            v.chapterSet == 'ai');
    if (isOrigTarget) {
      v.originalChapters = merged;
      if (v.chapterSet != 'ai') v.chapters = merged;
    } else if (isAiTarget) {
      v.aiChapters = merged;
      if (v.chapterSet != 'original') v.chapters = merged;
    } else {
      v.chapters = merged;
    }
    await saveVideo(v);
    // If summarizing AI chapters while Original Chapters exist without summaries, summarize them too.
    if (isAiTarget &&
        v.originalChapters != null &&
        v.originalChapters!.isNotEmpty &&
        v.originalChapters!
            .any((c) => c is! Map || (c['summary'] ?? '').toString().isEmpty)) {
      try {
        await summarizeChapters(v,
            targetChapters: v.originalChapters, onProgress: onProgress);
      } catch (_) {}
    }
    return merged.where((c) => (c['summary'] ?? '').toString().isNotEmpty).length;
  }

  bool playlistImportRunning = false;
  bool _playlistImportAborted = false;
  bool get isPlaylistImportAborted => _playlistImportAborted;

  void cancelPlaylistImport() {
    _playlistImportAborted = true;
    notifyListeners();
  }

  void resetPlaylistImportAbort() {
    _playlistImportAborted = false;
  }

  /// AI chapterize a single video from scratch (5-12 timestamped chapters with titles and summaries).
  /// Preserves any original chapters under `originalChapters` and stores generated ones under `aiChapters`.
  Future<List<Map<String, dynamic>>> aiChapterizeVideo(Video v) async {
    final timedText = v.timedTranscript;
    final langNote = (v.language != null && v.language != 'unknown')
        ? ' The transcript language is "${v.language}".'
        : '';
    final prompt =
        'Using ONLY the transcript in the reference material below, segment it into 5-12 logical chapters that follow the topic shifts. '
        'Each chapter\'s "start" MUST be the [seconds] integer taken from the line where that topic begins. '
        'Titles are 2-6 words. Also write a concise 1-2 sentence "summary" for each chapter, grounded ONLY in that chapter\'s slice of the transcript. '
        'Write ALL titles and summaries in the SAME language as the transcript — never translate.$langNote '
        'Order by start ascending; the first chapter starts at 0. '
        'Return STRICT JSON only: {"chapters":[{"start":0,"title":"...","summary":"..."}]}. No prose, no code fences.\n\n'
        'Reference transcript:\n$timedText';

    final resp = await api.chat(
      model: model,
      messages: [{'role': 'user', 'content': prompt}],
      temperature: 0.3,
    );
    final obj = _looseJson(resp.content);
    final rawChapters = (obj?['chapters'] as List? ?? []);
    final chs = <Map<String, dynamic>>[];
    final seen = <int>{};

    for (final c in rawChapters) {
      if (c is! Map) continue;
      final start = (c['start'] as num?)?.toInt() ?? 0;
      final title = (c['title'] ?? '').toString().trim();
      final summary = (c['summary'] ?? '').toString().trim();
      if (title.isNotEmpty && !seen.contains(start)) {
        seen.add(start);
        chs.add({
          'start': start < 0 ? 0 : start,
          'title': title,
          'summary': summary,
          'generated': true,
        });
      }
    }
    chs.sort((a, b) => (a['start'] as int).compareTo(b['start'] as int));
    if (chs.isNotEmpty && (chs[0]['start'] as int) != 0) {
      chs[0]['start'] = 0;
    }
    if (chs.isNotEmpty) {
      // Preserve existing original chapters if not yet saved separately
      if (v.originalChapters == null || v.originalChapters!.isEmpty) {
        final prevOrig = v.chapters.where((c) => c is! Map || c['generated'] != true).toList();
        if (prevOrig.isNotEmpty) {
          v.originalChapters = prevOrig;
        }
      }
      v.aiChapters = chs;
      v.chapters = chs;
      v.chapterSet = 'ai';
      await saveVideo(v);
      // Summarize original chapters if any lack summaries
      if (v.originalChapters != null &&
          v.originalChapters!.isNotEmpty &&
          v.originalChapters!
              .any((c) => c is! Map || (c['summary'] ?? '').toString().isEmpty)) {
        try {
          await summarizeChapters(v, targetChapters: v.originalChapters);
        } catch (_) {}
      }
    }
    return chs;
  }

  /// Batch processes a list of videos (chapters or full processing mode).
  Future<void> runPlaylistBatchProcessing(
    List<Video> todoList,
    PlaylistProcessMode mode, {
    required void Function(int current, int total, String title, String status)
        onProgress,
  }) async {
    if (todoList.isEmpty || mode == PlaylistProcessMode.none) return;
    if (defaultPrompts.isEmpty) {
      try {
        await refreshPrompts();
      } catch (_) {}
    }

    final builtins = mode == PlaylistProcessMode.full
        ? (defaultPrompts.isNotEmpty ? defaultPrompts : prompts)
        : <PromptTemplate>[];

    for (var i = 0; i < todoList.length; i++) {
      if (_playlistImportAborted) break;
      final item = todoList[i];
      final title = item.title ?? item.videoId;

      // 1. Chapterize
      onProgress(
        i + 1,
        todoList.length,
        title,
        'Chapterizing… (${i + 1}/${todoList.length})',
      );
      try {
        await aiChapterizeVideo(item);
      } catch (_) {}

      // 2. Full mode: execute standard prompts
      if (mode == PlaylistProcessMode.full && builtins.isNotEmpty) {
        for (var pIdx = 0; pIdx < builtins.length; pIdx++) {
          if (_playlistImportAborted) break;
          final prompt = builtins[pIdx];
          onProgress(
            i + 1,
            todoList.length,
            title,
            'Running "${prompt.name}" (${pIdx + 1}/${builtins.length})…',
          );
          try {
            final filled = prompt.fill(
              title: item.title ?? '',
              transcript: item.text,
            );
            final resp = await api.chat(
              model: model,
              messages: [{'role': 'user', 'content': filled}],
              temperature: 0.3,
            );
            await api.saveResult(
              content: resp.content,
              videoId: item.videoId,
              videoTitle: item.title,
              promptName: prompt.name,
              model: resp.model ?? model,
              cost: resp.cost,
            );
          } catch (_) {}
        }
      }
    }
  }

  // ---- Syntopical essays ----

  Future<void> refreshEssays() async {
    loadingEssays = true;
    essaysError = null;
    notifyListeners();
    try {
      essays = await api.listEssays();
    } catch (e) {
      essaysError = e.toString();
    }
    loadingEssays = false;
    notifyListeners();
  }

  // ---- Prompts ----

  Future<void> refreshPrompts() async {
    final defaults = await api.listDefaultPrompts();
    defaultPrompts = defaults;
    List<PromptTemplate> custom = [];
    try {
      custom = await api.listPrompts();
    } catch (_) {}
    // DB prompts override builtins with the same id (same merge as the web).
    final customIds = custom.map((p) => p.id).toSet();
    prompts = [
      ...defaults.where((d) => !customIds.contains(d.id)),
      ...custom,
    ];
    notifyListeners();
  }

  Future<void> savePrompt(PromptTemplate p) async {
    await api.savePrompt(p);
    await refreshPrompts();
  }

  Future<void> deletePrompt(String id) async {
    await api.deletePrompt(id);
    await refreshPrompts();
  }

  // ---- Models ----

  Future<void> refreshModels({bool forceRefresh = false}) async {
    try {
      models = await api.listModels(refresh: forceRefresh);
      notifyListeners();
    } catch (_) {}
  }

  // ---- Chat (same system prompt as the web dashboard) ----

  Future<ChatResponse> askVideo(Video v, List<ChatMessage> history) {
    final system = {
      'role': 'system',
      'content':
          "You are a helpful assistant answering questions about a specific YouTube video, using ONLY its transcript. If the answer isn't in the transcript, say so.\n\nVideo title: ${v.title}\n\nTRANSCRIPT:\n${v.text}",
    };
    return api.chat(
      model: model,
      messages: [
        system,
        ...history.map((m) => {'role': m.role, 'content': m.content}),
      ],
      temperature: temperature,
    );
  }

  Future<ChatResponse> runPrompt(Video v, PromptTemplate p) {
    final filled = p.fill(title: v.title ?? '', transcript: v.text);
    return api.chat(
      model: model,
      messages: [
        {'role': 'user', 'content': filled},
      ],
      temperature: temperature,
    );
  }

  // ---- Workspaces / Databases ----

  Future<void> refreshWorkspaces() async {
    if (!api.configured) return;
    loadingWorkspaces = true;
    notifyListeners();
    try {
      final resp = await api.listWorkspaces();
      workspacesResponse = resp;
      activeWorkspace = resp.active ??
          resp.workspaces.cast<WorkspaceInfo?>().firstWhere(
                (w) => w?.active == true,
                orElse: () => resp.workspaces.isNotEmpty ? resp.workspaces.first : null,
              );
    } catch (_) {}
    loadingWorkspaces = false;
    notifyListeners();
  }

  Future<void> switchWorkspace(WorkspaceInfo w) async {
    await api.switchWorkspace(w.name, owner: w.owner);
    await refreshWorkspaces();
    await refreshVideos();
    refreshPrompts();
    refreshEssays();
  }

  Future<void> switchWorkspaceByTarget({
    required String library,
    String? owner,
  }) async {
    final isCanon = (owner == null || owner.isEmpty) && library == 'canon';
    await api.switchWorkspace(
      isCanon ? '' : library,
      owner: (owner != null && owner.isNotEmpty) ? owner : null,
    );
    await refreshWorkspaces();
    await refreshVideos();
    refreshPrompts();
    refreshEssays();
  }
}
