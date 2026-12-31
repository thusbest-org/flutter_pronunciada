import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// 在后台 Isolate 内同步读取并解析 gzip 音素词典，避免阻塞主线程起播。
Map<String, List<Map<String, dynamic>>>? _decodeLexiconFileSync(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  final compressed = file.readAsBytesSync();
  final decodedBytes = gzip.decode(compressed);
  final raw = jsonDecode(utf8.decode(decodedBytes));
  if (raw is! Map) return null;
  final table = <String, List<Map<String, dynamic>>>{};
  raw.forEach((k, v) {
    if (k is String && v is List) {
      final syls = <Map<String, dynamic>>[];
      for (final item in v) {
        if (item is Map<String, dynamic>) {
          syls.add(item);
        } else if (item is Map) {
          syls.add(item.cast<String, dynamic>());
        }
      }
      if (syls.isNotEmpty) {
        table[k.toLowerCase()] = syls;
      }
    }
  });
  return table;
}

/// 可选的音标归一化回调（例如将旧式 Jones 音标转为现代英式 IPA）。
typedef IpaNormalizer = String? Function(String spelling, String rawIpa);

/// 离线英语 `pronunciada-target` v1 JSON 生成器。
///
/// 主路径：查表（在线下载的 `pronunciada-en-lexicon.json.gz`，源自 CMUdict / Pronunciada）。
/// 兜底路径：纯 Dart 移植 `pronunciada/text/generic.py` 的 IPA → 音节转换规则，
/// 使用可选的 [phoneticUk] / [phoneticUs]（支持英美双口音互为备选读法）。
class EnglishTargetBuilder {
  EnglishTargetBuilder({this.ipaNormalizer});

  final IpaNormalizer? ipaNormalizer;

  Map<String, List<Map<String, dynamic>>>? _lexicon;
  String? _loadedPath;
  Future<void>? _loading;

  bool get isLexiconLoaded => _lexicon != null;
  int get lexiconSize => _lexicon?.length ?? 0;

  /// 判断单词是否包含英文字母（当前仅对英语单词启用评分）。
  bool isSupportedEnglishWord(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    return RegExp(r'[A-Za-z]').hasMatch(trimmed);
  }

  /// 懒加载紧凑英语音素词典（gzip JSON）。文件不存在时静默保持 IPA 兜底模式。
  Future<void> ensureLoaded(File lexiconFile) async {
    if (_lexicon != null && _loadedPath == lexiconFile.path) return;
    final running = _loading;
    if (running != null && _loadedPath == lexiconFile.path) {
      await running;
      return;
    }
    _loadedPath = lexiconFile.path;
    final f = _load(lexiconFile);
    _loading = f;
    try {
      await f;
    } finally {
      if (identical(_loading, f)) _loading = null;
    }
  }

  Future<void> _load(File lexiconFile) async {
    try {
      if (!await lexiconFile.exists()) return;
      final path = lexiconFile.path;
      final table = await Isolate.run(() => _decodeLexiconFileSync(path));
      if (table == null) return;
      _lexicon = table;
    } catch (e) {
      debugPrint('english pronunciation lexicon load failed: $e');
    }
  }

  /// 直接注入内存词典（单元测试用）。
  @visibleForTesting
  void loadFromMap(Map<String, List<Map<String, dynamic>>> table) {
    _lexicon = {for (final e in table.entries) e.key.toLowerCase(): e.value};
  }

