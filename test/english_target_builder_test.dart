import 'dart:convert';
import 'dart:io';

import 'package:flutter_pronunciada/flutter_pronunciada.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ipaToSyllables', () {
    test('converts English IPA to valid pronunciada-target syllables', () {
      for (final ipa in ['ˈæpəl', 'bɑːθ', 'ˈwɔːtə(r)', 'ɪɡˈzɑːmpl', 'tʃeə']) {
        final syls = ipaToSyllables(ipa);
        expect(syls, isNotEmpty, reason: 'ipa=$ipa');
        for (final s in syls) {
          final phones = (s['phones'] as List).cast<Map<String, dynamic>>();
          expect(phones, isNotEmpty);
          final nuclei = phones.where((p) => p['nucleus'] == true).length;
          expect(nuclei, 1, reason: 'ipa=$ipa syl=$s');
          for (final p in phones) {
            expect(isValidZipaPhone(p['ipa'] as String), isTrue);
          }
        }
      }
    });

    test('converts optional (r) into alts', () {
      final syls = ipaToSyllables('ˈwɔːtə(r)');
      final allPhones = syls
          .expand((s) => (s['phones'] as List).cast<Map<String, dynamic>>())
          .toList();
      final rPhone = allPhones.firstWhere(
        (p) => p['ipa'] == 'ɹ',
        orElse: () => <String, dynamic>{},
      );
      expect(rPhone, isNotEmpty);
      expect(rPhone['alts'], isNotNull);
    });

    test('repair target keeps 2 syllables and display ipa with model-recognizable alts', () {
      final syls = ipaToSyllables('rɪˈpeə');
      expect(syls, hasLength(2));
      final s2Phones =
          (syls[1]['phones'] as List).cast<Map<String, dynamic>>();
      expect(s2Phones.map((p) => p['ipa']), ['p', 'eə']);
      expect(s2Phones.last['nucleus'], isTrue);
      final alts = (s2Phones.last['alts'] as List).cast<List<Object?>>();
      expect(alts.map((a) => a[0]).toList(), ['ɛə', 'ɛɹ']);
      for (final alt in alts) {
        expect((alt[1] as double), closeTo(-0.693147, 1e-5));
      }
    });

    test('attaches equal-codepoint-length alts to centering/GOAT diphthongs', () {
      for (final entry in {
        'rɪˈpeə': ('eə', ['ɛə', 'ɛɹ']),
        'peə': ('eə', ['ɛə', 'ɛɹ']),
        'ˈvɛə': ('ɛə', ['eə', 'ɛɹ']),
        'hɪə': ('ɪə', ['iə', 'ɪɹ']),
        'tjʊə': ('ʊə', ['uə', 'ʊɹ']),
        'ɡəʊ': ('əʊ', ['oʊ']),
        'bed': ('e', ['ɛ']),
        'dɒg': ('ɒ', ['ɔ', 'ɑ']),
        'bʌs': ('ʌ', ['ə']),
      }.entries) {
        final syls = ipaToSyllables(entry.key);
        final phones = syls
            .expand((s) => (s['phones'] as List).cast<Map<String, dynamic>>())
            .toList();
        final targetPhone = phones.firstWhere(
          (p) => p['ipa'] == entry.value.$1,
          orElse: () =>
              throw StateError('missing ${entry.value.$1} in ${entry.key}'),
        );
        final alts = (targetPhone['alts'] as List).cast<List<Object?>>();
        expect(alts.map((a) => a[0]).toList(), entry.value.$2,
            reason: 'ipa=${entry.key}');
        for (final alt in alts) {
          final code = alt[0] as String;
          expect(code.runes.length, entry.value.$1.runes.length);
          expect(alt[1], isNegative);
        }
      }
    });
    test('short vowel alts keep 1 codepoint matching the display ipa', () {
      for (final entry in {
        'ˈbɛd'.replaceAll('ɛ', 'e'): ('e', ['ɛ']),
        'dɒɡ': ('ɒ', ['ɔ', 'ɑ']),
        'kʌp': ('ʌ', ['ə']),
      }.entries) {
        final syls = ipaToSyllables(entry.key);
        final phones = syls
            .expand((s) => (s['phones'] as List).cast<Map<String, dynamic>>())
            .toList();
        final targetPhone = phones.firstWhere(
          (p) => p['ipa'] == entry.value.$1,
          orElse: () => throw StateError('missing ${entry.value.$1}'),
        );
        final alts = (targetPhone['alts'] as List).cast<List<Object?>>();
        expect(alts.map((a) => a[0]).toList(), entry.value.$2);
        for (final alt in alts) {
          expect((alt[0] as String).runes.length, 1);
        }
      }
    });
  });

  group('EnglishTargetBuilder', () {
    test('accepts English words and rejects non-ASCII prompts', () {
      final builder = EnglishTargetBuilder();
      expect(builder.isSupportedEnglishWord('apple'), isTrue);
      expect(builder.isSupportedEnglishWord('ice cream'), isTrue);
      expect(builder.isSupportedEnglishWord('你好'), isFalse);
      expect(builder.isSupportedEnglishWord('123'), isFalse);
    });

    test('uses en-GB and en-US accents as mutual alternatives', () {
      final builder = EnglishTargetBuilder();
      final uk = builder.buildTarget(
        'bath',
        phoneticUk: 'bɑːθ',
        phoneticUs: 'bæθ',
        accent: 'en-GB',
      )!;
      final ukWord = (uk['words'] as List).single as Map<String, dynamic>;
      final ukPrimary = ((ukWord['syllables'] as List).single['phones'] as List)
          .map((p) => p['ipa'])
          .toList();
      expect(ukPrimary, contains('ɑ'));
      expect(ukWord['alternatives'], isNotEmpty);

      final us = builder.buildTarget(
        'bath',
        phoneticUk: 'bɑːθ',
        phoneticUs: 'bæθ',
        accent: 'en-US',
      )!;
      final usWord = (us['words'] as List).single as Map<String, dynamic>;
      final usPrimary = ((usWord['syllables'] as List).single['phones'] as List)
          .map((p) => p['ipa'])
          .toList();
      expect(usPrimary, contains('æ'));
      expect(usWord['alternatives'], isNotEmpty);
    });

    test('invokes custom ipaNormalizer for en-GB', () {
      final builder = EnglishTargetBuilder(
        ipaNormalizer: (word, raw) => word == 'bath' ? 'bɑːθ' : raw,
      );
      final target = builder.buildTarget(
        'bath',
        phoneticUk: 'dirty',
        accent: 'en-GB',
      )!;
      final w0 = (target['words'] as List).single as Map<String, dynamic>;
      final phones = ((w0['syllables'] as List).single['phones'] as List)
          .map((p) => p['ipa'])
          .toList();
      expect(phones, contains('ɑ'));
      expect(phones, contains('θ'));
    });

    test('loads gzipped JSON lexicon', () async {
      final tmpDir = await Directory.systemTemp.createTemp('pron_lex_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final lexFile = File('${tmpDir.path}/pronunciada-en-lexicon.json.gz');
      final raw = jsonEncode({
        'apple': [
          {
            'stress': 1,
            'phones': [
              {'ipa': 'æ', 'nucleus': true},
              {'ipa': 'p'},
            ],
          },
          {
            'phones': [
              {'ipa': 'ə', 'nucleus': true},
              {'ipa': 'l'},
            ],
          },
        ],
      });
      await lexFile.writeAsBytes(gzip.encode(utf8.encode(raw)));

      final builder = EnglishTargetBuilder();
      await builder.ensureLoaded(lexFile);
      expect(builder.isLexiconLoaded, isTrue);
      final target = builder.buildTarget('apple', accent: 'en-US')!;
      final w0 = (target['words'] as List).single as Map<String, dynamic>;
      expect(w0['uncertain'], isNull);
      expect((w0['syllables'] as List).length, 2);
    });

    test(
      'en-GB honors explicit phoneticUs before falling back to US lexicon',
      () {
        final builder = EnglishTargetBuilder()
          ..loadFromMap({
            'cafe': [
              {
                'phones': [
                  {'ipa': 'k'},
                  {'ipa': 'ə', 'nucleus': true},
                ],
              },
              {
                'stress': 1,
                'phones': [
                  {'ipa': 'f'},
                  {'ipa': 'eɪ', 'nucleus': true},
                ],
              },
            ],
          });
        final target = builder.buildTarget(
          'cafe',
          phoneticUk: null,
          phoneticUs: 'kɑːˈfeɪ',
          accent: 'en-GB',
        )!;
        final w0 = (target['words'] as List).single as Map<String, dynamic>;
        final syls = (w0['syllables'] as List).cast<Map<String, dynamic>>();
        expect(syls.length, 2);
        final firstPhones = (syls[0]['phones'] as List)
            .map((p) => p['ipa'])
            .toList();
        expect(firstPhones, ['k', 'ɑ']);
        expect(w0['alternatives'], isNotEmpty);
      },
    );

    test(
      'en-GB keeps single-word phoneticUk containing spaces or hyphens',
      () {
        final builder = EnglishTargetBuilder()
          ..loadFromMap({
            'cafe': [
              {
                'phones': [
                  {'ipa': 'k'},
                  {'ipa': 'ə', 'nucleus': true},
                ],
              },
              {
                'stress': 1,
                'phones': [
                  {'ipa': 'f'},
                  {'ipa': 'eɪ', 'nucleus': true},
                ],
              },
            ],
          });
        final target = builder.buildTarget(
          'cafe',
          phoneticUk: 'kɑː ˈfeɪ',
          accent: 'en-GB',
        )!;
        final w0 = (target['words'] as List).single as Map<String, dynamic>;
        final firstPhones =
            ((w0['syllables'] as List).first['phones'] as List)
                .map((p) => p['ipa'])
                .toList();
        expect(firstPhones, ['k', 'ɑ']);
      },
    );

    test('en-GB preserves unbroken phoneticUk for hyphenated words', () {
      final builder = EnglishTargetBuilder()
        ..loadFromMap({
          'half': [
            {
              'stress': 1,
              'phones': [
                {'ipa': 'h'},
                {'ipa': 'æ', 'nucleus': true},
                {'ipa': 'f'},
              ],
            },
          ],
          'price': [
            {
              'stress': 1,
              'phones': [
                {'ipa': 'p'},
                {'ipa': 'ɹ'},
                {'ipa': 'aɪ', 'nucleus': true},
                {'ipa': 's'},
              ],
            },
          ],
        });
      final target = builder.buildTarget(
        'half-price',
        phoneticUk: 'ˌhɑːfˈpraɪs',
        accent: 'en-GB',
      )!;
      final w0 = (target['words'] as List).single as Map<String, dynamic>;
      expect(w0['text'], 'half-price');
      expect(w0['char_span'], [0, 'half-price'.length]);
      final phones = (w0['syllables'] as List)
          .expand((s) => (s['phones'] as List).cast<Map<String, dynamic>>())
          .map((p) => p['ipa'])
          .toList();
      expect(phones, contains('ɑ'));
      expect(phones, isNot(contains('æ')));
    });

    test('keeps accented Latin word token intact for café', () {
      final builder = EnglishTargetBuilder();
      final target = builder.buildTarget(
        'café',
        phoneticUk: 'ˈkæfeɪ',
        accent: 'en-GB',
      )!;
      final w0 = (target['words'] as List).single as Map<String, dynamic>;
      expect(w0['text'], 'café');
      expect(w0['char_span'], [0, 4]);
      final syls = (w0['syllables'] as List).cast<Map<String, dynamic>>();
      expect(syls.length, 2);
      expect(
        (syls[0]['phones'] as List).map((p) => p['ipa']).toList(),
        ['k', 'æ'],
      );
      expect(
        (syls[1]['phones'] as List).map((p) => p['ipa']).toList(),
        ['f', 'eɪ'],
      );
    });
  });
}
