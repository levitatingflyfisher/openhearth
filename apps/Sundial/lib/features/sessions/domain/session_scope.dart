// lib/features/sessions/domain/session_scope.dart

/// Explicit audience scope for a logged outdoor session.
///
/// Replaces overloading SQL `NULL` on `sessions.profile_id` for three
/// incompatible concepts: shared family sessions (`household`), solo member
/// sessions (`profile`), and sessions orphaned by profile deletion
/// (`unassigned`).
abstract final class SessionScope {
  /// Shared household session ("Everyone"): visible in every member's filtered
  /// view and counted once in household totals. `profileId` must be null.
  static const String household = 'household';

  /// Session attributed to a single profile. `profileId` must be non-null.
  static const String profile = 'profile';

  /// Session whose owning profile was deleted. Preserved in household-wide
  /// totals and unfiltered history, but excluded from surviving members'
  /// personal views. `profileId` must be null.
  static const String unassigned = 'unassigned';

  static const Set<String> all = {household, profile, unassigned};

  static bool isValid(String value) => all.contains(value);

  /// Infers the canonical scope for legacy v1-v3 records that predate the
  /// explicit `scope` column.
  static String inferFromProfileId(String? profileId) =>
      profileId == null ? household : profile;
}
