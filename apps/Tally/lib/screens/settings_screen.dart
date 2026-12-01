import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../models/receipt.dart';
import '../state/tally_providers.dart';

/// Settings, Glean export defaults, and encrypted `.ohbk` backup screen.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _journalFileController;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(tallySettingsProvider);
    _journalFileController =
        TextEditingController(text: settings.gleanJournalFileName);
  }

  @override
  void dispose() {
    _journalFileController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(tallySettingsProvider);
    final activeReceipts = computeActiveReceipts(ref.watch(receiptsProvider));
    final exampleCount =
        activeReceipts.where((r) => r.isExampleOrLegacySample).length;
    final themePref = ref.watch(themeModePreferenceProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          OhBarActions(
            children: [
              OhThemeToggle(
                value: themePref,
                onChanged: (pref) => ref
                    .read(themeModePreferenceProvider.notifier)
                    .setPreference(pref),
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: OhSpacing.xs),
              child: Semantics(
                header: true,
                child: Text(
                  'Glean export defaults',
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(OhSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String>(
                      key: const Key('settings_payment_account_dropdown'),
                      isExpanded: true,
                      initialValue: PaymentAccounts.presets
                              .contains(settings.defaultPaymentAccount)
                          ? settings.defaultPaymentAccount
                          : PaymentAccounts.creditCard,
                      decoration: const InputDecoration(
                        labelText: 'Default payment account',
                      ),
                      items: [
                        for (final acct in PaymentAccounts.presets)
                          DropdownMenuItem(
                            value: acct,
                            child: Text(
                              acct,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          ref.read(tallySettingsProvider.notifier).update(
                                settings.copyWith(defaultPaymentAccount: val),
                              );
                        }
                      },
                    ),
                    const SizedBox(height: OhSpacing.md),
                    TextField(
                      key: const Key('settings_journal_filename_field'),
                      controller: _journalFileController,
                      decoration: const InputDecoration(
                        labelText: 'Default .journal filename',
                        hintText: 'tally-receipts.journal',
                      ),
                      onSubmitted: (value) {
                        final cleaned = value.trim();
                        if (cleaned.isNotEmpty) {
                          ref.read(tallySettingsProvider.notifier).update(
                                settings.copyWith(
                                  gleanJournalFileName: cleaned,
                                ),
                              );
                        }
                      },
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Allocate tax proportionally'),
                      subtitle: const Text(
                        'Distributes sales tax across item categories to the cent',
                      ),
                      value: settings.allocateTaxProportionally,
                      onChanged: (val) => ref
                          .read(tallySettingsProvider.notifier)
                          .update(
                            settings.copyWith(allocateTaxProportionally: val),
                          ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Include itemized comments'),
                      subtitle: const Text(
                        'Adds scanned item names as hledger posting comments',
                      ),
                      value: settings.includeItemizedComments,
                      onChanged: (val) => ref
                          .read(tallySettingsProvider.notifier)
                          .update(
                            settings.copyWith(includeItemizedComments: val),
                          ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),
            const BackupSettingsSection(
              title: 'Encrypted backup (.ohbk)',
            ),
            if (exampleCount > 0) ...[
              const SizedBox(height: OhSpacing.md),
              Card(
                child: ListTile(
                  key: const Key('settings_remove_examples_tile'),
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('Remove sample receipts'),
                  subtitle: Text(
                    exampleCount == 1
                        ? '1 sample receipt (your own receipts stay untouched)'
                        : '$exampleCount sample receipts (your own receipts stay untouched)',
                  ),
                  trailing: TextButton(
                    key: const Key('settings_remove_examples_button'),
                    onPressed: () async {
                      await ref
                          .read(receiptsProvider.notifier)
                          .removeExampleReceipts();
                    },
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('Remove'),
                  ),
                ),
              ),
            ],
            const SizedBox(height: OhSpacing.md),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(OhSpacing.md),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.shield_outlined, color: roles.success),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Ghost-tier privacy',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: roles.textPrimary,
                            ),
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          Text(
                            'Zero network permissions. All receipt text parsing, Glean .journal export, and household-keyed Courier encryption run locally.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
