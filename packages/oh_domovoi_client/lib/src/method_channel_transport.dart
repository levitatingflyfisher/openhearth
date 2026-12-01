import 'dart:convert';
import 'dart:typed_data';

import 'package:domovoi/domovoi.dart';
import 'package:flutter/services.dart';

import 'domovoi_client.dart';

/// Android MethodChannel implementation backed by `DomovoiClientPlugin.kt`,
/// which binds to `com.openhearth.domovoi` over AIDL + `SharedMemory` (`ashmem`).
class MethodChannelDomovoiTransport implements DomovoiTransport {
  MethodChannelDomovoiTransport({
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.openhearth.domovoi/client';

  final MethodChannel _channel;

  @override
  Future<bool> isDomovoiInstalled() async {
    try {
      final result = await _channel.invokeMethod<bool>('isDomovoiInstalled');
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<Map<String, Object?>> getStatus() async {
    try {
      final raw = await _channel.invokeMethod<String>('getStatusJson');
      if (raw == null || raw.isEmpty) return const <String, Object?>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return Map<String, Object?>.from(decoded);
      }
      return const <String, Object?>{};
    } on MissingPluginException {
      return const <String, Object?>{
        'installed': false,
        'mode': 'LOCAL_ONLY',
        'rssMb': 0,
        'available': false,
      };
    } on PlatformException catch (e) {
      throw AskException(
        e.message ?? 'Could not read Domovoi status.',
        cause: e,
      );
    }
  }

  @override
  Future<String> completeText({
    required String modelId,
    required String prompt,
    required int maxTokens,
    required ClearanceZone zone,
    required DomovoiRoutePolicy routePolicy,
    String approvalToken = '',
  }) async {
    if (routePolicy != DomovoiRoutePolicy.localOnly && zone.isNeverLeave) {
      throw NeverLeaveZoneException(
        zone: zone,
        message: 'Zone ${zone.label} cannot leave the device.',
      );
    }
    try {
      final reply = await _channel.invokeMethod<String>(
        'completeText',
        <String, Object?>{
          'modelId': modelId,
          'prompt': prompt,
          'maxTokens': maxTokens,
          'clearanceZone': zone.wireCode,
          'routePolicy': routePolicy.wireCode,
          'approvalToken': approvalToken,
        },
      );
      if (reply == null) {
        throw AskException('Domovoi returned an empty reply.');
      }
      return reply;
    } on MissingPluginException catch (e) {
      throw AskException(
        'Domovoi Android IPC plugin is not available on this platform.',
        cause: e,
      );
    } on PlatformException catch (e) {
      throw AskException(
        e.message ?? 'Domovoi could not complete this request.',
        cause: e,
      );
    }
  }

  @override
  Future<String> runLocalOcr({
    required Uint8List imageBytes,
    required int width,
    required int height,
    required String pixelFormat,
    required ClearanceZone zone,
  }) async {
    try {
      final text = await _channel.invokeMethod<String>(
        'runLocalOcr',
        <String, Object?>{
          'imageBytes': imageBytes,
          'width': width,
          'height': height,
          'pixelFormat': pixelFormat,
          'clearanceZone': zone.wireCode,
        },
      );
      return text ?? '';
    } on MissingPluginException catch (e) {
      throw AskException(
        'Domovoi Android IPC plugin is not available for local OCR.',
        cause: e,
      );
    } on PlatformException catch (e) {
      throw AskException(
        e.message ?? 'Local OCR could not read this image.',
        cause: e,
      );
    }
  }

  @override
  Future<String> transcribeLocalPcm16({
    required Int16List pcm16,
    int sampleRateHz = 16000,
    String languageHint = 'en',
  }) async {
    try {
      final pcmBytes = Uint8List.view(
        pcm16.buffer,
        pcm16.offsetInBytes,
        pcm16.lengthInBytes,
      );
      final text = await _channel.invokeMethod<String>(
        'transcribeLocalPcm16',
        <String, Object?>{
          'pcmBytes': pcmBytes,
          'sampleCount': pcm16.length,
          'sampleRateHz': sampleRateHz,
          'languageHint': languageHint,
        },
      );
      return text ?? '';
    } on MissingPluginException catch (e) {
      throw AskException(
        'Domovoi Android IPC plugin is not available for local speech recognition.',
        cause: e,
      );
    } on PlatformException catch (e) {
      throw AskException(
        e.message ?? 'Local speech recognition failed.',
        cause: e,
      );
    }
  }

  @override
  Future<void> launchShareSheetBridge(String scrubbedPacket) async {
    try {
      await _channel.invokeMethod<void>(
        'launchShareSheetBridge',
        <String, Object?>{'packet': scrubbedPacket},
      );
    } on MissingPluginException catch (e) {
      throw AskException(
        'Android Share Sheet bridge is not available on this platform.',
        cause: e,
      );
    } on PlatformException catch (e) {
      throw AskException(
        e.message ?? 'Could not open Android Share Sheet.',
        cause: e,
      );
    }
  }

  @override
  Future<void> hintUnloadIdleModels() async {
    try {
      await _channel.invokeMethod<void>('hintUnloadIdleModels');
    } on PlatformException {
      // Best-effort memory release hint.
    } on MissingPluginException {
      // Ignore on platforms without the Android plugin.
    }
  }
}

/// Deterministic in-memory transport for unit and widget tests.
class LoopbackDomovoiTransport implements DomovoiTransport {
  LoopbackDomovoiTransport({
    this.installed = true,
    this.onComplete,
    this.onOcr,
    this.onTranscribe,
  });

  bool installed;
  final String Function(
    String modelId,
    String prompt,
    ClearanceZone zone,
    DomovoiRoutePolicy routePolicy,
    String approvalToken,
  )? onComplete;
  final String Function(Uint8List imageBytes, int width, int height)? onOcr;
  final String Function(Int16List pcm16, int sampleRateHz)? onTranscribe;

  final List<String> sharedPackets = <String>[];
  DomovoiRoutePolicy? lastRoutePolicy;
  ClearanceZone? lastZone;
  int unloadHints = 0;

  @override
  Future<bool> isDomovoiInstalled() async => installed;

  @override
  Future<Map<String, Object?>> getStatus() async => <String, Object?>{
        'installed': installed,
        'mode': 'LOCAL_ONLY',
        'rssMb': 0,
        'models': <String>[
          DomovoiModelIds.gemma4E2b,
          DomovoiModelIds.moonshineV2Small,
          DomovoiModelIds.piperLessacMed,
          DomovoiModelIds.doctrOcrInt8,
        ],
      };

  @override
  Future<String> completeText({
    required String modelId,
    required String prompt,
    required int maxTokens,
    required ClearanceZone zone,
    required DomovoiRoutePolicy routePolicy,
    String approvalToken = '',
  }) async {
    if (routePolicy != DomovoiRoutePolicy.localOnly && zone.isNeverLeave) {
      throw NeverLeaveZoneException(
        zone: zone,
        message: 'Zone ${zone.label} cannot leave the device.',
      );
    }
    lastRoutePolicy = routePolicy;
    lastZone = zone;
    if (onComplete != null) {
      return onComplete!(modelId, prompt, zone, routePolicy, approvalToken);
    }
    return 'local:$modelId:$prompt';
  }

  @override
  Future<String> runLocalOcr({
    required Uint8List imageBytes,
    required int width,
    required int height,
    required String pixelFormat,
    required ClearanceZone zone,
  }) async {
    lastZone = zone;
    if (onOcr != null) return onOcr!(imageBytes, width, height);
    return 'OCR ${imageBytes.length} bytes ($width x $height $pixelFormat)';
  }

  @override
  Future<String> transcribeLocalPcm16({
    required Int16List pcm16,
    int sampleRateHz = 16000,
    String languageHint = 'en',
  }) async {
    if (onTranscribe != null) return onTranscribe!(pcm16, sampleRateHz);
    return 'STT ${pcm16.length} samples @ ${sampleRateHz}Hz ($languageHint)';
  }

  @override
  Future<void> launchShareSheetBridge(String scrubbedPacket) async {
    sharedPackets.add(scrubbedPacket);
  }

  @override
  Future<void> hintUnloadIdleModels() async {
    unloadHints += 1;
  }
}
