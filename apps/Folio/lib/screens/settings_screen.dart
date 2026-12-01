import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../state/folio_providers.dart';

/// Backup, encryption, vault lock, theme, and recently-deleted recovery screen.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final vaultState = ref.watch(folioVaultProvider);
    final themePref = ref.watch(folioThemeModeProvider);
    final ocrEngine = ref.watch(ocrExtractorProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Vault Settings & Backup'),
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Vault security & offline status
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          vaultState.isUnlocked
                              ? Icons.verified_user_outlined
                              : Icons.lock_outline,
                          color: vaultState.isUnlocked
                              ? roles.success
                              : roles.warningIcon,
                        ),
                        const SizedBox(width: OhSpacing.sm),
                        Expanded(
                          child: Text(
                            vaultState.isUnlocked
                                ? 'Encrypted Local Vault Unlocked'
                                : 'Vault Locked',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Text(
                      'Cipher: ChaCha20-Poly1305 AEAD | HKDF domain: folio\n'
                      'Network: Private & offline (no internet permission)\n'
                      'OCR Engine: ${ocrEngine.engineName}\n'
                      'Stored: ${vaultState.documents.length} '
                      '${vaultState.documents.length == 1 ? 'document' : 'documents'}, '
                      '${vaultState.savedSignatures.length} '
                      '${vaultState.savedSignatures.length == 1 ? 'saved signature' : 'saved signatures'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.md),
                    OutlinedButton.icon(
                      key: const Key('toggle_vault_lock_button'),
                      onPressed: () async {
                        final notifier = ref.read(folioVaultProvider.notifier);
                        if (vaultState.isUnlocked) {
                          notifier.lockVault();
                        } else {
                          await notifier.unlockVault();
                        }
                      },
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: Icon(
                        vaultState.isUnlocked
                            ? Icons.lock_outline
                            : Icons.lock_open_outlined,
                      ),
                      label: Text(
                        vaultState.isUnlocked
                            ? 'Lock Vault Now'
                            : 'Unlock Vault',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Appearance selector
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OhSpacing.sm,
                vertical: OhSpacing.xs,
              ),
              child: Text('Appearance', style: theme.textTheme.titleSmall),
            ),
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              children: [
                for (final pref in OhThemeModePreference.values)
                  ChoiceChip(
                    selected: themePref == pref,
                    avatar: Icon(pref.icon, size: 18),
                    label: Text(pref.label),
                    onSelected: (_) => ref
                        .read(folioThemeModeProvider.notifier)
                        .setPreference(pref),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.md),

            // Shared OpenHearth encrypted backup section (sanctuary_backup_ui)
            const BackupSettingsSection(title: 'Encrypted Backup (.ohbk)'),

            // Recently deleted recovery section
            if (vaultState.deletedDocuments.isNotEmpty) ...[
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: OhSpacing.md,
                  vertical: OhSpacing.sm,
                ),
                child: Text(
                  'Recently Deleted (${vaultState.deletedDocuments.length})',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              for (final deleted in vaultState.deletedDocuments)
                Card(
                  margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(deleted.title, style: theme.textTheme.titleMedium),
                        const SizedBox(height: OhSpacing.xs),
                        Text(
                          deleted.category.label,
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: OhSpacing.sm),
                        Wrap(
                          spacing: OhSpacing.sm,
                          runSpacing: OhSpacing.sm,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => ref
                                  .read(folioVaultProvider.notifier)
                                  .restoreDocument(deleted.id),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.restore),
                              label: const Text('Restore'),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                final confirmed = await showOhConfirm(
                                  context,
                                  title: 'Permanently delete "${deleted.title}"?',
                                  message:
                                      'This shreds the encrypted blob from local storage and cannot be undone.',
                                  confirmLabel: 'Purge document',
                                  destructive: true,
                                );
                                if (confirmed) {
                                  await ref
                                      .read(folioVaultProvider.notifier)
                                      .purgeDocument(deleted.id);
                                }
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: roles.urgency,
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.delete_forever_outlined),
                              label: const Text('Purge'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
