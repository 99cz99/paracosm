import 'dart:convert';

/// Exports a character (core persona + optional world book) to a SillyTavern
/// character card JSON string, retaining the imported format envelope.
class CharacterExporter {
  String exportToJson({
    required String name,
    required Map<String, dynamic> core,
    Map<String, dynamic>? worldbook,
    List<String> tags = const [],
  }) {
    final data = <String, dynamic>{
      ...core,
      'name': name,
      'tags': tags,
      'character_book': ?worldbook,
    };
    // `affinity` / `state_schema` are app-internal skill state, not
    // SillyTavern persona fields.
    data.remove('affinity');
    data.remove('state_schema');
    data.remove('greetings_zh');
    final format = data.remove('_mj_card_format');
    // `regex_scripts` is a SillyTavern field that lives under `extensions`
    // (not top-level); move it back so HTML/regex cards round-trip on export.
    final regexScripts = data.remove('regex_scripts');
    if (regexScripts is List) {
      final existing = data['extensions'];
      final extensions = existing is Map<String, dynamic>
          ? Map<String, dynamic>.from(existing)
          : <String, dynamic>{};
      if (regexScripts.isNotEmpty) {
        extensions['regex_scripts'] = regexScripts;
        data['extensions'] = extensions;
      } else if (extensions.containsKey('regex_scripts')) {
        extensions.remove('regex_scripts');
        data['extensions'] = extensions;
      }
    }
    if (format is Map && format['wrapped'] == false) return jsonEncode(data);
    final v3 = format is Map && format['spec'] == 'chara_card_v3';
    final envelope = format is Map && format['envelope'] is Map
        ? Map<String, dynamic>.from(format['envelope'] as Map)
        : <String, dynamic>{};
    for (final mirror in const [
      'name',
      'description',
      'personality',
      'scenario',
      'first_mes',
      'mes_example',
      'tags',
    ]) {
      if (envelope.containsKey(mirror) && data.containsKey(mirror)) {
        envelope[mirror] = data[mirror];
      }
    }
    return jsonEncode({
      ...envelope,
      'spec': format is Map && format['spec'] is String ? format['spec'] : (v3 ? 'chara_card_v3' : 'chara_card_v2'),
      'spec_version': format is Map && format['spec_version'] is String ? format['spec_version'] : (v3 ? '3.0' : '2.0'),
      'data': data,
    });
  }
}