  /// 为 [word] 生成符合 `pronunciada-target` v1 规范的 JSON 对象。
  ///
  /// - 按 [accent]（`en-GB` / `en-US`）将当前口音读法作为主序列；
  /// - 另一口音若与主序列不同，放入 `alternatives` 由引擎择优，避免英/美标准读音被误判。
  Map<String, dynamic>? buildTarget(
    String word, {
    String? phoneticUk,
    String? phoneticUs,
    String accent = 'en-GB',
  }) {
    final text = word.trim();
    if (!isSupportedEnglishWord(text)) return null;

    final tokens = _splitWordTokens(text);
    if (tokens.isEmpty) return null;

    final ukFull = _parseWordPhonetic(
      text,
      phoneticUk,
      accent: 'en-GB',
      expectedTokens: tokens.length,
    );
    final usFull = _parseWordPhonetic(
      text,
      phoneticUs,
      accent: 'en-US',
      expectedTokens: tokens.length,
    );
    final wordsJson = <Map<String, dynamic>>[];

    // 连字符复合词（无空白、如 `half-price`）常在词表中只有一条连续音标（`ˌhɑːfˈpraɪs`），
    // 按分词长度匹配会整条丢弃并误落回美式词典；此处按整词单条音标保留。
    if (!text.contains(RegExp(r'\s')) && tokens.length > 1) {
      final ukSingle = _parseWordPhonetic(
        text,
        phoneticUk,
        accent: 'en-GB',
        expectedTokens: 1,
      );
      final usSingle = _parseWordPhonetic(
        text,
        phoneticUs,
        accent: 'en-US',
        expectedTokens: 1,
      );
      final ukSingleSyls = ukSingle.length == 1 ? ukSingle.single : null;
      final usSingleSyls = usSingle.length == 1 ? usSingle.single : null;
      final preferredHasPerToken = accent == 'en-GB'
          ? ukFull.length == tokens.length
          : usFull.length == tokens.length;
      final preferredHasSingle = accent == 'en-GB'
          ? ukSingleSyls != null
          : (usSingleSyls != null || ukSingleSyls != null);
      if (!preferredHasPerToken && preferredHasSingle) {
        final lexCombined = <Map<String, dynamic>>[];
        var allFound = true;
        for (final tok in tokens) {
          final cleanKey = tok.text.toLowerCase().replaceAll(
            RegExp(r"^'+|'+$"),
            '',
          );
          final found = _lookupLexicon(cleanKey);
          if (found == null || found.isEmpty) {
            allFound = false;
            break;
          }
          lexCombined.addAll(found);
        }
        final lexSyls = allFound && lexCombined.isNotEmpty ? lexCombined : null;

        List<Map<String, dynamic>>? primary;
        final alternatives = <List<Map<String, dynamic>>>[];
        void addAlt(List<Map<String, dynamic>>? candidate) {
          if (candidate == null || candidate.isEmpty) return;
          if (primary == null) {
            primary = candidate;
            return;
          }
          final sig = _syllablesSignature(candidate);
          if (sig == _syllablesSignature(primary!)) return;
          if (alternatives.any((a) => _syllablesSignature(a) == sig)) return;
          alternatives.add(candidate);
        }

        if (accent == 'en-GB') {
          addAlt(ukSingleSyls);
          addAlt(usSingleSyls);
          addAlt(lexSyls);
        } else {
          addAlt(usSingleSyls);
          addAlt(lexSyls);
          addAlt(ukSingleSyls);
        }

        if (primary != null && primary!.isNotEmpty) {
          return {
            'format': 'pronunciada-target',
            'version': 1,
            'lang': 'en',
            'text': text,
            'words': [
              {
                'text': text,
                'char_span': [0, text.length],
                'syllables': primary,
                if (alternatives.isNotEmpty) 'alternatives': alternatives,
              },
            ],
          };
        }
      }
    }

    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      final cleanKey = tok.text.toLowerCase().replaceAll(
        RegExp(r"^'+|'+$"),
        '',
      );
      final lexSyls = _lookupLexicon(cleanKey);

      final ukSyls = ukFull.length == tokens.length ? ukFull[i] : null;
      final explicitUsSyls = usFull.length == tokens.length ? usFull[i] : null;

      List<Map<String, dynamic>>? primary;
      final alternatives = <List<Map<String, dynamic>>>[];
      var uncertain = false;

      void addAlt(List<Map<String, dynamic>>? candidate) {
        if (candidate == null || candidate.isEmpty) return;
        if (primary == null) {
          primary = candidate;
          return;
        }
        final sig = _syllablesSignature(candidate);
        if (sig == _syllablesSignature(primary!)) return;
        if (alternatives.any((a) => _syllablesSignature(a) == sig)) return;
        alternatives.add(candidate);
      }

      if (accent == 'en-GB') {
        addAlt(ukSyls);
        addAlt(explicitUsSyls);
        addAlt(lexSyls);
      } else {
        addAlt(explicitUsSyls);
        addAlt(lexSyls);
        addAlt(ukSyls);
      }

      if (primary == null || primary!.isEmpty) {
        primary = _fallbackGraphemeSyllables(cleanKey);
        uncertain = true;
      }

      if (primary == null || primary!.isEmpty) continue;

      wordsJson.add({
        'text': tok.text,
        'char_span': [tok.start, tok.end],
        'syllables': primary,
        if (alternatives.isNotEmpty) 'alternatives': alternatives,
        if (uncertain) 'uncertain': true,
      });
    }

