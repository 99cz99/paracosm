import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;

import '../db/database.dart';
import '../network/llm/llm_provider.dart';
import '../network/llm/provider_config.dart';
import '../network/llm/provider_factory.dart';

/// Semantic recall using the conversation provider's embedding model.
class VectorStore {
  VectorStore(this._db, LlmProviderConfig config, {LlmProvider? provider})
    : _provider = provider ?? buildLlmProvider(config),
      _kind =
          'message:${jsonEncode([config.id, config.type.name, config.baseUrl, config.embeddingModel])}';

  final AppDatabase _db;
  final LlmProvider _provider;
  final String _kind;

  /// Key identifying the provider + embedding model space for stored vectors.
  String get kind => _kind;

  /// Embeds [text] into a vector, or returns null when unavailable / on failure.
  Future<List<double>?> embed(String text) async {
    if (!_provider.supportsEmbeddings) return null;
    try {
      return await _provider.embed(text);
    } catch (_) {
      return null;
    }
  }

  /// Embeds and stores [text] under a stable [id] (dedup key). Skips when the
  /// id is already present, so re-running never re-embeds the same text.
  Future<void> upsert({
    required Message message,
    required Session session,
    required int revision,
  }) async {
    if (_db.dataRevision != revision) return;
    final existing = await _db.getMemoryVector(message.id);
    if (existing?.kind == _kind && existing?.content == message.content) return;
    final vector = await embed(message.content);
    if (vector == null) return;
    await _db.transaction(() async {
      final live = await _db.getMessage(message.id);
      if (live == null ||
          !live.visibleToAi ||
          live.content != message.content ||
          _db.dataRevision != revision) {
        return;
      }
      await _db.upsertMemoryVector(
        MemoryVectorsCompanion.insert(
          id: message.id,
          characterId: Value(session.characterId),
          worldId: Value(session.worldId ?? ''),
          kind: _kind,
          content: message.content,
          embeddingJson: jsonEncode(vector),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    });
  }

  /// Returns the top-K vectors most similar to [query] within the scope,
  /// sorted by descending cosine similarity and filtered by [minScore].
  Future<List<MemoryVector>> search(
    String query, {
    required Session session,
    required Map<String, String> candidates,
    int topK = 3,
    double minScore = 0.0,
  }) async {
    if (candidates.isEmpty || topK <= 0) return const [];
    final rows = (await _db.getMemoryVectors(
      session.characterId,
      session.worldId ?? '',
      _kind,
    )).where((row) => candidates[row.id] == row.content).toList();
    if (rows.isEmpty) return const [];
    final q = await embed(query);
    if (q == null || q.isEmpty) return const [];
    final scored = <({MemoryVector row, double score})>[];
    for (final row in rows) {
      final v = _decode(row.embeddingJson);
      if (v.length != q.length) continue;
      final score = cosineSimilarity(q, v);
      if (score < minScore) continue;
      scored.add((row: row, score: score));
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    final hits = <MemoryVector>[];
    for (final hit in scored) {
      final live = await _db.getMessage(hit.row.id);
      if (live == null ||
          !live.visibleToAi ||
          live.content != hit.row.content) {
        continue;
      }
      hits.add(hit.row);
      if (hits.length == topK) break;
    }
    return hits;
  }

  static List<double> _decode(String json) {
    try {
      final d = jsonDecode(json);
      if (d is List) return d.map((e) => (e as num).toDouble()).toList();
    } catch (_) {}
    return const [];
  }

  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.length != b.length) return 0;
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    if (na == 0 || nb == 0) return 0;
    return dot / (math.sqrt(na) * math.sqrt(nb));
  }
}
