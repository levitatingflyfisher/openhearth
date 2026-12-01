import 'dart:convert';
import 'dart:typed_data';

/// 1-tap metadata policy for sharing or syncing photos via OpenHearth Courier.
///
/// - [keepFullExif]: Default for spouse and household Courier sync. Preserves
///   capture date, orientation, camera info, and GPS coordinates byte-for-byte.
/// - [stripGpsAndExif]: Default for external shares outside the household.
///   Removes JPEG APP1 (EXIF/XMP/GPS), APP13 (IPTC), and COM comment segments
///   while preserving the JPEG image scan data intact.
enum ExifSharePolicy {
  keepFullExif('keep_full_exif'),
  stripGpsAndExif('strip_gps_and_exif');

  const ExifSharePolicy(this.wireValue);
  final String wireValue;

  /// Household sync keeps full EXIF by default; external shares strip GPS/EXIF.
  static ExifSharePolicy defaultForRecipient({required bool isFamilyCourier}) =>
      isFamilyCourier ? keepFullExif : stripGpsAndExif;

  static ExifSharePolicy fromWire(String value) =>
      ExifSharePolicy.values.firstWhere(
        (p) => p.wireValue == value,
        orElse: () => stripGpsAndExif,
      );
}

/// Result of inspecting JPEG metadata segments before or after policy application.
class ExifInspection {
  const ExifInspection({
    required this.isJpeg,
    required this.hasApp1Exif,
    required this.hasGpsIfd,
    required this.hasXmp,
    required this.hasIptc,
    required this.hasComment,
    required this.metadataSegmentCount,
  });

  final bool isJpeg;
  final bool hasApp1Exif;
  final bool hasGpsIfd;
  final bool hasXmp;
  final bool hasIptc;
  final bool hasComment;
  final int metadataSegmentCount;

  bool get hasAnySensitiveMetadata =>
      hasApp1Exif || hasGpsIfd || hasXmp || hasIptc || hasComment;
}

/// Output of applying an [ExifSharePolicy] to an image byte buffer.
class ExifProcessedImage {
  const ExifProcessedImage({
    required this.bytes,
    required this.policy,
    required this.isJpeg,
    required this.hadExif,
    required this.hadGps,
    required this.strippedSegmentCount,
    required this.bytesRemoved,
  });

  final Uint8List bytes;
  final ExifSharePolicy policy;
  final bool isJpeg;
  final bool hadExif;
  final bool hadGps;
  final int strippedSegmentCount;
  final int bytesRemoved;
}

/// Pure-Dart JPEG EXIF/GPS inspector and stripper with zero native dependencies.
abstract final class ExifPolicyProcessor {
  static const int _markerPrefix = 0xFF;
  static const int _markerSoi = 0xD8;
  static const int _markerEoi = 0xD9;
  static const int _markerSos = 0xDA;
  static const int _markerApp1 = 0xE1;
  static const int _markerApp13 = 0xED;
  static const int _markerCom = 0xFE;
  static const int _gpsIfdPointerTag = 0x8825;

  static bool isJpeg(Uint8List bytes) =>
      bytes.length >= 4 && bytes[0] == _markerPrefix && bytes[1] == _markerSoi;

  /// Inspects JPEG marker segments for APP1 EXIF, GPS IFD pointer tag (0x8825),
  /// XMP, IPTC (APP13), and COM comments.
  static ExifInspection inspect(Uint8List bytes) {
    if (!isJpeg(bytes)) {
      return const ExifInspection(
        isJpeg: false,
        hasApp1Exif: false,
        hasGpsIfd: false,
        hasXmp: false,
        hasIptc: false,
        hasComment: false,
        metadataSegmentCount: 0,
      );
    }

    var hasApp1Exif = false;
    var hasGpsIfd = false;
    var hasXmp = false;
    var hasIptc = false;
    var hasComment = false;
    var metadataCount = 0;

    var pos = 2;
    while (pos + 1 < bytes.length) {
      if (bytes[pos] != _markerPrefix) {
        break;
      }
      while (pos < bytes.length && bytes[pos] == _markerPrefix) {
        pos++;
      }
      if (pos >= bytes.length) break;
      final marker = bytes[pos++];

      if (marker == _markerSos || marker == _markerEoi) {
        break;
      }
      if (_isStandaloneMarker(marker)) {
        continue;
      }
      if (pos + 2 > bytes.length) {
        break;
      }
      final segLen = (bytes[pos] << 8) | bytes[pos + 1];
      if (segLen < 2 || pos + segLen > bytes.length) {
        break;
      }
      final payloadStart = pos + 2;
      final payloadEnd = pos + segLen;
      final payload = Uint8List.sublistView(bytes, payloadStart, payloadEnd);

      if (marker == _markerApp1) {
        metadataCount++;
        if (_startsWithAscii(payload, 'Exif\x00\x00')) {
          hasApp1Exif = true;
          if (_exifPayloadHasGpsIfd(payload)) {
            hasGpsIfd = true;
          }
        } else if (_startsWithAscii(payload, 'http://ns.adobe.com/xap/1.0/')) {
          hasXmp = true;
        }
      } else if (marker == _markerApp13) {
        metadataCount++;
        hasIptc = true;
      } else if (marker == _markerCom) {
        metadataCount++;
        hasComment = true;
      }

      pos = payloadEnd;
    }

    return ExifInspection(
      isJpeg: true,
      hasApp1Exif: hasApp1Exif,
      hasGpsIfd: hasGpsIfd,
      hasXmp: hasXmp,
      hasIptc: hasIptc,
      hasComment: hasComment,
      metadataSegmentCount: metadataCount,
    );
  }

