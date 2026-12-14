import 'dart:async';

import 'package:flutter/services.dart';

class NirangNative {
  NirangNative._();

  static const _methods = MethodChannel('dev.nirang.client/control');
  static const _events = EventChannel('dev.nirang.client/events');
  static const _updateEvents = EventChannel(
    'dev.nirang.client/update_download',
  );

  static final Stream<Map<dynamic, dynamic>> events = _events
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .cast<Map<dynamic, dynamic>>();

  static final Stream<Map<dynamic, dynamic>> updateDownloadEvents =
      _updateEvents
          .receiveBroadcastStream()
          .where((event) => event is Map)
          .cast<Map<dynamic, dynamic>>();

  static Future<Map<dynamic, dynamic>> uiCaptureContext() async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('uiCaptureContext') ??
      {};

  static Future<Map<dynamic, dynamic>> feedbackContext({
    bool includeConfig = false,
  }) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('feedbackContext', {
        'includeConfig': includeConfig,
      }) ??
      {};
  static Future<Map<dynamic, dynamic>> submitFeedback(
    Map<String, Object?> values,
  ) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'submitFeedback',
        values,
      ) ??
      {};

  static Future<void> shareProblemReport(String text) =>
      _methods.invokeMethod<void>('shareProblemReport', {'text': text});

  static Future<bool> deviceRegistrationStatus() async =>
      await _methods.invokeMethod<bool>('deviceRegistrationStatus') ?? false;
  static Future<void> verifyDeviceAccess() =>
      _methods.invokeMethod('verifyDeviceAccess');
  static Future<void> acceptDeviceRegistration() =>
      _methods.invokeMethod('acceptDeviceRegistration');
  static Future<bool> claimWhatsNew() async =>
      await _methods.invokeMethod<bool>('claimWhatsNew') ?? false;
  static Future<void> exitApplication() =>
      _methods.invokeMethod('exitApplication');

  static Future<Map<dynamic, dynamic>> initialize() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>('initialize')) ?? {};
  static Future<Map<dynamic, dynamic>> getBootstrap() async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('getBootstrap') ?? {};

  static Future<Map<dynamic, dynamic>> refreshSubscription() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'refreshSubscription',
      )) ??
      {};

  static Future<List<dynamic>> selectServer(String id) async =>
      (await _methods.invokeMethod<List<dynamic>>('selectServer', {
        'id': id,
      })) ??
      const [];
  static Future<List<dynamic>> reorderServers(List<String> ids) async =>
      (await _methods.invokeMethod<List<dynamic>>('reorderServers', {
        'ids': ids,
      })) ??
      const [];
  static Future<List<dynamic>> updateServerProfile(
    String id,
    Map<String, Object?> values,
  ) async =>
      (await _methods.invokeMethod<List<dynamic>>('updateServerProfile', {
        'id': id,
        'values': values,
      })) ??
      const [];

  static Future<bool> refreshPublicIp() async =>
      await _methods.invokeMethod<bool>('refreshPublicIp') ?? false;
  static Future<Map<dynamic, dynamic>> getAetherProfile(String id) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('getAetherProfile', {
        'id': id,
      }) ??
      {};
  static Future<List<dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  }) async =>
      await _methods.invokeMethod<List<dynamic>>('saveAetherProfile', {
        'id': id,
        'name': name,
        'values': values,
      }) ??
      [];
  static Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  }) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'prepareAetherProfile',
        {'id': id, 'rescan': rescan},
      ) ??
      {};
  static Future<Map<dynamic, dynamic>> scanAetherDraft(
    Map<String, Object?> values,
  ) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('scanAetherDraft', {
        'values': values,
      }) ??
      {};
  static Future<Map<String, bool>> loadServerGroups() async =>
      await _methods.invokeMapMethod<String, bool>('loadServerGroups') ?? {};

  static Future<void> saveServerGroup(String group, bool expanded) =>
      _methods.invokeMethod<void>('saveServerGroup', {
        'group': group,
        'expanded': expanded,
      });

  static Future<Map<dynamic, dynamic>> aetherEndpointSuggestion(
    Map<String, Object?> values,
  ) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'getAetherEndpointSuggestion',
        {'values': values},
      ) ??
      {};
  static Future<Map<dynamic, dynamic>> diagnoseConnection({
    String? requestId,
  }) async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>('diagnoseConnection', {
        'requestId': requestId,
      }) ??
      {};
  static Future<void> cancelConnectionDiagnosis() =>
      _methods.invokeMethod('cancelConnectionDiagnosis');
  static Future<bool> cancelAetherPreparation() async =>
      await _methods.invokeMethod<bool>('cancelAetherPreparation') ?? false;
  static Future<Map<String, Object?>> renewAetherIdentity(String id) async =>
      Map<String, Object?>.from(
        await _methods.invokeMethod<Map>('renewAetherIdentity', {'id': id}) ??
            {},
      );
  static Future<Map<dynamic, dynamic>> measuredTraffic() async =>
      await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'getMeasuredTraffic',
      ) ??
      const {};
  static Future<Map<dynamic, dynamic>> deleteServer(String id) async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>('deleteServer', {
        'id': id,
      })) ??
      {};
  static Future<Map<dynamic, dynamic>> restoreDeletedServers() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'restoreDeletedServers',
      )) ??
      {};
  static Future<void> connect(String? id) =>
      _methods.invokeMethod('connect', {'id': id});
  static Future<void> disconnect() => _methods.invokeMethod('disconnect');
  static Future<void> restartService() =>
      _methods.invokeMethod('restartService');
  static Future<String> requestQuickSettingsTile() async =>
      await _methods.invokeMethod<String>('requestQuickSettingsTile') ??
      'manual';
  static Future<bool> batteryOptimizationStatus() async =>
      await _methods.invokeMethod<bool>('batteryOptimizationStatus') ?? false;
  static Future<void> openBatteryOptimizationSettings() =>
      _methods.invokeMethod('openBatteryOptimizationSettings');
  static Future<void> pingServer(String id) =>
      _methods.invokeMethod('pingServer', {'id': id});
  static Future<void> pingAll() => _methods.invokeMethod('pingAll');
  static Future<void> tcpPingAll() => _methods.invokeMethod('tcpPingAll');
  static Future<void> cancelPing() => _methods.invokeMethod('cancelPing');

  static Future<Map<dynamic, dynamic>> updateSettings(
    Map<String, Object?> values,
  ) async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'updateSettings',
        values,
      )) ??
      {};

  static Future<Map<dynamic, dynamic>> resetSettings() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>('resetSettings')) ??
      {};

  static Future<List<dynamic>> getLogs() async =>
      (await _methods.invokeMethod<List<dynamic>>('getLogs')) ?? const [];
  static Future<void> clearLogs() => _methods.invokeMethod('clearLogs');
  static Future<void> openTelegram() => _methods.invokeMethod('openTelegram');
  static Future<void> openExternalUrl(String url) =>
      _methods.invokeMethod('openExternalUrl', {'url': url});
  static Future<List<String>> supportedAbis() async =>
      (await _methods.invokeMethod<List<dynamic>>(
        'supportedAbis',
      ))?.map((value) => '$value').toList(growable: false) ??
      const [];
  static Future<List<Map<dynamic, dynamic>>> installedApps() async =>
      (await _methods.invokeMethod<List<dynamic>>(
        'getInstalledApps',
      ))?.whereType<Map>().toList(growable: false) ??
      const [];
  static Future<Map<dynamic, dynamic>> startUpdateDownload({
    required String url,
    required int size,
    required String name,
    required String version,
    String? sha256,
  }) async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'startUpdateDownload',
        {
          'url': url,
          'size': size,
          'name': name,
          'version': version,
          'sha256': sha256,
        },
      )) ??
      {};
  static Future<Map<dynamic, dynamic>> getUpdateDownload() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'getUpdateDownload',
      )) ??
      {};
  static Future<Map<dynamic, dynamic>> resumeUpdateDownload() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'resumeUpdateDownload',
      )) ??
      {};
  static Future<Map<dynamic, dynamic>> cancelUpdateDownload() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'cancelUpdateDownload',
      )) ??
      {};
  static Future<Map<dynamic, dynamic>> deleteUpdateDownload() async =>
      (await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'deleteUpdateDownload',
      )) ??
      {};
  static Future<void> installDownloadedUpdate() =>
      _methods.invokeMethod('installDownloadedUpdate');
  static Future<void> recordTelegramDecision(String decision) =>
      _methods.invokeMethod('recordTelegramDecision', {'decision': decision});
  static Future<void> recordFlutterError(String message) =>
      _methods.invokeMethod('recordFlutterError', {'message': message});
}
