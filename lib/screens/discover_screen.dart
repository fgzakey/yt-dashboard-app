import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../main.dart';
import '../models.dart';
import 'search_all_screen.dart';
import 'video_detail_screen.dart';

const _kCacheKeyPrefix = 'phils-library.discover.v2.';
const _kOverridesKeyPrefix = 'phils-library.discover.overrides.v1.';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  DiscoverWorkspace? _workspace;
  DiscoverStats? _seedStats;
  Map<String, DiscoverSeedPlan> _seedPlan = {};
  DiscoverOverrides _overrides = const DiscoverOverrides();

  List<String> _selectedThemes =
      kDiscoverDomains.map((d) => d.slug).toList();

  int _minMinutes = 20;
  int _perTheme = 5;
  int _maxPerBook = 2;
  bool _includeRss = true;

  bool _loadingStats = true;
  bool _running = false;
  String? _error;

  Map<String, DiscoverThemeGroup> _themesBySlug = {};
  bool? _lastSemantic;
  DiscoverStats? _lastStats;
  String? _lastGeneratedAt;

  final _customQueryCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadWorkspaceStats();
  }

  @override
  void dispose() {
    _customQueryCtrl.dispose();
    super.dispose();
  }

  String _cacheKey(DiscoverWorkspace ws) => '$_kCacheKeyPrefix${ws.id}';
  String _overridesKey(DiscoverWorkspace ws) => '$_kOverridesKeyPrefix${ws.id}';

  Future<void> _persistOverrides(DiscoverOverrides next,
      [DiscoverWorkspace? wsOverride]) async {
    final targetWs = wsOverride ?? _workspace;
    setState(() => _overrides = next);
    if (targetWs == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_overridesKey(targetWs), jsonEncode(next.toJson()));
    } catch (_) {}
  }

  Future<void> _loadWorkspaceStats() async {
    final api = context.read<AppState>().api;
    setState(() {
      _loadingStats = true;
      _error = null;
    });
    try {
      final resp = await api.getDiscoverStats();
      if (!mounted) return;
      final ws = resp.workspace;

      var restoredOverrides = const DiscoverOverrides();
      var restoredGroups = <String, DiscoverThemeGroup>{};
      bool? restoredSemantic;
      DiscoverStats? restoredStats;
      String? restoredGeneratedAt;

      try {
        final prefs = await SharedPreferences.getInstance();
        final rawOv = prefs.getString(_overridesKey(ws));
        if (rawOv != null && rawOv.isNotEmpty) {
          restoredOverrides = DiscoverOverrides.fromJson(
              Map<String, dynamic>.from(jsonDecode(rawOv)));
        }
        final rawCache = prefs.getString(_cacheKey(ws));
        if (rawCache != null && rawCache.isNotEmpty) {
          final parsed = Map<String, dynamic>.from(jsonDecode(rawCache));
          if (parsed['themesBySlug'] is Map) {
            for (final entry in (parsed['themesBySlug'] as Map).entries) {
              if (entry.value is Map) {
                restoredGroups[entry.key.toString()] =
                    DiscoverThemeGroup.fromJson(
                        Map<String, dynamic>.from(entry.value));
              }
            }
          }
          if (parsed['lastMeta'] is Map) {
            final meta = Map<String, dynamic>.from(parsed['lastMeta']);
            restoredSemantic = meta['semantic'] as bool?;
            if (meta['stats'] is Map) {
              restoredStats = DiscoverStats.fromJson(
                  Map<String, dynamic>.from(meta['stats']));
            }
            restoredGeneratedAt = meta['generatedAt']?.toString();
          }
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _workspace = ws;
        _seedStats = resp.stats;
        _seedPlan = resp.seedPlan;
        _overrides = restoredOverrides;
        _themesBySlug = restoredGroups;
        _lastSemantic = restoredSemantic;
        _lastStats = restoredStats;
        _lastGeneratedAt = restoredGeneratedAt;
        _loadingStats = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loadingStats = false;
      });
    }
  }

  Future<void> _runDiscovery([List<String>? themesOverride]) async {
    final api = context.read<AppState>().api;
    final targetThemes = (themesOverride != null && themesOverride.isNotEmpty)
        ? themesOverride
        : _selectedThemes;
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final resp = await api.runDiscover(
        themes: targetThemes,
        minMinutes: _minMinutes,
        perTheme: _perTheme,
        maxPerBook: _maxPerBook,
        includeRss: _includeRss,
        overrides: _overrides,
      );
      if (!mounted) return;
      final ws = resp.workspace;
      final merged = Map<String, DiscoverThemeGroup>.from(_themesBySlug);
      for (final g in resp.themes) {
        if (g.slug.isNotEmpty) merged[g.slug] = g;
      }
      final mergedPlan = Map<String, DiscoverSeedPlan>.from(_seedPlan)
        ..addAll(resp.seedPlan);

      setState(() {
        _workspace = ws;
        if (resp.stats != null) _seedStats = resp.stats;
        _seedPlan = mergedPlan;
        _themesBySlug = merged;
        _lastSemantic = resp.semantic;
        _lastStats = resp.stats;
        _lastGeneratedAt = resp.generatedAt;
        _running = false;
      });

      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _cacheKey(ws),
          jsonEncode({
            'themesBySlug': merged.map((k, v) => MapEntry(k, v.toJson())),
            'lastMeta': {
              'semantic': resp.semantic,
              'stats': resp.stats?.toJson(),
              'generatedAt': resp.generatedAt,
            },
          }),
        );
      } catch (_) {}
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _running = false;
      });
    }
  }

  void _toggleTheme(String slug) {
    setState(() {
      if (_selectedThemes.contains(slug)) {
        if (_selectedThemes.length > 1) {
          _selectedThemes =
              _selectedThemes.where((s) => s != slug).toList();
        }
      } else {
        _selectedThemes = [..._selectedThemes, slug];
      }
    });
  }

  void _selectAllThemes() {
    setState(() {
      _selectedThemes = kDiscoverDomains.map((d) => d.slug).toList();
    });
  }

  void _toggleExcludedBook(String bookId) {
    final exists = _overrides.excludedBooks.contains(bookId);
    final next = DiscoverOverrides(
      excludedBooks: exists
          ? _overrides.excludedBooks.where((id) => id != bookId).toList()
          : [..._overrides.excludedBooks, bookId],
      excludedChannels: _overrides.excludedChannels,
      customQueries: _overrides.customQueries,
    );
    _persistOverrides(next);
  }

  void _toggleExcludedChannel(String channelName) {
    final low = channelName.toLowerCase();
    final exists = _overrides.excludedChannels.contains(low);
    final next = DiscoverOverrides(
      excludedBooks: _overrides.excludedBooks,
      excludedChannels: exists
          ? _overrides.excludedChannels.where((c) => c != low).toList()
          : [..._overrides.excludedChannels, low],
      customQueries: _overrides.customQueries,
    );
    _persistOverrides(next);
  }

  void _addCustomQuery(String themeSlug) {
    final q = _customQueryCtrl.text.trim();
    if (q.isEmpty) return;
    final existing = List<String>.from(_overrides.customQueries[themeSlug] ?? []);
    if (existing.any((x) => x.toLowerCase() == q.toLowerCase())) {
      _customQueryCtrl.clear();
      return;
    }
    final nextMap = Map<String, List<String>>.from(_overrides.customQueries)
      ..[themeSlug] = [...existing, q];
    _persistOverrides(DiscoverOverrides(
      excludedBooks: _overrides.excludedBooks,
      excludedChannels: _overrides.excludedChannels,
      customQueries: nextMap,
    ));
    _customQueryCtrl.clear();
  }

  void _removeCustomQuery(String themeSlug, String q) {
    final existing = List<String>.from(_overrides.customQueries[themeSlug] ?? []);
    final nextMap = Map<String, List<String>>.from(_overrides.customQueries)
      ..[themeSlug] = existing.where((x) => x != q).toList();
    _persistOverrides(DiscoverOverrides(
      excludedBooks: _overrides.excludedBooks,
      excludedChannels: _overrides.excludedChannels,
      customQueries: nextMap,
    ));
  }

  Future<void> _openYouTube(DiscoverVideoItem item) async {
    final uri = Uri.tryParse(item.watchUrl);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      showSnack(context, 'Could not open YouTube link.');
    }
  }

  Future<void> _copyUrl(DiscoverVideoItem item) async {
    await Clipboard.setData(ClipboardData(text: item.watchUrl));
    if (mounted) showSnack(context, 'Copied YouTube URL');
  }

  Future<void> _addToVideos(DiscoverVideoItem item) async {
    final state = context.read<AppState>();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 20),
            Expanded(
              child: Text(
                'Fetching transcript & saving to Videos…\nThis can take a minute.',
              ),
            ),
          ],
        ),
      ),
    );
    try {
      final v = await state.addVideoFromUrl(item.watchUrl);
      if (!mounted) return;
      Navigator.pop(context);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VideoDetailScreen(videoId: v.videoId),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      showSnack(context, 'Failed to add video: $e');
    }
  }

  String _domainTitle(String slug) {
    for (final d in kDiscoverDomains) {
      if (d.slug == slug) return d.title;
    }
    return slug;
  }

  @override
  Widget build(BuildContext context) {
    final wsLabel = _workspace?.id ?? '…';
    final visibleGroups = _selectedThemes
        .map((slug) => _themesBySlug[slug])
        .whereType<DiscoverThemeGroup>()
        .toList();
    final totalShown =
        visibleGroups.fold<int>(0, (s, g) => s + g.items.length);
    final activeThemeLabel = _selectedThemes.length == 1
        ? _domainTitle(_selectedThemes.first)
        : '${_selectedThemes.length} themes';
    final overrideCount = _overrides.activeCount;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover Videos'),
        actions: [
          IconButton(
            tooltip: 'Search all libraries',
            icon: const Icon(Icons.travel_explore),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SearchAllScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Sync workspace',
            icon: const Icon(Icons.sync),
            onPressed:
                (_loadingStats || _running) ? null : _loadWorkspaceStats,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadWorkspaceStats,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          children: [
            // Header / workspace info + Run button
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Zero-Quota YouTube Recommendations',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _seedStats != null
                          ? 'Workspace: $wsLabel · ${_seedStats!.books ?? 0} books · ${_seedStats!.videos ?? 0} videos · ${_seedStats!.embeddedNodes ?? 0}/${_seedStats!.graphNodes ?? 0} embedded nodes'
                          : 'Workspace: $wsLabel${_loadingStats ? ' · loading…' : ''}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed:
                            (_running || _loadingStats) ? null : () => _runDiscovery(),
                        icon: _running
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : const Icon(Icons.explore),
                        label: Text(_running
                            ? 'Discovering…'
                            : 'Run Discovery ($activeThemeLabel)'),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 8),

            // Themes + filters
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Themes', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        FilterChip(
                          label: const Text('All 6'),
                          selected:
                              _selectedThemes.length == kDiscoverDomains.length,
                          onSelected: _running ? null : (_) => _selectAllThemes(),
                        ),
                        for (final d in kDiscoverDomains)
                          FilterChip(
                            label: Text(_seedStats?.domainCounts[d.slug] != null
                                ? '${d.title} (${_seedStats!.domainCounts[d.slug]})'
                                : d.title),
                            selected: _selectedThemes.contains(d.slug),
                            onSelected:
                                _running ? null : (_) => _toggleTheme(d.slug),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _DropdownField<int>(
                          label: 'Min length',
                          value: _minMinutes,
                          enabled: !_running,
                          items: const [
                            DropdownMenuItem(value: 20, child: Text('> 20 min')),
                            DropdownMenuItem(value: 30, child: Text('> 30 min')),
                            DropdownMenuItem(value: 10, child: Text('> 10 min')),
                            DropdownMenuItem(value: 0, child: Text('Any length')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _minMinutes = v);
                          },
                        ),
                        _DropdownField<int>(
                          label: 'Per theme',
                          value: _perTheme,
                          enabled: !_running,
                          items: const [
                            DropdownMenuItem(value: 5, child: Text('5 videos')),
                            DropdownMenuItem(value: 8, child: Text('8 videos')),
                            DropdownMenuItem(value: 10, child: Text('10 videos')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _perTheme = v);
                          },
                        ),
                        _DropdownField<int>(
                          label: 'Cap/book',
                          value: _maxPerBook,
                          enabled: !_running,
                          items: const [
                            DropdownMenuItem(value: 1, child: Text('Max 1')),
                            DropdownMenuItem(value: 2, child: Text('Max 2')),
                            DropdownMenuItem(value: 3, child: Text('Max 3')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _maxPerBook = v);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('Poll library channel RSS'),
                      value: _includeRss,
                      onChanged: _running
                          ? null
                          : (v) => setState(() => _includeRss = v),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 8),

            // Seed Inspector & Tuner
            Card(
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                title: Row(
                  children: [
                    const Expanded(
                      child: Text('Seed Inspector & Tuner'),
                    ),
                    if (overrideCount > 0)
                      Chip(
                        label: Text('$overrideCount custom'),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                subtitle: Text(
                  '$wsLabel ($activeThemeLabel)',
                  style: theme.textTheme.bodySmall,
                ),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Toggle books/channels or add custom queries, then run Discovery.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (overrideCount > 0)
                        TextButton(
                          onPressed: () =>
                              _persistOverrides(const DiscoverOverrides()),
                          child: const Text('Reset'),
                        ),
                    ],
                  ),
                  for (final slug in _selectedThemes)
                    _buildSeedThemeSection(slug, theme),
                ],
              ),
            ),

            if (_error != null) ...[
              const SizedBox(height: 8),
              Card(
                color: theme.colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _error!,
                    style:
                        TextStyle(color: theme.colorScheme.onErrorContainer),
                  ),
                ),
              ),
            ],

            if (_running) ...[
              const SizedBox(height: 12),
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Row(
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Harvesting zero-quota YouTube candidates and matching against your library graph nodes…',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            if (!_running && visibleGroups.isEmpty && _error == null) ...[
              const SizedBox(height: 24),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Tap "Run Discovery ($activeThemeLabel)" to generate YouTube recommendations seeded from $wsLabel.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],

            if (visibleGroups.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_lastSemantic != null)
                    Chip(
                      label: Text(_lastSemantic!
                          ? 'pgvector semantic match'
                          : 'keyword match'),
                      visualDensity: VisualDensity.compact,
                    ),
                  Text(
                    'Showing $totalShown videos for $activeThemeLabel'
                    '${_lastStats?.filtered != null ? ' (${_lastStats!.filtered} filtered · ${_lastStats!.queriesRun ?? 0} queries${(_lastStats!.rssPolledChannels ?? 0) > 0 ? ' · ${_lastStats!.rssPolledChannels} RSS' : ''})' : ''}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (_lastGeneratedAt != null)
                    Text(
                      'Updated ${_formatTimestamp(_lastGeneratedAt!)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              for (final group in visibleGroups) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          group.title,
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Chip(
                        label: Text('${group.items.length}'),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
                if (group.items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'No new videos matched your duration/book filters for this theme.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  for (final item in group.items) _buildVideoCard(item, theme),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSeedThemeSection(String slug, ThemeData theme) {
    final plan = _seedPlan[slug];
    final customList = _overrides.customQueries[slug] ?? const [];
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 8),
          Text(
            _domainTitle(slug),
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text('Books (${plan?.books.length ?? 0})',
              style: theme.textTheme.labelSmall),
          if (plan == null || plan.books.isEmpty)
            Text('none in this DB',
                style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant))
          else
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final b in plan.books)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      b.title.length > 34
                          ? '${b.title.substring(0, 34)}…'
                          : b.title,
                      style: TextStyle(
                        decoration: _overrides.excludedBooks.contains(b.id)
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    avatar: Icon(
                      _overrides.excludedBooks.contains(b.id)
                          ? Icons.add
                          : Icons.close,
                      size: 16,
                    ),
                    onPressed: () => _toggleExcludedBook(b.id),
                  ),
              ],
            ),
          if (plan != null && plan.channels.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Library Channels', style: theme.textTheme.labelSmall),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final ch in plan.channels)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      '${ch.name} (${ch.count})',
                      style: TextStyle(
                        decoration: _overrides.excludedChannels
                                .contains(ch.name.toLowerCase())
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    avatar: Icon(
                      _overrides.excludedChannels
                              .contains(ch.name.toLowerCase())
                          ? Icons.add
                          : Icons.close,
                      size: 16,
                    ),
                    onPressed: () => _toggleExcludedChannel(ch.name),
                  ),
              ],
            ),
          ],
          if (plan != null && plan.queries.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Active Queries (${plan.queries.length})',
                style: theme.textTheme.labelSmall),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final q in plan.queries)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('[${q.source}] ${q.q}',
                        style: theme.textTheme.bodySmall),
                  ),
              ],
            ),
          ],
          if (_selectedThemes.length == 1) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _customQueryCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Add custom seed query…',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onSubmitted: (_) => _addCustomQuery(slug),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: () => _addCustomQuery(slug),
                  child: const Text('+ Add'),
                ),
              ],
            ),
            if (customList.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final cq in customList)
                    InputChip(
                      label: Text('★ $cq'),
                      onDeleted: () => _removeCustomQuery(slug, cq),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildVideoCard(DiscoverVideoItem item, ThemeData theme) {
    final meta = [
      if (item.channel.isNotEmpty) item.channel,
      if (item.durationText != null && item.durationText!.isNotEmpty)
        item.durationText!,
      if (item.viewsText != null && item.viewsText!.isNotEmpty) item.viewsText!,
      if (item.publishedText != null && item.publishedText!.isNotEmpty)
        item.publishedText!,
      'score ${(item.score * 100).round()}%',
    ].join(' · ');

    final desc = item.description ?? '';
    final shortDesc = desc.length > 220 ? '${desc.substring(0, 220)}…' : desc;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => _openYouTube(item),
              child: Text(
                '${item.title} ↗',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              meta,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (item.discoverySource == 'rss' || item.isLibraryChannel) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  if (item.discoverySource == 'rss')
                    const Chip(
                      label: Text('channel RSS'),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (item.isLibraryChannel)
                    const Chip(
                      label: Text('library channel'),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
            if (shortDesc.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                shortDesc,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (item.matchedNodes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final n in item.matchedNodes)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        n.source != null && n.source!.isNotEmpty
                            ? '${n.title} · ${_shortSource(n.source!)}'
                            : n.title,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _openYouTube(item),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('Watch'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _copyUrl(item),
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copy URL'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => _addToVideos(item),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add to Videos'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _shortSource(String s) {
    final beforeParen = s.split('(').first.trim();
    return beforeParen.length > 32
        ? '${beforeParen.substring(0, 32)}…'
        : beforeParen;
  }

  String _formatTimestamp(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} $hh:$mm';
  }
}

class _DropdownField<T> extends StatelessWidget {
  final String label;
  final T value;
  final bool enabled;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  const _DropdownField({
    required this.label,
    required this.value,
    required this.enabled,
    required this.items,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label: ', style: Theme.of(context).textTheme.bodySmall),
        DropdownButton<T>(
          value: value,
          isDense: true,
          items: items,
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}
