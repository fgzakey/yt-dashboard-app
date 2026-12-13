import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../main.dart';
import '../models.dart';
import 'video_detail_screen.dart';

const _kMatchPrefKey = 'lib.globalSearch.match';
const _kSortPrefKey = 'lib.globalSearch.sort';
const _kMaxRows = 300;

class _SearchRow {
  final String kind; // book | video
  final String sourceId;
  final String title;
  final String author;
  final String key; // 'canon' | 'owner/name' | '__here__'
  final String owner;
  final String library;
  final bool here;
  final int? addedAt;
  final int? processedAt;
  final String fTitle;
  final String fAuthor;
  final Set<String> wTitle;
  final Set<String> wAuthor;
  final Set<String> wBoth;

  _SearchRow({
    required this.kind,
    required this.sourceId,
    required this.title,
    required this.author,
    required this.key,
    required this.owner,
    required this.library,
    required this.here,
    this.addedAt,
    this.processedAt,
    required this.fTitle,
    required this.fAuthor,
    required this.wTitle,
    required this.wAuthor,
    required this.wBoth,
  });
}

class SearchAllScreen extends StatefulWidget {
  const SearchAllScreen({super.key});

  @override
  State<SearchAllScreen> createState() => _SearchAllScreenState();
}

class _SearchAllScreenState extends State<SearchAllScreen> {
  final _queryCtrl = TextEditingController();

  CatalogResponse? _catalog;
  String? _activeKey;
  bool _canSwitch = false;
  String? _switchReason;

  bool _loading = true;
  bool _refreshing = false;
  String? _busyKey;
  String? _sharingKey;
  String? _error;

  String _query = '';
  String _field = 'keyword'; // keyword | title | author
  String _kind = 'all'; // all | book | video
  String _lib = 'all';
  String _match = 'partial'; // partial | whole
  String _sort = 'title'; // title | added | processed

  static const Map<String, String> _foldMap = {
    'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a', 'å': 'a',
    'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
    'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
    'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o',
    'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
    'ñ': 'n', 'ç': 'c', 'ý': 'y', 'ÿ': 'y',
  };
  static final _foldRe = RegExp('[${_foldMap.keys.join()}]');
  static final _wordSplit = RegExp(r'[^a-z0-9]+');

  static String _fold(String s) => s
      .toLowerCase()
      .replaceAllMapped(_foldRe, (m) => _foldMap[m.group(0)] ?? m.group(0)!);

  static List<String> _words(String folded) =>
      folded.split(_wordSplit).where((w) => w.isNotEmpty).toList();

  static String _slugify(String s) {
    final cleaned = _fold(s)
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
  }

