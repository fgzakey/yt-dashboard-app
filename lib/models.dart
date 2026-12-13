// Data models mirroring the dashboard's API shapes.

class Video {
  final String videoId;
  String? title;
  String? author;
  String? language;
  String? url;
  int wordCount;
  String text;
  List<dynamic> segments;
  List<ChatMessage> chat;
  List<dynamic> chapters;
  List<dynamic>? originalChapters;
  List<dynamic>? aiChapters;
  String? chapterSet; // "ai" | "original"
  bool fullLoaded;
  int? savedAt; // epoch ms — `updated_at`, i.e. LAST MODIFIED, not last opened
  // Library sort keys, all epoch ms and all nullable: null means the event never
  // happened (never opened, never extracted), which is different from "long ago"
  // and is what puts a row in the tail of a sorted list rather than at 1970.
  int? addedAt; // `created_at`
  int? openedAt; // `last_opened_at`, written only by touchVideo
  int? extractedAt; // MAX(results.created_at) for this video

  Video({
    required this.videoId,
    this.title,
    this.author,
    this.language,
    this.url,
    this.wordCount = 0,
    this.text = '',
    List<dynamic>? segments,
    List<ChatMessage>? chat,
    List<dynamic>? chapters,
    this.originalChapters,
    this.aiChapters,
    this.chapterSet,
    this.fullLoaded = false,
    this.savedAt,
    this.addedAt,
    this.openedAt,
    this.extractedAt,
  })  : segments = segments ?? [],
        chat = chat ?? [],
        chapters = chapters ?? [];

  /// Phil's Library only supports English ('en') and Spanish ('es') transcripts.
  bool get isSupportedLanguage {
    final l = (language ?? '').trim().toLowerCase();
    if (l.isEmpty || l == 'unknown') return true;
    return l == 'en' ||
        l.startsWith('en-') ||
        l.startsWith('en_') ||
        l == 'es' ||
        l.startsWith('es-') ||
        l.startsWith('es_');
  }

  bool get hasBothChapterSets =>
      (originalChapters != null && originalChapters!.isNotEmpty) &&
      (aiChapters != null && aiChapters!.isNotEmpty);

  bool get hasOriginalChapters =>
      (originalChapters != null && originalChapters!.isNotEmpty) ||
      (chapters.isNotEmpty && !chapters.any((c) => c is Map && c['generated'] == true));

  bool get hasAiChapters =>
      (aiChapters != null && aiChapters!.isNotEmpty) ||
      chapters.any((c) => c is Map && c['generated'] == true);

  /// Resolves the chapter list for a given tab ('ai' or 'original').
  List<dynamic> activeChapterList([String? tab]) {
    final mode = tab ?? chapterSet;
    if (mode == 'ai') {
      if (aiChapters != null && aiChapters!.isNotEmpty) return aiChapters!;
      final gen = chapters.where((c) => c is Map && c['generated'] == true).toList();
      if (gen.isNotEmpty) return gen;
      return chapters;
    } else if (mode == 'original') {
      if (originalChapters != null && originalChapters!.isNotEmpty) return originalChapters!;
      final orig = chapters.where((c) => c is! Map || c['generated'] != true).toList();
      if (orig.isNotEmpty) return orig;
      return chapters;
    }
    // Auto-resolve: if AI chapters exist, default to AI, otherwise original/chapters
    if (aiChapters != null && aiChapters!.isNotEmpty) return aiChapters!;
    if (originalChapters != null && originalChapters!.isNotEmpty) return originalChapters!;
    return chapters;
  }