    if (wordsJson.isEmpty) return null;

    return {
      'format': 'pronunciada-target',
      'version': 1,
      'lang': 'en',
      'text': text,
      'words': wordsJson,
    };
  }

  /// 直接生成目标 JSON 字符串。
  String? buildTargetJson(
    String word, {
    String? phoneticUk,
    String? phoneticUs,
    String accent = 'en-GB',
  }) {
    final target = buildTarget(
      word,
      phoneticUk: phoneticUk,
      phoneticUs: phoneticUs,
      accent: accent,
    );
    return target == null ? null : jsonEncode(target);
  }

  List<Map<String, dynamic>>? _lookupLexicon(String tokenLower) {
    final lex = _lexicon;
    if (lex == null || tokenLower.isEmpty) return null;
    final found = lex[tokenLower] ?? lex[_foldAsciiKey(tokenLower)];
    if (found == null || found.isEmpty) return null;
    return _cloneAndSanitizeSyllables(found);
  }

  List<List<Map<String, dynamic>>> _parseWordPhonetic(
    String spelling,
    String? rawPhonetic, {
    required String accent,
    int? expectedTokens,
  }) {
    if (rawPhonetic == null || rawPhonetic.trim().isEmpty) return const [];
    final cleaned = rawPhonetic
        .trim()
        .replaceAll(RegExp(r'^[/\[\s]+|[/\]\s]+$'), '');
    if (cleaned.isEmpty) return const [];

    final normalizer = ipaNormalizer;
    final normalized = (accent == 'en-GB' && normalizer != null)
        ? (normalizer(spelling, cleaned) ?? cleaned)
        : cleaned;
    if (expectedTokens == 1) {
      final syls = ipaToSyllables(normalized.replaceAll('-', ''));
      return syls.isEmpty ? const [] : [syls];
    }
    final parts = normalized
        .split(RegExp(r'[\s\-]+'))
        .where((s) => s.trim().isNotEmpty)
        .toList();
    final result = <List<Map<String, dynamic>>>[];
    for (final part in parts) {
      final syls = ipaToSyllables(part);
      if (syls.isNotEmpty) result.add(syls);
    }
    return result;
  }

  List<Map<String, dynamic>> _cloneAndSanitizeSyllables(
    List<Map<String, dynamic>> raw,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final s in raw) {
      final rawPhones = (s['phones'] as List?) ?? const [];
      final phones = <Map<String, dynamic>>[];
      for (final rp in rawPhones) {
        if (rp is! Map) continue;
        final ipa = (rp['ipa'] as String?) ?? '';
        if (!isValidZipaPhone(ipa)) continue;
        final entry = <String, dynamic>{
          'ipa': ipa,
          'nucleus': rp['nucleus'] == true,
        };
        final alts = rp['alts'];
        if (alts is List && alts.isNotEmpty) {
          entry['alts'] = alts;
        }
        phones.add(entry);
      }
      if (phones.isEmpty) continue;
      _ensureSingleNucleus(phones);
      final syl = <String, dynamic>{'phones': phones};
      final stress = (s['stress'] as num?)?.toInt();
      if (stress == 1 || stress == 2 || stress == 0) {
        syl['stress'] = stress;
      }
      out.add(syl);
    }
    return out;
  }

  String _syllablesSignature(List<Map<String, dynamic>> syls) {
    final buf = StringBuffer();
    for (final s in syls) {
      buf.write(s['stress'] ?? '');
      buf.write(':');
      final phones = (s['phones'] as List?) ?? const [];
      for (final p in phones) {
        if (p is Map) {
          buf.write(p['ipa']);
          buf.write(',');
        }
      }
      buf.write('|');
    }
    return buf.toString();
  }
}

typedef _TokenSpan = ({String text, int start, int end});

List<_TokenSpan> _splitWordTokens(String text) {
  final re = RegExp(r"[A-Za-z\u00C0-\u024F]+(?:'[A-Za-z\u00C0-\u024F]+)?");
  return [
    for (final m in re.allMatches(text))
      (text: m.group(0)!, start: m.start, end: m.end),
  ];
}