  @override
  void initState() {
    super.initState();
    _loadPrefsAndData();
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrefsAndData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedMatch = prefs.getString(_kMatchPrefKey);
      final savedSort = prefs.getString(_kSortPrefKey);
      if (mounted) {
        setState(() {
          if (savedMatch == 'partial' || savedMatch == 'whole') {
            _match = savedMatch!;
          }
          if (savedSort == 'title' ||
              savedSort == 'added' ||
              savedSort == 'processed') {
            _sort = savedSort!;
          }
        });
      }
    } catch (_) {}
    await _load();
  }

  Future<void> _setMatch(String v) async {
    setState(() => _match = v);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kMatchPrefKey, v);
    } catch (_) {}
  }

  Future<void> _setSort(String v) async {
    setState(() => _sort = v);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSortPrefKey, v);
    } catch (_) {}
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    setState(() {
      _loading = true;
      _error = null;
    });

    String? activeKey;
    bool canSwitch = false;
    String? reason;
    try {
      final ws = await api.listWorkspaces();
      final active = ws.active;
      if (active == null || active.isCanon) {
        activeKey = 'canon';
      } else if (active.owner != null && active.owner!.isNotEmpty) {
        activeKey = '${active.owner}/${active.name}';
      } else {
        activeKey = active.name;
      }
      canSwitch = true;
    } catch (e) {
      reason = e.toString();
    }

    CatalogResponse? cat;
    String? err;
    try {
      cat = await api.getWorkspacesCatalog();
    } catch (e) {
      err = 'Catalog unavailable ($e) — showing this library only.';
    }

    if (!mounted) return;
    setState(() {
      _activeKey = activeKey;
      _canSwitch = canSwitch;
      _switchReason = reason;
      _catalog = cat;
      _error = err;
      _loading = false;
    });
  }

  Future<void> _refreshCatalog() async {
    final api = context.read<AppState>().api;
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      final cat = await api.refreshWorkspacesCatalog();
      if (!mounted) return;
      setState(() {
        _catalog = cat;
        _refreshing = false;
      });
      showSnack(context, 'Catalog refreshed ✓');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Refresh failed: $e';
        _refreshing = false;
      });
    }
  }

  List<_SearchRow> _buildItems(AppState state) {
    final hereKey = _activeKey ?? '__here__';
    final catItems = _catalog?.items ?? const <CatalogItem>[];

    // Index catalog rows for the active workspace so we can merge dates.
    final hereVideoRows = <String, CatalogItem>{};
    for (final it in catItems) {
      if (it.kind != 'video') continue;
      final isHere = _activeKey != null
          ? it.catalogKey == _activeKey
          : state.videos.any((v) => v.videoId == it.sourceId);
      if (isHere) hereVideoRows[it.sourceId] = it;
    }

    int? lo(int? a, int? b) =>
        a == null ? b : (b == null ? a : math.min(a, b));
    int? hi(int? a, int? b) =>
        a == null ? b : (b == null ? a : math.max(a, b));

    final out = <_SearchRow>[];
    final liveVideoIds = <String>{};

    // Live videos in memory for the current library (exact).
    for (final v in state.videos) {
      if (v.videoId.isEmpty) continue;
      liveVideoIds.add(v.videoId);
      final catRow = hereVideoRows[v.videoId];
      final added = lo(v.addedAt, catRow?.addedAt);
      final processed = hi(v.extractedAt, catRow?.extractedAt);
      final title = v.title ?? v.videoId;
      final author = v.author ?? '';
      final fTitle = _fold(title);
      final fAuthor = _fold(author);
      final tw = _words(fTitle);
      final aw = _words(fAuthor);
      out.add(_SearchRow(
        kind: 'video',
        sourceId: v.videoId,
        title: title,
        author: author,
        key: hereKey,
        owner: catRow?.owner ?? '',
        library: catRow?.library ?? (hereKey == 'canon' ? 'canon' : hereKey),
        here: true,
        addedAt: added,
        processedAt: processed,
        fTitle: fTitle,
        fAuthor: fAuthor,
        wTitle: tw.toSet(),
        wAuthor: aw.toSet(),
        wBoth: {...tw, ...aw},
      ));
    }

    // Catalog rows: skip current library's videos (replaced above); keep current
    // library's books (marked here: true) and all other libraries' books+videos.
    for (final it in catItems) {
      final k = it.catalogKey;
      final isHere = _activeKey != null && k == _activeKey;
      if (it.kind == 'video' && (isHere || liveVideoIds.contains(it.sourceId))) {
        continue;
      }
      final fTitle = _fold(it.title);
      final fAuthor = _fold(it.author);
      final tw = _words(fTitle);
      final aw = _words(fAuthor);
      out.add(_SearchRow(
        kind: it.kind,
        sourceId: it.sourceId,
        title: it.title.isNotEmpty ? it.title : it.sourceId,
        author: it.author,
        key: k,
        owner: it.owner,
        library: it.library,
        here: isHere,
        addedAt: it.addedAt,
        processedAt: it.extractedAt,
        fTitle: fTitle,
        fAuthor: fAuthor,
        wTitle: tw.toSet(),
        wAuthor: aw.toSet(),
        wBoth: {...tw, ...aw},
      ));
    }
    return out;
  }

  String _libLabel(String key) {
    if (key.isEmpty || key == '__here__') return 'this library';
    return key == 'canon' ? '🏛 canon' : '👤 $key';
  }

  String _ago(String? iso) {
    if (iso == null || iso.isEmpty) return 'never';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return 'unknown';
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return '${diff.inDays} d ago';
  }

  String _stamp(int? ms, String verb) {
    if (ms == null) return 'never $verb';
    final then = DateTime.fromMillisecondsSinceEpoch(ms);
    final days = DateTime.now().difference(then).inDays;
    if (days <= 0) return '$verb today';
    if (days == 1) return '$verb yesterday';
    if (days < 30) return '$verb ${days}d ago';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '$verb ${then.day} ${months[then.month - 1]} ${then.year}';
  }

  Future<void> _openItem(_SearchRow it) async {
    if (_busyKey != null || _sharingKey != null) return;
    final state = context.read<AppState>();
    final rowKey = '${it.key}:${it.kind}:${it.sourceId}';

    if (!it.here && !_canSwitch) {
      showSnack(
          context, _switchReason ?? 'Switching databases is unavailable here.');
      return;
    }

    if (!it.here) {
      setState(() {
        _busyKey = rowKey;
        _error = null;
      });
      try {
        await state.switchWorkspaceByTarget(
          library: it.library,
          owner: it.owner.isEmpty ? null : it.owner,
        );
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _busyKey = null;
          _error = 'Switch failed: $e';
        });
        return;
      }
      if (!mounted) return;
      setState(() => _busyKey = null);
    }

    if (it.kind == 'video') {
      state.touchVideo(it.sourceId);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VideoDetailScreen(videoId: it.sourceId),
        ),
      );
    } else {
      // Book result from the Videos app: open in web dashboard.
      final url =
          '${state.api.baseUrl}/?b=${Uri.encodeComponent(it.sourceId)}';
      final uri = Uri.tryParse(url);
      if (uri != null) {
        final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!ok && mounted) {
          showSnack(context, 'Could not open book in browser.');
        }
      }
    }
  }

  Future<void> _shareItem(_SearchRow it) async {
    if (_busyKey != null || _sharingKey != null) return;
    final state = context.read<AppState>();
    final box = context.findRenderObject() as RenderBox?;
    final origin =
        box != null ? box.localToGlobal(Offset.zero) & box.size : null;

    final rowKey = '${it.key}:${it.kind}:${it.sourceId}';
    final nameSlug = _slugify([it.author, it.title].where((s) => s.isNotEmpty).join('-'));
    setState(() => _error = null);

    try {
      String url;
      if (it.kind == 'book') {
        url =
            '${state.api.baseUrl}/share/${Uri.encodeComponent(it.sourceId)}${nameSlug.isNotEmpty ? '/$nameSlug' : ''}';
      } else {
        setState(() => _sharingKey = rowKey);
        final token = await state.api.createVideoShareToken(
          it.sourceId,
          library: it.here ? null : (it.key == 'canon' ? 'canon' : it.library),
          owner: it.here ? null : it.owner,
        );
        url =
            '${state.api.baseUrl}/share/video/${Uri.encodeComponent(token)}${nameSlug.isNotEmpty ? '/$nameSlug' : ''}';
      }

      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      showSnack(context, 'Share link copied');
      await SharePlus.instance.share(
        ShareParams(
          text: url,
          subject: it.title,
          sharePositionOrigin: origin,
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = 'Share failed: $e');
    } finally {
      if (mounted) setState(() => _sharingKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final items = _buildItems(state);

    final libraries = items.map((x) => x.key).toSet().toList()
      ..sort((a, b) {
        final hereKey = _activeKey ?? '__here__';
        final ah = a == hereKey;
        final bh = b == hereKey;
        if (ah != bh) return ah ? -1 : 1;
        if (a == 'canon') return -1;
        if (b == 'canon') return 1;
        return a.compareTo(b);
      });

    if (_lib != 'all' && !libraries.contains(_lib)) {
      _lib = 'all';
    }

    final foldedQ = _fold(_query);
    final tokens = (_match == 'whole'
            ? _words(foldedQ)
            : foldedQ.split(RegExp(r'\s+')))
        .where((t) => t.isNotEmpty)
        .toList();

    final filtered = items.where((x) {
      if (_kind != 'all' && x.kind != _kind) return false;
      if (_lib != 'all' && x.key != _lib) return false;
      if (tokens.isEmpty) return true;
      if (_match == 'whole') {
        final set = _field == 'title'
            ? x.wTitle
            : _field == 'author'
                ? x.wAuthor
                : x.wBoth;
        return tokens.every(set.contains);
      }
      final hay = _field == 'title'
          ? x.fTitle
          : _field == 'author'
              ? x.fAuthor
              : '${x.fTitle} · ${x.fAuthor}';
      return tokens.every(hay.contains);
    }).toList();

    int byTitle(_SearchRow a, _SearchRow b) {
      final c = a.fTitle.compareTo(b.fTitle);
      if (c != 0) return c;
      if (a.here != b.here) return a.here ? -1 : 1;
      return a.key.compareTo(b.key);
    }

    filtered.sort((a, b) {
      if (_sort == 'added' || _sort == 'processed') {
        final av = _sort == 'added' ? a.addedAt : a.processedAt;
        final bv = _sort == 'added' ? b.addedAt : b.processedAt;
        if (av != null || bv != null) {
          if (av == null) return 1;
          if (bv == null) return -1;
          if (bv != av) return bv.compareTo(av);
        }
      }
      return byTitle(a, b);
    });

    final shown = filtered.length > _kMaxRows
        ? filtered.sublist(0, _kMaxRows)
        : filtered;

    final nBooks = items.where((x) => x.kind == 'book').length;
    final nVideos = items.length - nBooks;
    final catalogUndated = (_catalog?.items.isNotEmpty ?? false) &&
        !_catalog!.items.any((r) => r.addedAt != null || r.extractedAt != null);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Search All Libraries'),
        actions: [
          TextButton.icon(
            onPressed: (_refreshing || _loading) ? null : _refreshCatalog,
            icon: _refreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync, size: 18),
            label: Text(_refreshing ? 'Scanning…' : 'Refresh'),
          ),
        ],
      ),
      body: Column(
        children: [
          // Stats line
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _loading
                    ? 'Loading catalog…'
                    : '$nBooks books · $nVideos videos across ${libraries.length} librar${libraries.length == 1 ? 'y' : 'ies'}'
                        '${_catalog != null ? ' · indexed ${_ago(_catalog!.refreshedAt)}' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),

          // Search input
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: TextField(
              controller: _queryCtrl,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: _field == 'title'
                    ? 'Search titles…'
                    : _field == 'author'
                        ? 'Search authors…'
                        : 'Search title or author…',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _queryCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),

          // Filter row
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              children: [
                _CompactDropdown<String>(
                  value: _field,
                  items: const [
                    DropdownMenuItem(value: 'keyword', child: Text('Title + Author')),
                    DropdownMenuItem(value: 'title', child: Text('Title')),
                    DropdownMenuItem(value: 'author', child: Text('Author')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _field = v);
                  },
                ),
                const SizedBox(width: 8),
                _CompactDropdown<String>(
                  value: _kind,
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All media')),
                    DropdownMenuItem(value: 'book', child: Text('📕 Books')),
                    DropdownMenuItem(value: 'video', child: Text('🎬 Videos')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _kind = v);
                  },
                ),
                const SizedBox(width: 8),
                _CompactDropdown<String>(
                  value: _lib,
                  items: [
                    const DropdownMenuItem(
                        value: 'all', child: Text('All libraries')),
                    for (final k in libraries)
                      DropdownMenuItem(
                        value: k,
                        child: Text(
                          '${_libLabel(k)}${k == (_activeKey ?? '__here__') ? ' · current' : ''}',
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _lib = v);
                  },
                ),
                const SizedBox(width: 8),
                _CompactDropdown<String>(
                  value: _match,
                  items: const [
                    DropdownMenuItem(value: 'partial', child: Text('Partial word')),
                    DropdownMenuItem(value: 'whole', child: Text('Whole word')),
                  ],
                  onChanged: (v) {
                    if (v != null) _setMatch(v);
                  },
                ),
                const SizedBox(width: 8),
                _CompactDropdown<String>(
                  value: _sort,
                  items: const [
                    DropdownMenuItem(value: 'title', child: Text('Sort: Title (A–Z)')),
                    DropdownMenuItem(value: 'added', child: Text('Sort: Date added')),
                    DropdownMenuItem(value: 'processed', child: Text('Sort: Last processed')),
                  ],
                  onChanged: (v) {
                    if (v != null) _setSort(v);
                  },
                ),
              ],
            ),
          ),

          if (_sort != 'title' && catalogUndated)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
              child: Text(
                'Other libraries have no dates yet — tap Refresh to fill them in.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),

          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),

          const Divider(height: 1),

          // Results list
          Expanded(
            child: _loading && items.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _query.trim().isNotEmpty
                                ? 'Nothing matches "${_query.trim()}".'
                                : 'No books or videos found.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: shown.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final it = shown[i];
                          final rowKey = '${it.key}:${it.kind}:${it.sourceId}';
                          final isBusy = _busyKey == rowKey;
                          final isSharing = _sharingKey == rowKey;
                          final canOpen = it.here || _canSwitch;

                          final dateLine = _sort == 'added'
                              ? _stamp(it.addedAt, 'added')
                              : _sort == 'processed'
                                  ? _stamp(it.processedAt, 'processed')
                                  : '';

                          return ListTile(
                            enabled: canOpen,
                            leading: Icon(
                              it.kind == 'book'
                                  ? Icons.menu_book_outlined
                                  : Icons.smart_display_outlined,
                            ),
                            title: Text(
                              it.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (it.author.isNotEmpty)
                                  Text(
                                    it.author,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                const SizedBox(height: 2),
                                Wrap(
                                  spacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      '${_libLabel(it.key)}${it.here ? ' · current' : ''}',
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: it.here
                                            ? Colors.greenAccent
                                            : theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (dateLine.isNotEmpty)
                                      Text(
                                        '· $dateLine',
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    if (it.kind == 'book')
                                      Text(
                                        '· opens web',
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Share link',
                                  icon: isSharing
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2),
                                        )
                                      : const Icon(Icons.share_outlined, size: 20),
                                  onPressed: (_busyKey != null || _sharingKey != null)
                                      ? null
                                      : () => _shareItem(it),
                                ),
                                IconButton(
                                  tooltip: it.here
                                      ? (it.kind == 'video' ? 'Open' : 'Open in web')
                                      : 'Switch & open',
                                  icon: isBusy
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2),
                                        )
                                      : Icon(
                                          it.here
                                              ? (it.kind == 'video'
                                                  ? Icons.arrow_forward
                                                  : Icons.open_in_new)
                                              : Icons.swap_horiz,
                                          size: 20,
                                        ),
                                  onPressed: (!canOpen ||
                                          _busyKey != null ||
                                          _sharingKey != null)
                                      ? null
                                      : () => _openItem(it),
                                ),
                              ],
                            ),
                            onTap: canOpen ? () => _openItem(it) : null,
                          );
                        },
                      ),
          ),

          // Footer count
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: theme.dividerColor),
              ),
            ),
            child: Text(
              filtered.length > _kMaxRows
                  ? 'Showing first $_kMaxRows of ${filtered.length} — narrow the search.'
                  : '${filtered.length} result${filtered.length == 1 ? '' : 's'}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactDropdown<T> extends StatelessWidget {
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  const _CompactDropdown({
    required this.value,
    required this.items,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}