  factory Video.fromJson(Map<String, dynamic> j) => Video(
        videoId: j['videoId'] as String,
        title: j['title'] as String?,
        author: j['author'] as String?,
        language: j['language'] as String?,
        url: j['url'] as String?,
        wordCount: (j['wordCount'] as num?)?.toInt() ?? 0,
        text: j['text'] as String? ?? '',
        segments: (j['segments'] as List?) ?? [],
        chat: ((j['chat'] as List?) ?? [])
            .map((m) => ChatMessage.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        chapters: (j['chapters'] as List?) ?? [],
        originalChapters: (j['originalChapters'] as List?) ?? (j['original_chapters'] as List?),
        aiChapters: (j['aiChapters'] as List?) ?? (j['ai_chapters'] as List?),
        chapterSet: (j['chapterSet'] as String?) ?? (j['chapter_set'] as String?),
        fullLoaded: (j['text'] as String? ?? '').isNotEmpty || (j['segments'] as List? ?? []).isNotEmpty,
        savedAt: (j['savedAt'] as num?)?.toInt(),
        addedAt: (j['addedAt'] as num?)?.toInt(),
        openedAt: (j['openedAt'] as num?)?.toInt(),
        extractedAt: (j['extractedAt'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'title': title,
        'author': author,
        'language': language,
        'url': url,
        'wordCount': wordCount,
        'text': text,
        'segments': segments,
        'chat': chat.map((m) => m.toJson()).toList(),
        'chapters': chapters,
        'originalChapters': originalChapters,
        'aiChapters': aiChapters,
        'chapterSet': chapterSet,
      };

  /// Transcript text for chapter [i], sliced by timestamp — chapters carry a
  /// `start` (seconds); a chapter owns segments in [start, next.start). Falls
  /// back to the whole transcript when there are no timestamps.
  String chapterText(int i, {int? maxChars, List<dynamic>? chapterList}) {
    final list = chapterList ?? chapters;
    if (i < 0 || i >= list.length) return '';
    final start = ((list[i] as Map)['start'] as num?)?.toDouble() ?? 0;
    final end = i + 1 < list.length
        ? ((list[i + 1] as Map)['start'] as num?)?.toDouble() ??
            double.infinity
        : double.infinity;
    final timed = segments.any((s) => (s as Map)['start'] != null);
    final buf = StringBuffer();
    if (timed) {
      for (final s in segments) {
        final t = (s as Map)['start'];
        final ts = t is num ? t.toDouble() : null;
        if (ts == null || ts < start || ts >= end) continue;
        if (buf.isNotEmpty) buf.write(' ');
        buf.write((s['text'] ?? '').toString());
        if (maxChars != null && buf.length > maxChars) break;
      }
    } else {
      buf.write(text);
    }
    var out = buf.toString();
    if (maxChars != null && out.length > maxChars) out = out.substring(0, maxChars);
    return out;
  }

  /// Formatted transcript with [seconds] timestamp markers for chapterization.
  String get timedTranscript {
    final timed = segments.any((s) => (s as Map)['start'] != null);
    if (!timed) return text;
    final buf = StringBuffer();
    for (final s in segments) {
      if (s is! Map) continue;
      final start = s['start'];
      final t = (s['text'] ?? '').toString().trim();
      if (t.isEmpty) continue;
      if (start is num) {
        buf.writeln('[${start.toInt()}] $t');
      } else {
        buf.writeln(t);
      }
    }
    return buf.toString();
  }
}

class ChatMessage {
  final String role; // user | assistant
  final String content;
  final String? model;
  final String? cost;
  final int? at;

  ChatMessage({required this.role, required this.content, this.model, this.cost, this.at});

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: j['role'] as String? ?? 'user',
        content: j['content'] as String? ?? '',
        model: j['model'] as String?,
        cost: j['cost']?.toString(),
        at: (j['at'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        if (model != null) 'model': model,
        if (cost != null) 'cost': cost,
        if (at != null) 'at': at,
      };
}

class PromptTemplate {
  final String id;
  String name;
  String description;
  String template;
  final bool builtin;

  PromptTemplate({
    required this.id,
    required this.name,
    this.description = '',
    this.template = '',
    this.builtin = false,
  });

  factory PromptTemplate.fromJson(Map<String, dynamic> j) => PromptTemplate(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        template: j['template'] as String? ?? '',
        builtin: j['builtin'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'template': template,
      };

  /// Same substitution as lib/prompts.js fillTemplate on the web.
  String fill({required String title, required String transcript}) => template
      .replaceAll('{{title}}', title)
      .replaceAll('{{transcript}}', transcript);
}

class SavedResult {
  final dynamic id;
  final String? videoId;
  final String? videoTitle;
  final String? promptName;
  final String content;
  final String? model;
  final String? cost;
  final String? createdAt;
  final bool hasAudio;
  final String? audio;

  SavedResult({
    this.id,
    this.videoId,
    this.videoTitle,
    this.promptName,
    required this.content,
    this.model,
    this.cost,
    this.createdAt,
    this.hasAudio = false,
    this.audio,
  });

  factory SavedResult.fromJson(Map<String, dynamic> j) => SavedResult(
        id: j['id'],
        videoId: j['video_id'] as String?,
        videoTitle: j['video_title'] as String?,
        promptName: j['prompt_name'] as String?,
        content: j['content'] as String? ?? '',
        model: j['model'] as String?,
        cost: j['cost']?.toString(),
        createdAt: j['created_at']?.toString(),
        hasAudio: j['has_audio'] == true ||
            (j['audio'] as String?)?.isNotEmpty == true,
        audio: j['audio'] as String?,
      );
}

enum PlaylistProcessMode {
  none,
  chapters,
  full;

  String get label => switch (this) {
        PlaylistProcessMode.none => 'Transcripts only',
        PlaylistProcessMode.chapters => 'Chapters & Summaries',
        PlaylistProcessMode.full => 'Full (Chapters + Prompts)',
      };
}

class PlaylistVideoItem {
  final String videoId;
  final String title;
  final String? author;
  final int? lengthSeconds;

  PlaylistVideoItem({
    required this.videoId,
    required this.title,
    this.author,
    this.lengthSeconds,
  });

  factory PlaylistVideoItem.fromJson(Map<String, dynamic> j) =>
      PlaylistVideoItem(
        videoId: j['videoId']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        author: j['author']?.toString(),
        lengthSeconds: (j['lengthSeconds'] as num?)?.toInt(),
      );
}

class PlaylistInfo {
  final String playlistId;
  final String title;
  final String? owner;
  final String? via;
  final int total;
  final List<PlaylistVideoItem> videos;

  PlaylistInfo({
    required this.playlistId,
    required this.title,
    this.owner,
    this.via,
    required this.total,
    required this.videos,
  });

  factory PlaylistInfo.fromJson(Map<String, dynamic> j) => PlaylistInfo(
        playlistId: j['playlistId']?.toString() ?? '',
        title: j['title']?.toString() ?? 'Playlist',
        owner: j['owner']?.toString(),
        via: j['via']?.toString(),
        total: (j['total'] as num?)?.toInt() ??
            ((j['videos'] as List?)?.length ?? 0),
        videos: ((j['videos'] as List?) ?? [])
            .map((v) => PlaylistVideoItem.fromJson(Map<String, dynamic>.from(v)))
            .toList(),
      );
}

class PlaylistRowStatus {
  final String videoId;
  final String title;
  final String outcome; // working, saved, skipped, failed
  final String? message;
  final int? words;

  PlaylistRowStatus({
    required this.videoId,
    required this.title,
    required this.outcome,
    this.message,
    this.words,
  });

  PlaylistRowStatus copyWith({
    String? outcome,
    String? message,
    int? words,
  }) =>
      PlaylistRowStatus(
        videoId: videoId,
        title: title,
        outcome: outcome ?? this.outcome,
        message: message ?? this.message,
        words: words ?? this.words,
      );
}

class ModelInfo {
  final String id;
  final String name;
  final int? context;
  final String? promptPrice;
  final String? completionPrice;
  final List<String> inputModalities;
  final List<String> outputModalities;
  final String provider;

  ModelInfo({
    required this.id,
    required this.name,
    this.context,
    this.promptPrice,
    this.completionPrice,
    this.inputModalities = const [],
    this.outputModalities = const [],
    this.provider = 'openrouter',
  });

  bool get vision => inputModalities.contains('image');
  bool get isGoogle =>
      provider == 'google' ||
      id.startsWith('google/') ||
      id.startsWith('gemini') ||
      id.startsWith('imagen');

  factory ModelInfo.fromJson(Map<String, dynamic> j) => ModelInfo(
        id: j['id'] as String,
        name: j['name'] as String? ?? j['id'] as String,
        context: (j['context'] as num?)?.toInt(),
        promptPrice: j['promptPrice']?.toString(),
        completionPrice: j['completionPrice']?.toString(),
        inputModalities: ((j['inputModalities'] as List?) ?? [])
            .map((e) => e.toString())
            .toList(),
        outputModalities: ((j['outputModalities'] as List?) ?? [])
            .map((e) => e.toString())
            .toList(),
        provider: j['provider']?.toString() ??
            ((j['id']?.toString().startsWith('gemini') == true ||
                    j['id']?.toString().startsWith('google/') == true)
                ? 'google'
                : 'openrouter'),
      );
}

class ChatResponse {
  final String content;
  final String? model;
  final Map<String, dynamic>? usage;

  ChatResponse({required this.content, this.model, this.usage});

  /// USD cost string, from OpenRouter's usage.cost when present.
  String? get cost {
    final c = usage?['cost'];
    if (c == null) return null;
    final v = (c as num).toDouble();
    if (v == 0) return null;
    return v < 0.01 ? '\$${v.toStringAsFixed(6)}' : '\$${v.toStringAsFixed(4)}';
  }
}

/// A syntopical synthesis essay from the knowledge graph (served by
/// /api/essays). The [body] is Markdown; [targetTitle] is the idea/theme the
/// essay synthesizes across the library.
class Essay {
  final dynamic id;
  final String slug;
  final String title;
  final String body;
  final String? targetTitle;
  final String? targetType;
  final String? updatedAt;

  Essay({
    this.id,
    required this.slug,
    required this.title,
    required this.body,
    this.targetTitle,
    this.targetType,
    this.updatedAt,
  });

  factory Essay.fromJson(Map<String, dynamic> j) => Essay(
        id: j['id'],
        slug: j['slug']?.toString() ?? '',
        title: j['title']?.toString() ?? 'Untitled essay',
        body: j['body']?.toString() ?? '',
        targetTitle: j['target_title']?.toString(),
        targetType: j['target_type']?.toString(),
        updatedAt: j['updated_at']?.toString(),
      );
}

// ---- Workspaces / Multi-user databases ----

class WorkspaceInfo {
  final String? owner; // null for canon
  final String name;
  final String kind; // canon | fork | clean | external
  final String label;
  final bool isCanon;
  final bool active;
  final bool mine;
  final bool canWrite;
  final bool canDelete;
  final int books;
  final int videos;
  final int results;
  final int boards;
  final int scenes;

  WorkspaceInfo({
    this.owner,
    required this.name,
    this.kind = 'fork',
    required this.label,
    this.isCanon = false,
    this.active = false,
    this.mine = true,
    this.canWrite = true,
    this.canDelete = false,
    this.books = 0,
    this.videos = 0,
    this.results = 0,
    this.boards = 0,
    this.scenes = 0,
  });

  factory WorkspaceInfo.fromJson(Map<String, dynamic> j) => WorkspaceInfo(
        owner: j['owner'] as String?,
        name: j['name']?.toString() ?? 'canon',
        kind: j['kind']?.toString() ?? 'canon',
        label: j['label']?.toString() ?? (j['name']?.toString() ?? 'canon'),
        isCanon: j['isCanon'] as bool? ?? (j['kind'] == 'canon'),
        active: j['active'] as bool? ?? false,
        mine: j['mine'] as bool? ?? true,
        canWrite: j['canWrite'] as bool? ?? true,
        canDelete: j['canDelete'] as bool? ?? false,
        books: (j['books'] as num?)?.toInt() ?? 0,
        videos: (j['videos'] as num?)?.toInt() ?? 0,
        results: (j['results'] as num?)?.toInt() ?? 0,
        boards: (j['boards'] as num?)?.toInt() ?? 0,
        scenes: (j['scenes'] as num?)?.toInt() ?? 0,
      );
}

class WorkspacesResponse {
  final String member;
  final bool admin;
  final WorkspaceInfo? active;
  final List<WorkspaceInfo> workspaces;

  WorkspacesResponse({
    this.member = 'admin',
    this.admin = true,
    this.active,
    this.workspaces = const [],
  });

  factory WorkspacesResponse.fromJson(Map<String, dynamic> j) => WorkspacesResponse(
        member: j['member']?.toString() ?? 'admin',
        admin: j['admin'] as bool? ?? false,
        active: j['active'] is Map
            ? WorkspaceInfo.fromJson(Map<String, dynamic>.from(j['active']))
            : null,
        workspaces: ((j['workspaces'] as List?) ?? [])
            .map((w) => WorkspaceInfo.fromJson(Map<String, dynamic>.from(w)))
            .toList(),
      );
}

// ---- Mnemonic scenes ----

class MnemonicSource {
  final String sourceKind; // book | video
  final String sourceId;
  final String sourceTitle;
  final int imageCount;
  final int boardCount;
  final String? latest;

  MnemonicSource({
    required this.sourceKind,
    required this.sourceId,
    required this.sourceTitle,
    this.imageCount = 0,
    this.boardCount = 0,
    this.latest,
  });

  factory MnemonicSource.fromJson(Map<String, dynamic> j) => MnemonicSource(
        sourceKind: j['source_kind']?.toString() ?? 'video',
        sourceId: j['source_id']?.toString() ?? '',
        sourceTitle: j['source_title']?.toString() ?? '(untitled source)',
        imageCount: (j['image_count'] as num?)?.toInt() ?? 0,
        boardCount: (j['board_count'] as num?)?.toInt() ?? 0,
        latest: j['latest']?.toString(),
      );
}

class MnemonicHotspot {
  final int i;
  final String heading;
  final String theme;
  final String colorHex;
  final List<String> points;
  final double? x;
  final double? y;
  final String placed; // vision | legend

  MnemonicHotspot({
    required this.i,
    required this.heading,
    this.theme = '',
    this.colorHex = '',
    this.points = const [],
    this.x,
    this.y,
    this.placed = 'legend',
  });

  factory MnemonicHotspot.fromJson(Map<String, dynamic> j) => MnemonicHotspot(
        i: (j['i'] as num?)?.toInt() ?? 0,
        heading: j['heading']?.toString() ?? '',
        theme: j['theme']?.toString() ?? '',
        colorHex: j['color']?.toString() ?? '',
        points: ((j['points'] as List?) ?? []).map((p) => p.toString()).toList(),
        x: (j['x'] as num?)?.toDouble(),
        y: (j['y'] as num?)?.toDouble(),
        placed: j['placed']?.toString() ?? 'legend',
      );
}

class MnemonicScene {
  final dynamic id;
  final String sourceKind;
  final String sourceId;
  final String sourceTitle;
  final String boardKey;
  final String variant;
  final String? style;
  final String? styleName;
  final String? model;
  final int? width;
  final int? height;
  final String? sourceResolution;
  final List<MnemonicHotspot> hotspots;
  final String? createdAt;
  final int imageChars;
  final String? image; // data URL, only on single-row fetch

  MnemonicScene({
    this.id,
    required this.sourceKind,
    required this.sourceId,
    required this.sourceTitle,
    required this.boardKey,
    this.variant = 'clean',
    this.style,
    this.styleName,
    this.model,
    this.width,
    this.height,
    this.sourceResolution,
    this.hotspots = const [],
    this.createdAt,
    this.imageChars = 0,
    this.image,
  });

  factory MnemonicScene.fromJson(Map<String, dynamic> j) {
    final image = j['image']?.toString();
    return MnemonicScene(
      id: j['id'],
      sourceKind: j['source_kind']?.toString() ?? 'video',
      sourceId: j['source_id']?.toString() ?? '',
      sourceTitle: j['source_title']?.toString() ?? '(untitled source)',
      boardKey: j['board_key']?.toString() ?? '',
      variant: j['variant']?.toString() ?? 'clean',
      style: j['style']?.toString(),
      styleName: j['style_name']?.toString(),
      model: j['model']?.toString(),
      width: (j['width'] as num?)?.toInt(),
      height: (j['height'] as num?)?.toInt(),
      sourceResolution: j['source_resolution']?.toString(),
      hotspots: ((j['hotspots'] as List?) ?? [])
          .map((h) => MnemonicHotspot.fromJson(Map<String, dynamic>.from(h)))
          .toList(),
      createdAt: j['created_at']?.toString(),
      imageChars: (j['image_chars'] as num?)?.toInt() ?? image?.length ?? 0,
      image: image,
    );
  }
}

// ---- Discover Videos (zero-quota YouTube recommendations) ----

class DiscoverDomain {
  final String slug;
  final String title;
  const DiscoverDomain(this.slug, this.title);
}

const kDiscoverDomains = [
  DiscoverDomain('love-and-connection', 'Love and Connection'),
  DiscoverDomain('creativity-and-play', 'Creativity and Play'),
  DiscoverDomain('liberty-and-abundance', 'Liberty and Abundance'),
  DiscoverDomain('character-and-personality', 'Character and Personality'),
  DiscoverDomain('wisdom-and-intelligence', 'Wisdom and Intelligence'),
  DiscoverDomain('progress-and-exploration', 'Progress and Exploration'),
];

class DiscoverWorkspace {
  final String name;
  final String? owner;

  const DiscoverWorkspace({this.name = 'canon', this.owner});

  String get id =>
      (owner != null && owner!.isNotEmpty) ? '$owner/$name' : name;

  factory DiscoverWorkspace.fromJson(Map<String, dynamic> j) =>
      DiscoverWorkspace(
        name: j['name']?.toString() ?? 'canon',
        owner: j['owner']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'owner': ?owner,
      };
}

class DiscoverSeedBook {
  final String id;
  final String title;
  final String? author;

  const DiscoverSeedBook({required this.id, required this.title, this.author});

  factory DiscoverSeedBook.fromJson(Map<String, dynamic> j) => DiscoverSeedBook(
        id: j['id']?.toString() ?? '',
        title: j['title']?.toString() ?? 'Untitled',
        author: j['author']?.toString(),
      );
}

class DiscoverSeedChannel {
  final String name;
  final int count;

  const DiscoverSeedChannel({required this.name, this.count = 0});

  factory DiscoverSeedChannel.fromJson(Map<String, dynamic> j) =>
      DiscoverSeedChannel(
        name: j['name']?.toString() ?? '',
        count: (j['count'] as num?)?.toInt() ?? 0,
      );
}

class DiscoverSeedQuery {
  final String source;
  final String lang;
  final String q;

  const DiscoverSeedQuery({
    this.source = '',
    this.lang = '',
    required this.q,
  });

  factory DiscoverSeedQuery.fromJson(Map<String, dynamic> j) =>
      DiscoverSeedQuery(
        source: j['source']?.toString() ?? '',
        lang: j['lang']?.toString() ?? '',
        q: j['q']?.toString() ?? '',
      );
}

class DiscoverSeedPlan {
  final List<DiscoverSeedBook> books;
  final List<DiscoverSeedChannel> channels;
  final List<DiscoverSeedQuery> queries;

  const DiscoverSeedPlan({
    this.books = const [],
    this.channels = const [],
    this.queries = const [],
  });

  factory DiscoverSeedPlan.fromJson(Map<String, dynamic> j) => DiscoverSeedPlan(
        books: ((j['books'] as List?) ?? [])
            .map((e) => DiscoverSeedBook.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        channels: ((j['channels'] as List?) ?? [])
            .map((e) =>
                DiscoverSeedChannel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        queries: ((j['queries'] as List?) ?? [])
            .map(
                (e) => DiscoverSeedQuery.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class DiscoverStats {
  final int? books;
  final int? videos;
  final int? graphNodes;
  final int? embeddedNodes;
  final Map<String, int> domainCounts;
  final int? filtered;
  final int? queriesRun;
  final int? rssPolledChannels;

  const DiscoverStats({
    this.books,
    this.videos,
    this.graphNodes,
    this.embeddedNodes,
    this.domainCounts = const {},
    this.filtered,
    this.queriesRun,
    this.rssPolledChannels,
  });

  factory DiscoverStats.fromJson(Map<String, dynamic> j) {
    final dc = <String, int>{};
    if (j['domainCounts'] is Map) {
      for (final entry in (j['domainCounts'] as Map).entries) {
        final v = (entry.value as num?)?.toInt();
        if (v != null) dc[entry.key.toString()] = v;
      }
    }
    return DiscoverStats(
      books: (j['books'] as num?)?.toInt(),
      videos: (j['videos'] as num?)?.toInt(),
      graphNodes: (j['graphNodes'] as num?)?.toInt(),
      embeddedNodes: (j['embeddedNodes'] as num?)?.toInt(),
      domainCounts: dc,
      filtered: (j['filtered'] as num?)?.toInt(),
      queriesRun: (j['queriesRun'] as num?)?.toInt(),
      rssPolledChannels: (j['rssPolledChannels'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'books': ?books,
        'videos': ?videos,
        'graphNodes': ?graphNodes,
        'embeddedNodes': ?embeddedNodes,
        if (domainCounts.isNotEmpty) 'domainCounts': domainCounts,
        'filtered': ?filtered,
        'queriesRun': ?queriesRun,
        'rssPolledChannels': ?rssPolledChannels,
      };
}

class DiscoverMatchedNode {
  final String title;
  final String? source;
  final double? sim;

  const DiscoverMatchedNode({required this.title, this.source, this.sim});

  factory DiscoverMatchedNode.fromJson(Map<String, dynamic> j) =>
      DiscoverMatchedNode(
        title: j['title']?.toString() ?? '',
        source: j['source']?.toString(),
        sim: (j['sim'] as num?)?.toDouble(),
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'source': ?source,
        'sim': ?sim,
      };
}

class DiscoverVideoItem {
  final String videoId;
  final String? url;
  final String title;
  final String channel;
  final String? durationText;
  final String? viewsText;
  final String? publishedText;
  final double score;
  final String? discoverySource;
  final bool isLibraryChannel;
  final String? description;
  final List<DiscoverMatchedNode> matchedNodes;

  const DiscoverVideoItem({
    required this.videoId,
    this.url,
    required this.title,
    this.channel = '',
    this.durationText,
    this.viewsText,
    this.publishedText,
    this.score = 0,
    this.discoverySource,
    this.isLibraryChannel = false,
    this.description,
    this.matchedNodes = const [],
  });

  String get watchUrl {
    if (url != null &&
        (url!.startsWith('http://') || url!.startsWith('https://'))) {
      return url!;
    }
    return 'https://www.youtube.com/watch?v=${Uri.encodeComponent(videoId)}';
  }

  factory DiscoverVideoItem.fromJson(Map<String, dynamic> j) =>
      DiscoverVideoItem(
        videoId: j['videoId']?.toString() ?? '',
        url: j['url']?.toString(),
        title: j['title']?.toString() ?? 'Untitled',
        channel: j['channel']?.toString() ?? '',
        durationText: j['durationText']?.toString(),
        viewsText: j['viewsText']?.toString(),
        publishedText: j['publishedText']?.toString(),
        score: (j['score'] as num?)?.toDouble() ?? 0.0,
        discoverySource: j['discoverySource']?.toString(),
        isLibraryChannel: j['isLibraryChannel'] as bool? ?? false,
        description: j['description']?.toString(),
        matchedNodes: ((j['matchedNodes'] as List?) ?? [])
            .map((e) =>
                DiscoverMatchedNode.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'url': ?url,
        'title': title,
        'channel': channel,
        'durationText': ?durationText,
        'viewsText': ?viewsText,
        'publishedText': ?publishedText,
        'score': score,
        'discoverySource': ?discoverySource,
        'isLibraryChannel': isLibraryChannel,
        'description': ?description,
        'matchedNodes': matchedNodes.map((n) => n.toJson()).toList(),
      };
}

class DiscoverThemeGroup {
  final String slug;
  final String title;
  final List<DiscoverVideoItem> items;

  const DiscoverThemeGroup({
    required this.slug,
    required this.title,
    this.items = const [],
  });

  factory DiscoverThemeGroup.fromJson(Map<String, dynamic> j) =>
      DiscoverThemeGroup(
        slug: j['slug']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        items: ((j['items'] as List?) ?? [])
            .map((e) =>
                DiscoverVideoItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'slug': slug,
        'title': title,
        'items': items.map((e) => e.toJson()).toList(),
      };
}

class DiscoverOverrides {
  final List<String> excludedBooks;
  final List<String> excludedChannels;
  final Map<String, List<String>> customQueries;

  const DiscoverOverrides({
    this.excludedBooks = const [],
    this.excludedChannels = const [],
    this.customQueries = const {},
  });

  int get activeCount =>
      excludedBooks.length +
      excludedChannels.length +
      customQueries.values.fold<int>(0, (s, l) => s + l.length);

  factory DiscoverOverrides.fromJson(Map<String, dynamic> j) {
    final cq = <String, List<String>>{};
    if (j['customQueries'] is Map) {
      for (final entry in (j['customQueries'] as Map).entries) {
        if (entry.value is List) {
          cq[entry.key.toString()] =
              (entry.value as List).map((e) => e.toString()).toList();
        }
      }
    }
    return DiscoverOverrides(
      excludedBooks: ((j['excludedBooks'] as List?) ?? [])
          .map((e) => e.toString())
          .toList(),
      excludedChannels: ((j['excludedChannels'] as List?) ?? [])
          .map((e) => e.toString())
          .toList(),
      customQueries: cq,
    );
  }

  Map<String, dynamic> toJson() => {
        'excludedBooks': excludedBooks,
        'excludedChannels': excludedChannels,
        'customQueries': customQueries,
      };
}

class DiscoverStatsResponse {
  final DiscoverWorkspace workspace;
  final DiscoverStats? stats;
  final Map<String, DiscoverSeedPlan> seedPlan;

  const DiscoverStatsResponse({
    required this.workspace,
    this.stats,
    this.seedPlan = const {},
  });

  factory DiscoverStatsResponse.fromJson(Map<String, dynamic> j) {
    final sp = <String, DiscoverSeedPlan>{};
    if (j['seedPlan'] is Map) {
      for (final entry in (j['seedPlan'] as Map).entries) {
        if (entry.value is Map) {
          sp[entry.key.toString()] = DiscoverSeedPlan.fromJson(
              Map<String, dynamic>.from(entry.value));
        }
      }
    }
    return DiscoverStatsResponse(
      workspace: j['workspace'] is Map
          ? DiscoverWorkspace.fromJson(
              Map<String, dynamic>.from(j['workspace']))
          : const DiscoverWorkspace(),
      stats: j['stats'] is Map
          ? DiscoverStats.fromJson(Map<String, dynamic>.from(j['stats']))
          : null,
      seedPlan: sp,
    );
  }
}

class DiscoverRunResponse {
  final DiscoverWorkspace workspace;
  final bool semantic;
  final DiscoverStats? stats;
  final Map<String, DiscoverSeedPlan> seedPlan;
  final String? generatedAt;
  final List<DiscoverThemeGroup> themes;

  const DiscoverRunResponse({
    required this.workspace,
    this.semantic = false,
    this.stats,
    this.seedPlan = const {},
    this.generatedAt,
    this.themes = const [],
  });

  factory DiscoverRunResponse.fromJson(Map<String, dynamic> j) {
    final sp = <String, DiscoverSeedPlan>{};
    if (j['seedPlan'] is Map) {
      for (final entry in (j['seedPlan'] as Map).entries) {
        if (entry.value is Map) {
          sp[entry.key.toString()] = DiscoverSeedPlan.fromJson(
              Map<String, dynamic>.from(entry.value));
        }
      }
    }
    return DiscoverRunResponse(
      workspace: j['workspace'] is Map
          ? DiscoverWorkspace.fromJson(
              Map<String, dynamic>.from(j['workspace']))
          : const DiscoverWorkspace(),
      semantic: j['semantic'] as bool? ?? false,
      stats: j['stats'] is Map
          ? DiscoverStats.fromJson(Map<String, dynamic>.from(j['stats']))
          : null,
      seedPlan: sp,
      generatedAt: j['generatedAt']?.toString(),
      themes: ((j['themes'] as List?) ?? [])
          .map((e) => DiscoverThemeGroup.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

// ---- Search All (cross-library catalog) ----

class CatalogItem {
  final String kind; // book | video
  final String sourceId;
  final String title;
  final String author;
  final String owner; // '' for canon
  final String library; // 'canon' or workspace name
  final int? addedAt;
  final int? extractedAt;

  const CatalogItem({
    required this.kind,
    required this.sourceId,
    required this.title,
    this.author = '',
    this.owner = '',
    required this.library,
    this.addedAt,
    this.extractedAt,
  });

  String get catalogKey => owner.isNotEmpty ? '$owner/$library' : library;

  static int? _parseMs(dynamic v) {
    if (v == null || v == '') return null;
    if (v is num) return v.toInt();
    final dt = DateTime.tryParse(v.toString());
    return dt?.millisecondsSinceEpoch;
  }

  factory CatalogItem.fromJson(Map<String, dynamic> j) => CatalogItem(
        kind: j['kind']?.toString() ?? 'book',
        sourceId: j['source_id']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        author: j['author']?.toString() ?? '',
        owner: j['owner']?.toString() ?? '',
        library: j['library']?.toString() ?? 'canon',
        addedAt: _parseMs(j['added_at']),
        extractedAt: _parseMs(j['extracted_at']),
      );
}

class CatalogResponse {
  final List<CatalogItem> items;
  final String? refreshedAt;

  const CatalogResponse({this.items = const [], this.refreshedAt});

  factory CatalogResponse.fromJson(Map<String, dynamic> j) => CatalogResponse(
        items: ((j['items'] as List?) ?? [])
            .map((e) => CatalogItem.fromJson(Map<String, dynamic>.from(e)))
            .where((e) => e.sourceId.isNotEmpty)
            .toList(),
        refreshedAt: j['refreshed_at']?.toString(),
      );
}