/// 将常见拉丁重音字母折叠为 ASCII，便于 `café` 等词在兜底词典中命中 `cafe`。
String _foldAsciiKey(String tokenLower) {
  const map = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ç': 'c',
    'ñ': 'n',
  };
  final buf = StringBuffer();
  for (final rune in tokenLower.runes) {
    final ch = String.fromCharCode(rune);
    buf.write(map[ch] ?? ch);
  }
  return buf.toString();
}

// ---------------- ZIPA 符号表与 IPA → 音节转换 ----------------

const _zipaSymbols = <String>{
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o',
  'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
  'æ', 'ç', 'ð', 'ø', 'ħ', 'ŋ', 'œ', 'ǀ', 'ǁ', 'ǂ', 'ǃ',
  'ɐ', 'ɑ', 'ɒ', 'ɓ', 'ɔ', 'ɕ', 'ɖ', 'ɗ', 'ɘ', 'ə', 'ɛ', 'ɜ', 'ɞ',
  'ɟ', 'ɠ', 'ɢ', 'ɣ', 'ɤ', 'ɥ', 'ɦ', 'ɧ', 'ɨ', 'ɪ', 'ɬ', 'ɭ', 'ɮ',
  'ɯ', 'ɰ', 'ɱ', 'ɲ', 'ɳ', 'ɴ', 'ɵ', 'ɶ', 'ɸ', 'ɹ', 'ɺ', 'ɻ', 'ɽ', 'ɾ',
  'ʀ', 'ʁ', 'ʂ', 'ʃ', 'ʄ', 'ʈ', 'ʉ', 'ʊ', 'ʋ', 'ʌ', 'ʍ', 'ʎ', 'ʏ', 'ʐ', 'ʑ',
  'ʒ', 'ʔ', 'ʕ', 'ʘ', 'ʙ', 'ʛ', 'ʜ', 'ʝ', 'ʟ', 'ʡ', 'ʢ',
  'ʰ', 'ʲ', 'ʷ', 'ʼ', 'ː', '˞', 'ˠ', 'ˤ', '\u0303', '\u031a', '\u0325',
  '\u0329', '\u032a', '\u0334', '\u033a', 'β', 'θ', 'χ', 'ᶑ', 'ⱱ',
};

const _zipaModifiers = <String>{
  'ʰ', 'ʲ', 'ʷ', 'ʼ', 'ː', '˞', 'ˠ', 'ˤ',
  '\u0303', '\u031a', '\u0325', '\u0329', '\u032a', '\u0334', '\u033a',
};

const _zipaVowels = <String>{
  'a', 'e', 'i', 'o', 'u', 'y',
  'æ', 'ø', 'œ', 'ɐ', 'ɑ', 'ɒ', 'ɔ', 'ɘ', 'ə', 'ɛ', 'ɜ', 'ɞ', 'ɤ',
  'ɨ', 'ɪ', 'ɯ', 'ɵ', 'ɶ', 'ʉ', 'ʊ', 'ʌ', 'ʏ',
};

const _ipaFold = <String, String>{
  'ɡ': 'g',
  'ɚ': 'ə˞',
  'ɝ': 'ɜ˞',
  'ʧ': 'tʃ',
  'ʤ': 'dʒ',
  'ʦ': 'ts',
  'ʣ': 'dz',
  'ʨ': 'tɕ',
  'ʥ': 'dʑ',
  'ɫ': 'l',
  'ε': 'ɛ',
  'ǝ': 'ə',
  'ꞵ': 'β',
  'ɩ': 'ɪ',
  'ɷ': 'ʊ',
  'ʱ': 'ʰ',
  'ˑ': '',
  "'": '',
  '’': '',
  'r': 'ɹ',
  ':': 'ː',
  'ᵻ': 'ɨ',
  'ᵿ': 'ʊ',
  'ʴ': '˞',
  'ᵊ': 'ə',
};

const _englishDiphthongs = <String>{
  'eɪ', 'aɪ', 'ɔɪ', 'aʊ', 'əʊ', 'oʊ', 'ɪə', 'eə', 'ʊə', 'ɛə',
};

