/// Offline RFC-5322 `.eml` MIME/HTML parser for Email-to-Trellis intake.
///
/// Decodes folded headers, RFC-2047 encoded words, nested `multipart/*`
/// boundaries, `quoted-printable` and `base64` transfer encodings, strips
/// 1x1 tracking pixels and newsletter unsubscribe/view-in-browser boilerplate,
/// and produces clean article segments ready for the Trellis Inbox.
library;

import 'dart:convert';

import 'package:intake_core/intake_core.dart'
    show TextBlock, extractArticle;

import '../features/feeds/feed_ingest.dart'
    show parsePublishedMs, stripTrackingPixelsHtml;
import '../features/intake/epub_flatten.dart' show SegmentRow;

/// The extracted contents of an `.eml` file.
class ParsedEmail {
  final String title;
  final String? senderName;
  final String? senderAddress;
  final int? publishedAtMs;
  final String? messageId;
  final List<SegmentRow> segments;
  final String plainText;

  const ParsedEmail({
    required this.title,
    this.senderName,
    this.senderAddress,
    this.publishedAtMs,
    this.messageId,
    required this.segments,
    required this.plainText,
  });

  String? get senderLabel {
    if (senderName != null && senderName!.isNotEmpty) return senderName;
    if (senderAddress != null && senderAddress!.isNotEmpty) {
      return senderAddress;
    }
    return null;
  }
}

/// Parses raw `.eml` bytes offline.
ParsedEmail parseEmlBytes(List<int> bytes, {String fallbackTitle = 'Newsletter'}) {
  final raw = utf8.decode(bytes, allowMalformed: true);
  return parseEml(raw, fallbackTitle: fallbackTitle);
}

/// Parses an RFC-5322 `.eml` string offline.
ParsedEmail parseEml(String raw, {String fallbackTitle = 'Newsletter'}) {
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final split = _splitHeaderBody(normalized);
  final headers = _parseHeaders(split.headers);

  final rawSubject = _decodeRfc2047(headers['subject'] ?? '').trim();
  final rawFrom = _decodeRfc2047(headers['from'] ?? '').trim();
  final sender = _parseAddress(rawFrom);
  final dateMs = parsePublishedMs(headers['date'] ?? '');
  final messageId = headers['message-id']?.trim();

  final parts = _collectParts(headers, split.body);
  String? htmlBody = parts.html;
  String? plainBody = parts.plain;

  final List<String> paragraphs;
  if (htmlBody != null && htmlBody.trim().isNotEmpty) {
    final cleanedHtml = _stripNewsletterHtmlBoilerplate(
      stripTrackingPixelsHtml(htmlBody),
    );
    final extracted = extractArticle(cleanedHtml);
    final blocks = [
      for (final b in extracted.blocks)
        if (b is TextBlock && !_isBoilerplateLine(b.text)) b.text.trim(),
    ].where((p) => p.isNotEmpty).toList();
    if (blocks.isNotEmpty) {
      paragraphs = blocks;
    } else if (plainBody != null && plainBody.trim().isNotEmpty) {
      paragraphs = _plainParagraphs(plainBody);
    } else {
      paragraphs = _plainParagraphs(_stripHtmlTags(cleanedHtml));
    }
  } else if (plainBody != null && plainBody.trim().isNotEmpty) {
    paragraphs = _plainParagraphs(plainBody);
  } else {
    paragraphs = const [];
  }

  final title = rawSubject.isNotEmpty
      ? rawSubject
      : (paragraphs.isNotEmpty ? _truncateTitle(paragraphs.first) : fallbackTitle);
  final segments = [
    for (var i = 0; i < paragraphs.length; i++)
      (idx: i, kind: 'prose', text: paragraphs[i]),
  ];

  return ParsedEmail(
    title: title,
    senderName: sender.name,
    senderAddress: sender.address,
    publishedAtMs: dateMs,
    messageId: messageId,
    segments: segments,
    plainText: paragraphs.join('\n\n'),
  );
}

