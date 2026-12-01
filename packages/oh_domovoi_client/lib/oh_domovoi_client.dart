/// Signature-locked Android AIDL + SharedMemory client for OpenHearth Domovoi.
///
/// Ghost-tier apps depend on this package to reach the on-phone Domovoi shared
/// model vault and opt-in Family Data Airlock without ever declaring
/// `android.permission.INTERNET`.
library;

export 'package:domovoi/domovoi.dart'
    show
        AskException,
        Brain,
        ClearanceZone,
        DomovoiModelIds,
        FamilyDataAirlock,
        NeverLeaveZoneException,
        RedactionHit,
        ScrubResult,
        buildShareSheetPacket;

export 'src/domovoi_client.dart';
export 'src/method_channel_transport.dart';