/// 常见音素变体的 log prior（对齐 pronunciada 前端 P_COMMON = ln(0.5) / P_MED = ln(0.25)）。
const double _kCommonPhoneAltPrior = -0.6931471805599453;
const double _kMediumPhoneAltPrior = -1.3862943611198906;

/// 英式元音在英语评分模型中的常见等价变体（`alts`）。
///
/// Pronunciada 的英语校准包（`pronunciada-en.bin`）基于美式通用音素表（40 类）训练，
/// 与标准英式 IPA 相比缺少以下独立原型：
/// - 短元音 `e`（DRESS）：模型用 `ɛ`（`bed`/`pen` 用 `e` 打分仅 60 分左右）；
/// - 短元音 `ɒ`（LOT）：模型用 `ɔ` / `ɑ`（`dog`/`shop` 用 `ɒ` 打分常低至 1–2 分）；
/// - 短元音 `ʌ`（STRUT）：官方英语前端重写为 `ə`（`bus`/`cup` 用 `ʌ` 打分约 50 分）；
/// - 集中双元音 `eə`/`ɛə`/`ɪə`/`ʊə` 与英式 `əʊ`：模型按 `ɛə`/`ɛɹ` 或 `oʊ` 等识别（如 repair）。
///
/// 保留卡片展示的标准英式 `ipa` 不变，仅通过 `alts` 声明等价读法：
/// - 短元音的备选均为 **1 个代码点**；双元音主音素为 2 个代码点，其备选也全部为
///   **2 个代码点**，与主音素等长，避免不同长度的 wildcard chain 干扰对齐先验导致整词分异常下跌；
/// - 不额外拆出独立 `ɹ` 音素槽，避免非卷舌读法多出一个低分韵尾音素胶囊。
const _englishPhoneAlts = <String, List<List<Object>>>{
  'e': [
    ['ɛ', _kCommonPhoneAltPrior],
  ],
  'ɒ': [
    ['ɔ', _kCommonPhoneAltPrior],
    ['ɑ', _kMediumPhoneAltPrior],
  ],
  'ʌ': [
    ['ə', _kCommonPhoneAltPrior],
  ],
  'əʊ': [
    ['oʊ', _kCommonPhoneAltPrior],
  ],
  'eə': [
    ['ɛə', _kCommonPhoneAltPrior],
    ['ɛɹ', _kCommonPhoneAltPrior],
  ],
  'ɛə': [
    ['eə', _kCommonPhoneAltPrior],
    ['ɛɹ', _kCommonPhoneAltPrior],
  ],
  'ɪə': [
    ['iə', _kCommonPhoneAltPrior],
    ['ɪɹ', _kCommonPhoneAltPrior],
  ],
  'ʊə': [
    ['uə', _kCommonPhoneAltPrior],
    ['ʊɹ', _kCommonPhoneAltPrior],
  ],
};

const _englishAffricates = <String>{'tʃ', 'dʒ'};

/// 校验单个音素字符串是否全部由合法 ZIPA 符号组成。
bool isValidZipaPhone(String ipa) {
  if (ipa.isEmpty) return false;
  final chars = ipa.runes.map(String.fromCharCode).toList();
  if (_zipaModifiers.contains(chars.first)) return false;
  return chars.every(_zipaSymbols.contains);
}

bool _isNucleusIpa(String ipa) {
  if (ipa.isEmpty) return false;
  final first = String.fromCharCode(ipa.runes.first);
  return _zipaVowels.contains(first) || ipa.contains('\u0329');
}

int _sonority(String ipa) {
  if (_isNucleusIpa(ipa)) return 6;
  if (ipa.isEmpty) return 2;
  final ch = String.fromCharCode(ipa.runes.first);
  if ('ptkbdgqcɟʔɖʈɢɓɗʄɠʛ'.contains(ch)) return 1;
  if ('fvszʃʒθðxɣçχʁhɸβɕʑʂʐħʕɦʝɧɬɮ'.contains(ch)) return 2;
  if ('mnɲŋɱɳɴ'.contains(ch)) return 3;
  if ('lrɾɹʎɭɻʀɽɺʟ'.contains(ch)) return 4;
  if ('jwɥɰʋ'.contains(ch)) return 5;
  return 2;
}

class _ParsedPhone {
  _ParsedPhone(this.ipa, {this.optional = false});