({String headers, String body}) _splitHeaderBody(String input) {
  final idx = input.indexOf('\n\n');
  if (idx < 0) return (headers: '', body: input);
  return (
    headers: input.substring(0, idx),
    body: input.substring(idx + 2),
  );
}

Map<String, String> _parseHeaders(String rawHeaders) {
  final map = <String, String>{};
  String? currentKey;
  for (final line in rawHeaders.split('\n')) {
    if (line.isEmpty) continue;
    if ((line.startsWith(' ') || line.startsWith('\t')) && currentKey != null) {
      map[currentKey] = '${map[currentKey]} ${line.trim()}';
      continue;
    }
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    currentKey = line.substring(0, colon).trim().toLowerCase();
    final value = line.substring(colon + 1).trim();
    map[currentKey] = value;
  }
  return map;
}

({String? html, String? plain}) _collectParts(
  Map<String, String> headers,
  String body,
) {
  final contentType = headers['content-type'] ?? 'text/plain; charset=utf-8';
  final lowerCt = contentType.toLowerCase();

  if (lowerCt.startsWith('multipart/')) {
    final boundary = _extractParam(contentType, 'boundary');
    if (boundary == null || boundary.isEmpty) {
      return (html: null, plain: body);
    }
    final delim = '--$boundary';
    final rawParts = body.split(delim);
    String? html;
    String? plain;
    for (var i = 1; i < rawParts.length; i++) {
      var chunk = rawParts[i];
      if (chunk.startsWith('--')) break;
      if (chunk.startsWith('\n')) chunk = chunk.substring(1);
      final trimmed = chunk.trimRight();
      if (trimmed.isEmpty) continue;
      final split = _splitHeaderBody(trimmed);
      final subHeaders = _parseHeaders(split.headers);
      final sub = _collectParts(subHeaders, split.body);
      html ??= sub.html;
      plain ??= sub.plain;
    }
    return (html: html, plain: plain);
  }

  final disposition = (headers['content-disposition'] ?? '').toLowerCase();
  if (disposition.startsWith('attachment')) {
    return (html: null, plain: null);
  }

  final encoding =
      (headers['content-transfer-encoding'] ?? '').trim().toLowerCase();
  final charset = (_extractParam(contentType, 'charset') ?? 'utf-8')
      .trim()
      .toLowerCase();
  final decoded = _decodeTransfer(body, encoding, charset);

  if (lowerCt.startsWith('text/html')) {
    return (html: decoded, plain: null);
  }
  if (lowerCt.startsWith('text/plain') || lowerCt.isEmpty) {
    return (html: null, plain: decoded);
  }
  return (html: null, plain: null);
}

String? _extractParam(String header, String paramName) {
  final re = RegExp(
    '(?:^|;)\\s*${RegExp.escape(paramName)}\\s*=\\s*(?:\\x22([^\\x22]*)\\x22|([^;\\s]+))',
    caseSensitive: false,
  );
  final m = re.firstMatch(header);
  return m?.group(1) ?? m?.group(2);
}

