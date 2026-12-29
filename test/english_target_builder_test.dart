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
  });
}