  /// Applies [policy] to [bytes].
  ///
  /// When [policy] is [ExifSharePolicy.keepFullExif], returns an untouched copy
  /// so capture timestamp, camera metadata, and GPS stay preserved for family sync.
  /// When [policy] is [ExifSharePolicy.stripGpsAndExif], removes APP1 (EXIF/XMP/GPS),
  /// APP13 (IPTC), and COM comment segments before SOS while keeping scan bytes intact.
  static ExifProcessedImage apply(Uint8List bytes, ExifSharePolicy policy) {
    final before = inspect(bytes);
    if (!before.isJpeg || policy == ExifSharePolicy.keepFullExif) {
      return ExifProcessedImage(
        bytes: Uint8List.fromList(bytes),
        policy: policy,
        isJpeg: before.isJpeg,
        hadExif: before.hasApp1Exif,
        hadGps: before.hasGpsIfd,
        strippedSegmentCount: 0,
        bytesRemoved: 0,
      );
    }

    final out = BytesBuilder(copy: false);
    out.add(Uint8List.sublistView(bytes, 0, 2)); // SOI

    var pos = 2;
    var strippedCount = 0;

    while (pos < bytes.length) {
      if (bytes[pos] != _markerPrefix) {
        out.add(Uint8List.sublistView(bytes, pos));
        break;
      }
      final segStart = pos;
      while (pos < bytes.length && bytes[pos] == _markerPrefix) {
        pos++;
      }
      if (pos >= bytes.length) {
        out.add(Uint8List.sublistView(bytes, segStart));
        break;
      }
      final marker = bytes[pos++];

      if (marker == _markerSos || marker == _markerEoi) {
        out.add(Uint8List.sublistView(bytes, segStart));
        break;
      }
      if (_isStandaloneMarker(marker)) {
        out.add(Uint8List.sublistView(bytes, segStart, pos));
        continue;
      }
      if (pos + 2 > bytes.length) {
        out.add(Uint8List.sublistView(bytes, segStart));
        break;
      }
      final segLen = (bytes[pos] << 8) | bytes[pos + 1];
      if (segLen < 2 || pos + segLen > bytes.length) {
        out.add(Uint8List.sublistView(bytes, segStart));
        break;
      }
      final segEnd = pos + segLen;
      final shouldStrip =
          marker == _markerApp1 ||
          marker == _markerApp13 ||
          marker == _markerCom;
      if (shouldStrip) {
        strippedCount++;
      } else {
        out.add(Uint8List.sublistView(bytes, segStart, segEnd));
      }
      pos = segEnd;
    }

    final resultBytes = out.toBytes();
    return ExifProcessedImage(
      bytes: resultBytes,
      policy: policy,
      isJpeg: true,
      hadExif: before.hasApp1Exif,
      hadGps: before.hasGpsIfd,
      strippedSegmentCount: strippedCount,
      bytesRemoved: bytes.length - resultBytes.length,
    );
  }

  static bool _isStandaloneMarker(int marker) =>
      (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01;

  static bool _startsWithAscii(Uint8List data, String prefix) {
    final prefixBytes = ascii.encode(prefix);
    if (data.length < prefixBytes.length) return false;
    for (var i = 0; i < prefixBytes.length; i++) {
      if (data[i] != prefixBytes[i]) return false;
    }
    return true;
  }

  /// Parses the TIFF header and IFD0 inside an `Exif\0\0` APP1 payload to
  /// detect the standard GPSInfoIFDPointer tag (`0x8825`).
  static bool _exifPayloadHasGpsIfd(Uint8List payload) {
    if (payload.length < 16) return false;
    const tiffStart = 6;
    final b0 = payload[tiffStart];
    final b1 = payload[tiffStart + 1];
    final Endian endian;
    if (b0 == 0x49 && b1 == 0x49) {
      endian = Endian.little; // "II"
    } else if (b0 == 0x4D && b1 == 0x4D) {
      endian = Endian.big; // "MM"
    } else {
      return false;
    }

    final bd = ByteData.sublistView(payload, tiffStart);
    if (bd.lengthInBytes < 8) return false;
    if (bd.getUint16(2, endian) != 42) return false;
    final ifd0Offset = bd.getUint32(4, endian);
    if (ifd0Offset + 2 > bd.lengthInBytes) return false;

    final entryCount = bd.getUint16(ifd0Offset, endian);
    for (var i = 0; i < entryCount; i++) {
      final entryPos = ifd0Offset + 2 + (i * 12);
      if (entryPos + 12 > bd.lengthInBytes) break;
      final tag = bd.getUint16(entryPos, endian);
      if (tag == _gpsIfdPointerTag) {
        return true;
      }
    }
    return false;
  }
}