  String ipa;
  bool optional;
  bool nucleus = false;
  int? stress;
}

/// 将单条英文 IPA（例如 `ˈæpəl`、`bɑːθ`、`ˈwɔːtə(r)`）转换为
/// `pronunciada-target` v1 音节列表，保证每音节有且仅有一个 nucleus。
List<Map<String, dynamic>> ipaToSyllables(String rawIpa) {
  final raw = rawIpa.trim();
  if (raw.isEmpty) return const [];

  final phones = <_ParsedPhone>[];
  final breaks = <int>{};
  final stressMarks = <(int pos, int level)>[];
  var join = false;
  var optional = false;

  for (final rune in raw.runes) {
    final ch = String.fromCharCode(rune);
    if (ch == 'ˈ' || ch == 'ˌ') {
      stressMarks.add((phones.length, ch == 'ˈ' ? 1 : 2));
      breaks.add(phones.length);
      continue;
    }
    if (ch == '.') {
      breaks.add(phones.length);
      continue;
    }
    if (ch == '͡' || ch == '͜' || ch == '\u200d') {
      join = phones.isNotEmpty;
      continue;
    }
    if (ch == '(') {
      optional = true;
      continue;
    }
    if (ch == ')') {
      optional = false;
      continue;
    }
    if (ch == ' ' || ch == '/' || ch == '[' || ch == ']' || ch == '̯') {
      continue;
    }

    final mapped = _ipaFold[ch] ?? ch;
    var first = true;
    for (final mr in mapped.runes) {
      final c = String.fromCharCode(mr);
      if (!_zipaSymbols.contains(c)) continue;
      if (_zipaModifiers.contains(c)) {
        if (phones.isNotEmpty && !phones.last.ipa.contains(c)) {
          phones.last.ipa += c;
        }
        continue;
      }
      if ((join || !first) && phones.isNotEmpty) {
        phones.last.ipa += c;
      } else {
        phones.add(_ParsedPhone(c, optional: optional));
      }
      join = false;
      first = false;
    }
  }

  var i = 0;
  while (i + 1 < phones.length) {
    if (breaks.contains(i + 1)) {
      i++;
      continue;
    }
    final pair = phones[i].ipa + phones[i + 1].ipa;
    if ((_englishAffricates.contains(pair) ||
            _englishDiphthongs.contains(pair)) &&
        isValidZipaPhone(pair)) {
      phones[i].ipa = pair;
      phones[i].optional = phones[i].optional && phones[i + 1].optional;
      phones.removeAt(i + 1);
      final nextBreaks = <int>{};
      for (final b in breaks) {
        nextBreaks.add(b > i + 1 ? b - 1 : b);
      }
      breaks
        ..clear()
        ..addAll(nextBreaks);
      for (var m = 0; m < stressMarks.length; m++) {
        final (pos, level) = stressMarks[m];
        if (pos > i + 1) stressMarks[m] = (pos - 1, level);
      }
      continue;
    }
    i++;
  }

  for (final p in phones) {
    p.ipa = p.ipa.replaceAll('ː', '');
  }
  phones.removeWhere((p) => p.ipa.isEmpty || !isValidZipaPhone(p.ipa));
  if (phones.isEmpty) return const [];

  for (final p in phones) {
    p.nucleus = _isNucleusIpa(p.ipa);
  }

  if (!phones.any((p) => p.nucleus)) {
    var best = 0;
    var bestSon = -1;
    for (var idx = 0; idx < phones.length; idx++) {
      final s = _sonority(phones[idx].ipa);
      if (s >= bestSon) {
        bestSon = s;
        best = idx;
      }
    }
    phones[best].nucleus = true;
  }

  if (stressMarks.isNotEmpty) {
    for (final p in phones) {
      if (p.nucleus) p.stress = 0;
    }
    for (final (pos, level) in stressMarks) {
      for (var idx = 0; idx < phones.length; idx++) {
        if (idx >= pos && phones[idx].nucleus) {
          phones[idx].stress = level;
          break;
        }
      }
    }
  }

  final n = phones.length;
  final edges = <int>{0, n, ...breaks.where((b) => b > 0 && b < n)}.toList()
    ..sort();
  final bounds = <int>{0, n};
  for (var e = 0; e + 1 < edges.length; e++) {
    final lo = edges[e];
    final hi = edges[e + 1];
    final nuc = <int>[
      for (var idx = lo; idx < hi; idx++)
        if (phones[idx].nucleus) idx,
    ];
    for (var j = 0; j + 1 < nuc.length; j++) {
      final a = nuc[j];
      final b = nuc[j + 1];
      final clusterLen = b - a - 1;
      var k = clusterLen;
      if (clusterLen > 0) {
        k = clusterLen - 1;
        while (k > 0 &&
            clusterLen - k < 3 &&
            _sonority(phones[a + k].ipa) < _sonority(phones[a + 1 + k].ipa)) {
          k--;
        }
      }
      bounds.add(a + 1 + k);
    }
    if (hi < n) bounds.add(hi);
  }
  final sortedBounds = bounds.toList()..sort();

  final merged = <(int, int)>[];
  for (var idx = 0; idx + 1 < sortedBounds.length; idx++) {
    final a = sortedBounds[idx];
    final b = sortedBounds[idx + 1];
    if (b <= a) continue;
    final hasNuc = phones.sublist(a, b).any((p) => p.nucleus);
    if (!hasNuc) {
      if (merged.isNotEmpty) {
        final (prevA, _) = merged.removeLast();
        merged.add((prevA, b));
      } else {
        merged.add((a, b));
      }
    } else if (merged.isNotEmpty &&
        !phones.sublist(merged.last.$1, merged.last.$2).any((p) => p.nucleus)) {
      final (prevA, _) = merged.removeLast();
      merged.add((prevA, b));
    } else {
      merged.add((a, b));
    }
  }

  final out = <Map<String, dynamic>>[];
  for (final (a, b) in merged) {
    final slice = phones.sublist(a, b);
    if (slice.isEmpty) continue;
    final jsonPhones = <Map<String, dynamic>>[
      for (final p in slice)
        {
          'ipa': p.ipa,
          'nucleus': p.nucleus,
          if (p.optional || _englishPhoneAlts.containsKey(p.ipa))
            'alts': [
              if (p.optional) ['', -1.5],
              ...?_englishPhoneAlts[p.ipa],
            ],
        },
    ];
    _ensureSingleNucleus(jsonPhones);
    final nucIndex = jsonPhones.indexWhere((p) => p['nucleus'] == true);
    final stress = slice[nucIndex.clamp(0, slice.length - 1)].stress;
    out.add({'stress': ?stress, 'phones': jsonPhones});
  }
  return out;
}