String _decodeTransfer(String body, String encoding, String charset) {
  List<int> bytes;
  if (encoding == 'base64') {
    final compact = body.replaceAll(RegExp(r'\s+'), '');
    try {
      bytes = base64.decode(compact);
    } catch (_) {
      return body;
    }
  } else if (encoding == 'quoted-printable') {
    bytes = _decodeQuotedPrintable(body);
  } else {
    return body;
  }
  if (charset.contains('iso-8859-1') || charset.contains('latin1')) {
    return latin1.decode(bytes, allowInvalid: true);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

List<int> _decodeQuotedPrintable(String input) {
  final cleaned = input.replaceAll(RegExp(r'=\n'), '');
  final out = <int>[];
  var i = 0;
  while (i < cleaned.length) {
    final ch = cleaned.codeUnitAt(i);
    if (ch == 0x3D /* = */ && i + 2 < cleaned.length) {
      final hex = cleaned.substring(i + 1, i + 3);
      final parsed = int.tryParse(hex, radix: 16);
      if (parsed != null) {
        out.add(parsed);
        i += 3;
        continue;
      }
    }
    out.add(ch & 0xFF);
    i++;
  }
  return out;
}

final _rfc2047Re = RegExp(r'=\?([^?]+)\?([BQ])\?([^?]*)\?=', caseSensitive: false);

String _decodeRfc2047(String input) {
  if (!input.contains('=?')) return input;
  // Adjacent encoded words separated only by whitespace join seamlessly.
  final joined = input.replaceAll(RegExp(r'\?=\s+=\?'), '?==?');
  return joined.replaceAllMapped(_rfc2047Re, (m) {
    final charset = m.group(1)!.toLowerCase();
    final enc = m.group(2)!.toUpperCase();
    final payload = m.group(3)!;
    try {
      final bytes = enc == 'B'
          ? base64.decode(payload)
          : _decodeQuotedPrintable(payload.replaceAll('_', ' '));
      if (charset.contains('iso-8859-1') || charset.contains('latin1')) {
        return latin1.decode(bytes, allowInvalid: true);
      }
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return m.group(0)!;
    }
  });
}

({String? name, String? address}) _parseAddress(String raw) {
  if (raw.isEmpty) return (name: null, address: null);
  final angle = RegExp(r'^(.*)<([^>]+)>$').firstMatch(raw);
  if (angle != null) {
    final name = angle
        .group(1)!
        .trim()
        .replaceAll(RegExp(r'^[\x22\x27]|[\x22\x27]$'), '')
        .trim();
    final addr = angle.group(2)!.trim();
    return (name: name.isEmpty ? null : name, address: addr.isEmpty ? null : addr);
  }
  return (name: null, address: raw);
}

final _hiddenBlockRe = RegExp(
  r'<(?:div|span|p|td|table)[^>]*style\s*=\s*[\x22\x27][^\x22\x27]*'
  r'(?:display\s*:\s*none|max-height\s*:\s*0)[^\x22\x27]*[\x22\x27][^>]*>.*?'
  r'</(?:div|span|p|td|table)>',
  caseSensitive: false,
  dotAll: true,
);

String _stripNewsletterHtmlBoilerplate(String html) {
  return html.replaceAll(_hiddenBlockRe, '');
}

final _boilerplateLineRe = RegExp(
  r'^(?:'
  r'unsubscribe\b|'
  r'manage (?:your )?subscription|'
  r'view (?:this )?(?:email|post) in (?:your )?browser|'
  r'read in (?:the )?app|'
  r'you (?:are receiving|received) this email because|'
  r'update your (?:email )?preferences|'
  r'forward (?:this )?email to a friend|'
  r'start writing|get the app|'
  r'©\s*\d{4}\b'
  r')',
  caseSensitive: false,
);

bool _isBoilerplateLine(String line) {
  final t = line.trim();
  if (t.isEmpty) return true;
  if (_boilerplateLineRe.hasMatch(t)) return true;
  if (t.length < 120 &&
      t.toLowerCase().contains('unsubscribe') &&
      (t.toLowerCase().contains('preferences') ||
          t.toLowerCase().contains('email') ||
          t.toLowerCase().contains('substack'))) {
    return true;
  }
  return false;
}

List<String> _plainParagraphs(String text) {
  final out = <String>[];
  for (final raw in text.split(RegExp(r'\n\s*\n'))) {
    final p = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (p.isEmpty || _isBoilerplateLine(p)) continue;
    out.add(p);
  }
  return out;
}

String _stripHtmlTags(String html) => html
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n\n')
    .replaceAll(RegExp(r'<[^>]+>'), ' ')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '\x22'); // copy-typography: code

String _truncateTitle(String s) {
  final t = s.trim();
  return t.length <= 80 ? t : '${t.substring(0, 79).trimRight()}…';
}
