import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/import/st_card_parser.dart';
import 'package:paracosm/core/import/character_exporter.dart';

void main() {
  test('standard V3 data.assets survives import, edit and export', () {
    final uri = 'data:image/png;base64,${base64Encode([1, 2, 3])}';
    final parsed = StCardParser().parseMap({
      'spec': 'chara_card_v3', 'spec_version': '3.0',
      'data': {'name': 'Asset', 'assets': [
        {'type': 'icon', 'name': 'main', 'uri': uri, 'ext': 'png'},
        {'type': 'emotion', 'name': 'happy', 'uri': uri, 'ext': 'png'},
      ]},
    });
    expect(parsed.avatarBytes, [1, 2, 3]);
    expect(parsed.gallery.single.name, 'happy');
    final exported = CharacterExporter().exportToJson(name: 'Edited', core: parsed.core);
    final restored = StCardParser().parse(exported);
    expect(restored.name, 'Edited');
    expect(restored.avatarBytes, [1, 2, 3]);
    expect(restored.gallery.single.bytes, [1, 2, 3]);
  });
  test('parses V3 assets: icon → avatar, emotion → gallery', () {
    final iconB64 = base64.encode([1, 2, 3, 4]);
    final happyB64 = base64.encode([5, 6, 7, 8]);
    final card = jsonEncode({
      'data': {'name': '宁宁', 'description': 'd'},
      'assets': [
        {
          'type': 'icon',
          'uri': 'data:image/png;base64,$iconB64',
          'name': 'icon',
          'ext': 'png',
        },
        {
          'type': 'emotion',
          'uri': 'data:image/png;base64,$happyB64',
          'name': 'happy',
          'ext': 'png',
        },
      ],
    });
    final imported = StCardParser().parse(card);
    expect(imported.avatarBytes, [1, 2, 3, 4]);
    expect(imported.gallery.single.name, 'happy');
    expect(imported.gallery.single.bytes, [5, 6, 7, 8]);
  });

  test('falls back to base64 image field for avatar', () {
    final b64 = base64.encode([9, 9, 9]);
    final card = jsonEncode({
      'data': {'name': '宁宁', 'image': b64},
    });
    final imported = StCardParser().parse(card);
    expect(imported.avatarBytes, [9, 9, 9]);
    expect(imported.gallery, isEmpty);
  });

  test('background assets go into the gallery too', () {
    final bgB64 = base64.encode([1, 1, 1]);
    final card = jsonEncode({
      'data': {'name': '宁宁'},
      'assets': [
        {
          'type': 'background',
          'uri': 'data:image/png;base64,$bgB64',
          'name': '教室',
          'ext': 'png',
        },
      ],
    });
    final imported = StCardParser().parse(card);
    expect(imported.gallery.single.name, '教室');
  });

  test('parses risuai additionalAssets into gallery', () {
    final imgB64 = base64.encode([7, 8, 9]);
    final card = jsonEncode({
      'data': {
        'name': 'Aria',
        'extensions': {
          'risuai': {
            'additionalAssets': [
              ['Aria/admiration', imgB64, 'webp'],
            ],
          },
        },
      },
    });
    final imported = StCardParser().parse(card);
    expect(imported.gallery.single.name, 'Aria/admiration');
    expect(imported.gallery.single.bytes, [7, 8, 9]);
  });
}