void _ensureSingleNucleus(List<Map<String, dynamic>> phones) {
  if (phones.isEmpty) return;
  final nucIndices = <int>[
    for (var i = 0; i < phones.length; i++)
      if (phones[i]['nucleus'] == true) i,
  ];
  if (nucIndices.length == 1) return;
  if (nucIndices.isEmpty) {
    var best = 0;
    var bestSon = -1;
    for (var i = 0; i < phones.length; i++) {
      final s = _sonority((phones[i]['ipa'] as String?) ?? '');
      if (s >= bestSon) {
        bestSon = s;
        best = i;
      }
    }
    phones[best]['nucleus'] = true;
    return;
  }
  for (final idx in nucIndices.skip(1)) {
    phones[idx]['nucleus'] = false;
  }
}

List<Map<String, dynamic>> _fallbackGraphemeSyllables(String wordLower) {
  const map = <String, String>{
    'a': 'æ',
    'b': 'b',
    'c': 'k',
    'd': 'd',
    'e': 'ɛ',
    'f': 'f',
    'g': 'g',
    'h': 'h',
    'i': 'ɪ',
    'j': 'dʒ',
    'k': 'k',
    'l': 'l',
    'm': 'm',
    'n': 'n',
    'o': 'ɑ',
    'p': 'p',
    'q': 'k',
    'r': 'ɹ',
    's': 's',
    't': 't',
    'u': 'ʌ',
    'v': 'v',
    'w': 'w',
    'x': 'ks',
    'y': 'i',
    'z': 'z',
  };
  final buf = StringBuffer();
  for (var i = 0; i < wordLower.length; i++) {
    buf.write(map[wordLower[i]] ?? '');
  }
  final ipa = buf.toString();
  if (ipa.isEmpty) return const [];
  return ipaToSyllables(ipa);
}
