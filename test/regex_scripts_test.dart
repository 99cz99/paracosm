import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/import/regex_script.dart';
import 'package:paracosm/core/utils/regex_scripts.dart';

void main() {
  test('ST captures expand once, with match, named groups and trimming', () {
    expect(applyRegexScripts([
      {'findRegex': r'/(?<word>a)(\$1)/',
       'replaceString': r'$2|$<word>|{{MATCH}}|$99|$&|$$',
       'trimStrings': ['a']},
    ], r'a$1'), r'$1||$1||$&|$$');
  });
  test('combined prompt and markdown flags apply in both stages', () {
    final scripts = [
      {'findRegex': '/a/g', 'replaceString': 'b',
       'promptOnly': true, 'markdownOnly': true},
    ];
    expect(applyRegexScripts(scripts, 'a'), 'b');
    expect(applyPromptRegexScripts(scripts, 'a'), 'b');
  });
  test('slash patterns respect the global flag', () {
    expect(applyRegexScripts([
      {'findRegex': '/a/', 'replaceString': 'b'},
    ], 'aa'), 'ba');
    expect(applyRegexScripts([
      {'findRegex': '/a/g', 'replaceString': 'b'},
    ], 'aa'), 'bb');
  });
  test('applies a JS regex script with \$1 backreference', () {
    final scripts = [
      {
        'findRegex': r'/<CG([\s\S]*?)>/gs',
        'replaceString': '<img src="https://x.test/\$1.png">',
      },
    ];
    final out = applyRegexScripts(scripts, 'text <CGabc123> end');
    expect(out, 'text <img src="https://x.test/abc123.png"> end');
  });

  test('skips an invalid regex', () {
    final scripts = [
      {'findRegex': '/[/g', 'replaceString': 'X'},
    ];
    expect(applyRegexScripts(scripts, 'abc'), 'abc');
  });

  test('treats a bare value as a regex pattern', () {
    final scripts = [
      {'findRegex': r'\[QQ\]', 'replaceString': '微信'},
    ];
    expect(applyRegexScripts(scripts, 'a[QQ]b'), 'a微信b');
  });

  test('handles a bare value with no metacharacters', () {
    final scripts = [
      {'findRegex': '<Gal>', 'replaceString': 'START'},
    ];
    expect(applyRegexScripts(scripts, 'a<Gal>b'), 'aSTARTb');
  });

  test('skips a promptOnly script (must not delete display content)', () {
    final scripts = [
      {
        'findRegex': r'/<TTL>[\s\S]*?<\/TTL>/gm',
        'replaceString': '',
        'promptOnly': true,
      },
      {'findRegex': r'\[QQ\]', 'replaceString': '微信面板'},
    ];
    // The <TTL> block must survive (its wrapped panels are for display), and
    // the [QQ] inside it must still be replaced.
    expect(
      applyRegexScripts(scripts, '<TTL>\n[QQ]\n</TTL>'),
      '<TTL>\n微信面板\n</TTL>',
    );
  });

  test('skips a disabled script', () {
    final scripts = [
      {'findRegex': r'\[QQ\]', 'replaceString': 'X', 'disabled': true},
    ];
    expect(applyRegexScripts(scripts, 'a[QQ]b'), 'a[QQ]b');
  });

  test('prompt-side script strips <TTL> only at/after minDepth', () {
    final scripts = [
      {
        'findRegex': r'/<TTL>[\s\S]*?<\/TTL>/gm',
        'replaceString': '',
        'promptOnly': true,
        'placement': [2],
        'minDepth': 4,
      },
    ];
    expect(
      applyPromptRegexScripts(scripts, '<TTL>panel</TTL>',
          role: 'assistant', depth: 3),
      '<TTL>panel</TTL>',
    );
    expect(
      applyPromptRegexScripts(scripts, '<TTL>panel</TTL>',
          role: 'assistant', depth: 4),
      '',
    );
  });

  test('prompt-side script honors placement (AI-only skips user)', () {
    final scripts = [
      {
        'findRegex': r'/<TTL>[\s\S]*?<\/TTL>/gm',
        'replaceString': '',
        'promptOnly': true,
        'placement': [2],
      },
    ];
    expect(applyPromptRegexScripts(scripts, '<TTL>x</TTL>', role: 'user'),
        '<TTL>x</TTL>');
  });

  test('display-side script honors placement (AI-only skips user)', () {
    final scripts = [
      {
        'findRegex': r'/<WX>[\s\S]*?<\/WX>/gm',
        'replaceString': '',
        'placement': [2],
      },
    ];
    expect(applyRegexScripts(scripts, '<WX>hi</WX>', role: 'assistant'), '');
    expect(
        applyRegexScripts(scripts, '<WX>hi</WX>', role: 'user'), '<WX>hi</WX>');
  });

  test('display-side script honors minDepth (only clears old messages)', () {
    final scripts = [
      {
        'findRegex': r'/<WX>[\s\S]*?<\/WX>/gm',
        'replaceString': '',
        'placement': [2],
        'minDepth': 4,
      },
    ];
    // Recent messages (depth < 4) keep their WeChat text; older ones are cut.
    expect(
      applyRegexScripts(scripts, '<WX>hi</WX>', role: 'assistant', depth: 3),
      '<WX>hi</WX>',
    );
    expect(
      applyRegexScripts(scripts, '<WX>hi</WX>', role: 'assistant', depth: 4),
      '',
    );
  });

  test('{{match}} followed by digits is not misparsed as a capture group', () {
    final scripts = [
      {
        'findRegex': '/(hi)/g',
        'replaceString': '[{{match}}1|{{match}}00]',
        'markdownOnly': true,
      },
    ];
    expect(applyRegexScripts(scripts, 'hi'), '[hi1|hi00]');
  });

  test('dual-mode script (neither markdownOnly nor promptOnly) runs in both stages', () {
    final scripts = [
      {'findRegex': '/foo/g', 'replaceString': 'bar'},
    ];
    expect(applyRegexScripts(scripts, 'foo'), 'bar');
    expect(applyPromptRegexScripts(scripts, 'foo'), 'bar');
  });

  test('substituteRegex expands {{char}}/{{user}} raw (1) and escaped (2)', () {
    final rawScripts = [
      {
        'findRegex': '/{{char}}/g',
        'replaceString': 'HERO',
        'substituteRegex': 1,
      },
    ];
    expect(
      applyRegexScripts(rawScripts, 'A+B said hi', charName: 'A+B'),
      'A+B said hi', // raw A+B matches "AAB", not literal "A+B"
    );
    expect(
      applyRegexScripts(rawScripts, 'AB said hi', charName: 'A+B'),
      'HERO said hi',
    );

    final escapedScripts = [
      {
        'findRegex': '/{{char}}|{{user}}/g',
        'replaceString': 'X',
        'substituteRegex': 2,
      },
    ];
    expect(
      applyPromptRegexScripts(
        escapedScripts,
        'A+B met [U]',
        charName: 'A+B',
        userName: '[U]',
      ),
      'X met X',
    );
  });

  test('parseRegexScriptImport validates findRegex and supports wrapper', () {
    // Rejects arbitrary JSON without findRegex.
    expect(
      parseRegexScriptImport(jsonEncode({'name': 'not a regex', 'content': 'x'})),
      isEmpty,
    );
    // Rejects empty findRegex.
    expect(
      parseRegexScriptImport(jsonEncode({'scriptName': 'empty', 'findRegex': '  '})),
      isEmpty,
    );
    // Accepts single valid script.
    final single = parseRegexScriptImport(jsonEncode({
      'scriptName': 'clean',
      'findRegex': '/a/g',
      'replaceString': 'b',
    }));
    expect(single, hasLength(1));
    // Accepts {regex_scripts: [...]} wrapper and filters invalid entries.
    final wrapped = parseRegexScriptImport(jsonEncode({
      'regex_scripts': [
        {'scriptName': 'ok', 'findRegex': '/x/g', 'replaceString': 'y'},
        {'scriptName': 'bad', 'findRegex': ''},
      ],
    }));
    expect(wrapped, hasLength(1));
    expect(wrapped.first['scriptName'], 'ok');
  });
}
