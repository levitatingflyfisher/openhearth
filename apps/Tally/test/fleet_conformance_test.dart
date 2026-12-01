import 'package:oh_fleet_conformance/oh_fleet_conformance.dart';

/// OpenHearth Tally Receipt Scanner fleet conformance posture.
///
/// Enforces canonical design tokens (C1), encrypted backup envelope & startup
/// maintenance (C2), size budgets (C3), strict ZERO Android permissions (C4),
/// primary-action reachability sweep (C5), bundled font coverage (C7),
/// icon button safety (C8), friendly error states (C10), strict top-bar
/// labels (C11), accent contrast vs urgency (C12), snackbar persist policy
/// (C14), and pinned crypto versions (C15).
void main() => runFleetConformance(const FleetAppConfig(
      appId: 'tally',
      styleTier: StyleTier.full,
      // Ghost-tier guarantee: ZERO Android permissions declared.
      androidPermissions: {},
      primaryActionScreens: {'HomeScreen', 'CaptureScreen'},
      checks: {
        FleetCheck.c1Style,
        FleetCheck.c2Backup,
        FleetCheck.c3Budgets,
        FleetCheck.c4Permissions,
        FleetCheck.c5PrimaryScreens,
        FleetCheck.c7Fonts,
        FleetCheck.c8IconButtons,
        FleetCheck.c10RawErrors,
        FleetCheck.c11StrictBarLabels,
        FleetCheck.c12AccentVsError,
        FleetCheck.c14SnackBarPersist,
        FleetCheck.c15CryptoPins,
      },
    ));
