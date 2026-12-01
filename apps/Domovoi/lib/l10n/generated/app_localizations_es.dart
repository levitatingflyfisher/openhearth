// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppLocalizationsEs extends AppLocalizations {
  AppLocalizationsEs([String locale = 'es']) : super(locale);

  @override
  String get appTitle => 'OpenHearth Domovoi';

  @override
  String get tabModelVault => 'Boveda de Modelos';

  @override
  String get tabCloudAssist => 'Asistencia en la Nube';

  @override
  String get tabSettings => 'Ajustes';

  @override
  String get navVault => 'Boveda';

  @override
  String get navAssist => 'Asistencia';

  @override
  String get navSettings => 'Ajustes';

  @override
  String get modeOnDeviceOnly => 'Solo en el dispositivo';

  @override
  String get modeCloudAssist => 'Asistencia en la nube';

  @override
  String get onDeviceSummary =>
      'Nada sale de este dispositivo. Toda la IA funciona localmente.';

  @override
  String get cloudAssistNotice =>
      'Asistencia en la nube envia indicaciones al proveedor de IA que elijas. La redaccion automatica oculta nombres guardados y patrones numericos (tarjetas, SSN, telefonos, correos), pero no puede detectar todo.';

  @override
  String get idleMemoryGuard => 'Control de memoria inactiva';

  @override
  String idleMbTag(int mb) {
    return '$mb MB inactivo';
  }

  @override
  String lruUnloadTag(int seconds) {
    return 'Descarga LRU ${seconds}s';
  }

  @override
  String get onTrimMemoryReady => 'onTrimMemory listo';

  @override
  String get unloadNow => 'Descargar ahora';

  @override
  String get modelZooHeader => 'OpenHearth Model Zoo (v0-models)';

  @override
  String get statusTraining => 'Entrenando';

  @override
  String get statusReady => 'Listo';

  @override
  String get statusNotInstalled => 'No instalado';

  @override
  String get removeModel => 'Quitar modelo';

  @override
  String get installModel => 'Instalar modelo';

  @override
  String get alwaysOnDevice => 'Siempre en el dispositivo';

  @override
  String get alwaysOnDeviceSummary =>
      'Las carpetas y bovedas bloqueadas nunca salen de este dispositivo.';

  @override
  String get zoneLucidaLocked => 'Lucida Bloqueado';

  @override
  String get zoneFolioVault => 'Boveda Folio';

  @override
  String get zoneBulwarkSecrets => 'Secretos Bulwark';

  @override
  String get pathAKeyVault => 'Via A: Boveda de claves';

  @override
  String get pathBShareBridge => 'Via B: Puente para compartir';

  @override
  String get pathCHomeStove => 'Via C: Estufa local';

  @override
  String get storedInKeystore => 'Guardado cifrado en Android Keystore.';

  @override
  String get apiKeyLabel => 'Clave API';

  @override
  String get cancelAction => 'Cancelar';

  @override
  String get saveKeyAction => 'Guardar clave';

  @override
  String keySavedBadge(String badge) {
    return '$badge · Clave guardada';
  }

  @override
  String get updateAction => 'Actualizar';

  @override
  String get addKeyAction => 'Agregar clave';

  @override
  String get removeAction => 'Quitar';

  @override
  String get reviewBeforeSending => 'Revisar antes de enviar';

  @override
  String get reviewBeforeSendingNotice =>
      'La redaccion automatica oculta nombres guardados y patrones numericos (tarjetas, SSN, telefonos, correos), pero no puede detectar todo. Revisa y recorta el texto saliente abajo.';

  @override
  String get approveAndShare => 'Aprobar y compartir';

  @override
  String get approveAndSend => 'Aprobar y enviar';

  @override
  String approvedOutboundReady(int count) {
    return 'Texto saliente aprobado ($count caracteres).';
  }

  @override
  String get shareBridgeSummary =>
      '\$0 clave API. Oculta automaticamente nombres guardados y patrones numericos antes de compartir a Claude, ChatGPT o Gemini, y restaura los nombres localmente.';

  @override
  String get textToReviewAndRedact => 'Texto para revisar y redactar';

  @override
  String get reviewAndShare => 'Revisar y compartir';

  @override
  String get pasteReply => 'Pegar respuesta';

  @override
  String get restoreNames => 'Restaurar nombres';

  @override
  String get noJsonBlockFound =>
      'No se encontro ningun bloque ---OH-JSON--- en el texto pegado.';

  @override
  String portTag(int port) {
    return 'Puerto $port';
  }

  @override
  String get pairedStatus => 'Emparejado';

  @override
  String get notPairedStatus => 'Sin emparejar';

  @override
  String get stoveQrOrIp => 'QR o IP de Estufa';

  @override
  String get householdPhraseOptional => 'Frase familiar (opcional)';

  @override
  String get pairStove => 'Emparejar Estufa';

  @override
  String get unpairAction => 'Desemparejar';

  @override
  String get exactOutboundPreview => 'Vista previa exacta de salida';

  @override
  String get editOrTrimOutbound => 'Editar o recortar texto saliente';

  @override
  String get appearanceTitle => 'Apariencia';

  @override
  String get themeSystem => 'Sistema';

  @override
  String get themeLight => 'Claro';

  @override
  String get themeDark => 'Oscuro';

  @override
  String get familyDictionaryTitle => 'Diccionario familiar';

  @override
  String get familyNamesNotice =>
      'Los nombres guardados se ocultan como [PERSON_N] antes de enviar.';

  @override
  String get addFamilyNameLabel => 'Agregar nombre familiar';

  @override
  String get addNameAction => 'Agregar nombre';

  @override
  String get storeAliasesNotice =>
      'Los nombres de tiendas guardados se ocultan como [STORE_N] antes de enviar.';

  @override
  String get addStoreAliasLabel => 'Agregar tienda';

  @override
  String get addStoreAction => 'Agregar tienda';
}
