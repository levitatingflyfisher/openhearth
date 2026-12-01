import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import 'package:peckish/core/providers/core_providers.dart';
import 'package:peckish/features/ai/on_device/food_net.dart';
import 'package:peckish/features/ai/on_device/food_net_provider.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_scanner_providers.dart';
import 'package:peckish/features/recipe_scanner/domain/scanned_recipe.dart';
import 'package:peckish/shared/extensions/qty_format.dart';
import 'package:peckish/shared/theme/app_colors.dart';
import 'package:peckish/shared/theme/app_spacing.dart';
import 'package:peckish/shared/widgets/input_modal.dart';
import 'package:peckish/shared/widgets/undo_host.dart';

/// Offline Recipe Card Scanner: turn a photo or transcription of a paper or
/// handwritten family recipe card into a scaled recipe in Peckish's recipe box
/// and push checked ingredients directly to the grocery list.
class RecipeCardScannerScreen extends ConsumerStatefulWidget {
  const RecipeCardScannerScreen({super.key, this.initialText});

  /// Optional pre-filled card text (useful for sharing text in or testing).
  final String? initialText;

  @override
  ConsumerState<RecipeCardScannerScreen> createState() =>
      _RecipeCardScannerScreenState();
}

class _RecipeCardScannerScreenState
    extends ConsumerState<RecipeCardScannerScreen> {
  static const List<double> _scaleOptions = [0.5, 1.0, 2.0, 3.0];

  static const Map<GroceryAisle, String> _aisleNames = {
    GroceryAisle.produce: 'Produce',
    GroceryAisle.meat: 'Meat & fish',
    GroceryAisle.dairy: 'Dairy & eggs',
    GroceryAisle.bakery: 'Bakery',
    GroceryAisle.frozen: 'Frozen',
    GroceryAisle.pantry: 'Pantry',
    GroceryAisle.other: 'Everything else',
  };

  static const String _sampleCardText = '''Grandma’s Sunday Rolls
From: Grandma Clara
Prep: 25 min | Cook: 20 min | Serves: 12 | 375 F

Ingredients:
3 1/2 cups all-purpose flour, sifted
1 cup warm milk
1/4 cup unsalted butter, melted
2 tbsp honey
1 tsp kosher salt
1 egg, beaten

Directions:
1. Preheat oven to 375 F and grease a 9x13 baking pan.
2. Whisk warm milk, melted butter, honey, and beaten egg in a large bowl.
3. Stir in flour and salt until a soft dough forms, then knead 5 minutes.
4. Shape into 12 rolls, let rise 30 minutes, and bake 20 minutes until golden.''';

  late final TextEditingController _rawController;
  ScannedRecipe? _parsed;
  double _scale = 1.0;

  /// Indices of `_parsed!.ingredients` selected to push to the grocery list.
  final Set<int> _selectedIndices = <int>{};

  String? _photoPath;
  bool _readingPhoto = false;
  String? _statusMessage;
  String? _savedRecipeId;

  @override
  void initState() {
    super.initState();
    _rawController = TextEditingController(text: widget.initialText ?? '');
    if (widget.initialText != null && widget.initialText!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _parseCard();
      });
    }
  }

  @override
  void dispose() {
    _rawController.dispose();
    super.dispose();
  }

  Future<void> _capturePhoto({required bool fromCamera}) async {
    setState(() {
      _readingPhoto = true;
      _statusMessage = null;
    });
    try {
      final picker = ref.read(recipeCardPhotoPickerProvider);
      final path = await picker(fromCamera: fromCamera);
      if (!mounted) return;
      if (path == null || path.trim().isEmpty) {
        setState(() => _readingPhoto = false);
        return;
      }
      _photoPath = path;
      final ocr = ref.read(recipeCardOcrProvider);
      final result = await ocr.extractText(path);
      if (!mounted) return;
      if (result.hasText) {
        _rawController.text = result.text;
        _parseCard(notice: 'Read card text with ${result.engineName}.');
      } else {
        setState(() {
          _statusMessage = result.notice ??
              'Photo attached. Paste or type the card text below to parse it.';
        });
      }
    } catch (e, st) {
      developer.log(
        'recipe card photo capture failed',
        name: 'peckish.recipe_scanner',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _statusMessage =
            'Couldn’t read that photo. You can paste or type the card text below.';
      });
    } finally {
      if (mounted) {
        setState(() => _readingPhoto = false);
      }
    }
  }

  void _parseCard({String? notice}) {
    final raw = _rawController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _statusMessage = 'Paste or type a recipe card above first.';
      });
      return;
    }
    final parser = ref.read(recipeCardParserProvider);
    final result = parser.parse(raw);
    setState(() {
      _parsed = result;
      _scale = 1.0;
      _savedRecipeId = null;
      _selectedIndices
        ..clear()
        ..addAll([
          for (var i = 0; i < result.ingredients.length; i++)
            if (!result.ingredients[i].isPantryStaple) i,
        ]);
      _statusMessage = notice;
    });
  }

  void _loadSample() {
    _rawController.text = _sampleCardText;
    _parseCard(notice: 'Sample card loaded. Edit or scale any line below.');
  }

  void _selectAllIngredients() {
    final parsed = _parsed;
    if (parsed == null) return;
    setState(() {
      _selectedIndices
        ..clear()
        ..addAll(List.generate(parsed.ingredients.length, (i) => i));
    });
  }

  void _skipStaples() {
    final parsed = _parsed;
    if (parsed == null) return;
    setState(() {
      _selectedIndices
        ..clear()
        ..addAll([
          for (var i = 0; i < parsed.ingredients.length; i++)
            if (!parsed.ingredients[i].isPantryStaple) i,
        ]);
    });
  }

  Future<void> _editRecipeDetails() async {
    final current = _parsed;
    if (current == null) return;
    final edited = await showInputDialog<_EditedCardDetails>(
      context,
      builder: (_) => _EditDetailsDialog(
        title: current.title,
        attribution: current.attribution ?? '',
        servings: current.servings == null ? '' : formatQty(current.servings!),
      ),
    );
    if (edited == null || !mounted) return;
    setState(() {
      _parsed = current.copyWith(
        title: edited.title.isEmpty ? current.title : edited.title,
        attribution: edited.attribution.isEmpty ? null : edited.attribution,
        clearAttribution: edited.attribution.isEmpty,
        servings: double.tryParse(edited.servings),
        clearServings: edited.servings.trim().isEmpty,
      );
      _savedRecipeId = null;
    });
  }

  Future<void> _editIngredient(int index) async {
    final current = _parsed;
    if (current == null || index < 0 || index >= current.ingredients.length) {
      return;
    }
    final ing = current.ingredients[index];
    final edited = await showInputDialog<ParsedIngredient>(
      context,
      builder: (_) => _EditIngredientDialog(ingredient: ing),
    );
    if (edited == null || !mounted) return;
    final nextList = List<ParsedIngredient>.of(current.ingredients);
    nextList[index] = edited;
    setState(() {
      _parsed = current.copyWith(ingredients: nextList);
      _savedRecipeId = null;
    });
  }

  Future<void> _saveToRecipeBox() async {
    final current = _parsed;
    if (current == null) return;
    final repo = ref.read(recipeRepositoryProvider);
    final recipe = current.toRecipe(scale: _scale, id: _savedRecipeId);
    if (_savedRecipeId == null) {
      await repo.create(recipe);
    } else {
      await repo.update(recipe);
    }
    if (!mounted) return;
    setState(() {
      _savedRecipeId = recipe.id;
      _statusMessage = 'Saved “${recipe.title}” to your Recipe Box.';
    });
  }

  Future<void> _addSelectedToGroceries() async {
    final current = _parsed;
    if (current == null || _selectedIndices.isEmpty) return;
    final lines = <String>[
      for (var i = 0; i < current.ingredients.length; i++)
        if (_selectedIndices.contains(i))
          current.ingredients[i].groceryLine(scale: _scale),
    ];
    final repo = ref.read(groceryRepositoryProvider);
    final undo = ref.read(undoControllerProvider);
    final inserted = await repo.addRecipeIngredients(
      lines,
      sourceRecipeId: _savedRecipeId,
    );
    if (!mounted) return;
    if (inserted.isEmpty) {
      setState(() {
        _statusMessage =
            'All selected ingredients are already on your grocery list.';
      });
      return;
    }
    final count = inserted.length;
    final msg = count == 1
        ? 'Added 1 ingredient to Groceries'
        : 'Added $count ingredients to Groceries';
    setState(() {
      _statusMessage = '$msg.';
    });
    undo.show(
      message: msg,
      onUndo: () => repo.removeIds(inserted),
    );
  }

  String _formatScaleLabel(double s) {
    if (s == 0.5) return '0.5x';
    return '${s.toInt()}x';
  }

  String _photoFilename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx == -1 ? normalized : normalized.substring(idx + 1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final foodNet = ref.watch(foodNetProvider).value;
    final parsed = _parsed;
    final scaled = parsed?.scaled(_scale);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Recipe Card Scanner'),
      ),
      body: OhPage(
        padding: EdgeInsets.zero,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Scan a photo or paste text from a paper recipe card. '
                'Everything parses offline on your device.',
                style: text.bodyMedium?.copyWith(
                  color: AppColors.secondaryText(context),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(140, 48),
                    ),
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: const Text('Take photo'),
                    onPressed: _readingPhoto
                        ? null
                        : () => _capturePhoto(fromCamera: true),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(140, 48),
                    ),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Pick photo'),
                    onPressed: _readingPhoto
                        ? null
                        : () => _capturePhoto(fromCamera: false),
                  ),
                ],
              ),
              if (_readingPhoto) ...[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'Reading recipe card photo...',
                        style: text.bodyMedium?.copyWith(
                          color: AppColors.secondaryText(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (_photoPath != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Attached photo: ${_photoFilename(_photoPath!)}',
                  style: text.bodySmall?.copyWith(
                    color: AppColors.secondaryText(context),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const ValueKey('scanner-raw-input'),
                controller: _rawController,
                maxLines: 8,
                minLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Recipe card text',
                  hintText: 'Paste, dictate, or type your card here...',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.description_outlined),
                    label: const Text('Load sample card'),
                    onPressed: _loadSample,
                  ),
                  if (_rawController.text.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () {
                        _rawController.clear();
                        setState(() {
                          _parsed = null;
                          _selectedIndices.clear();
                          _savedRecipeId = null;
                          _statusMessage = null;
                        });
                      },
                      child: const Text('Clear'),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              FilledButton.icon(
                key: const ValueKey('scanner-parse-btn'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                icon: const Icon(Icons.document_scanner_outlined),
                label: const Text('Parse recipe card'),
                onPressed: _parseCard,
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: AppSpacing.md),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _statusMessage!,
                    style: text.bodyMedium,
                  ),
                ),
              ],
              if (scaled != null && parsed != null) ...[
                const SizedBox(height: AppSpacing.xl),
                const Divider(),
                const SizedBox(height: AppSpacing.md),
                _buildParsedHeader(context, scaled),
                const SizedBox(height: AppSpacing.md),
                _buildScaleBar(context),
                const SizedBox(height: AppSpacing.lg),
                _buildIngredientsSection(context, parsed, foodNet),
                if (scaled.steps.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _buildStepsSection(context, scaled),
                ],
                const SizedBox(height: AppSpacing.lg),
                _buildPrimaryActions(context, parsed),
              ],
              const SizedBox(height: AppSpacing.xl),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildParsedHeader(BuildContext context, ScannedRecipe scaled) {
    final text = Theme.of(context).textTheme;
    final metaBadges = <String>[
      if (scaled.servings != null)
        '${formatQty(scaled.servings!)} servings',
      if (scaled.prepMinutes != null) 'Prep ${scaled.prepMinutes} min',
      if (scaled.cookMinutes != null) 'Cook ${scaled.cookMinutes} min',
      if (scaled.prepMinutes == null &&
          scaled.cookMinutes == null &&
          scaled.totalMinutes != null)
        'Total ${scaled.totalMinutes} min',
      if (scaled.ovenTemp != null) 'Oven ${scaled.ovenTemp!.format()}',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(scaled.title, style: text.headlineSmall),
            TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
              ),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit details'),
              onPressed: _editRecipeDetails,
            ),
          ],
        ),
        if (scaled.attribution != null &&
            scaled.attribution!.trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            'From ${scaled.attribution}',
            style: text.bodyMedium?.copyWith(
              color: AppColors.secondaryText(context),
            ),
          ),
        ],
        if (metaBadges.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              for (final badge in metaBadges)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(badge, style: text.bodyMedium),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildScaleBar(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Scale recipe', style: text.titleSmall),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final factor in _scaleOptions)
              _scale == factor
                  ? FilledButton(
                      key: ValueKey('scale-${_formatScaleLabel(factor)}'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(64, 48),
                      ),
                      onPressed: () => setState(() => _scale = factor),
                      child: Text(_formatScaleLabel(factor)),
                    )
                  : OutlinedButton(
                      key: ValueKey('scale-${_formatScaleLabel(factor)}'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(64, 48),
                      ),
                      onPressed: () => setState(() => _scale = factor),
                      child: Text(_formatScaleLabel(factor)),
                    ),
          ],
        ),
      ],
    );
  }

  Widget _buildIngredientsSection(
    BuildContext context,
    ScannedRecipe base,
    PeckishFoodNet? foodNet,
  ) {
    final text = Theme.of(context).textTheme;
    String? lastSection;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Ingredients (${_selectedIndices.length} of '
              '${base.ingredients.length} selected)',
              style: text.titleMedium,
            ),
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _selectAllIngredients,
              child: const Text('Select all'),
            ),
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _skipStaples,
              child: const Text('Skip staples'),
            ),
          ],
        ),
        if (base.ingredients.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text(
              'No ingredient lines found yet. Add lines under an '
              '“Ingredients:” heading above and parse again.',
              style: text.bodyMedium?.copyWith(
                color: AppColors.secondaryText(context),
              ),
            ),
          )
        else
          for (var i = 0; i < base.ingredients.length; i++) ...[
            if (base.ingredients[i].section != null &&
                base.ingredients[i].section != lastSection) ...[
              Builder(builder: (context) {
                lastSection = base.ingredients[i].section;
                return Padding(
                  padding: const EdgeInsets.only(
                    top: AppSpacing.md,
                    bottom: AppSpacing.xs,
                  ),
                  child: Text(
                    base.ingredients[i].section!,
                    style: text.titleSmall?.copyWith(color: AppColors.paprika),
                  ),
                );
              }),
            ],
            _buildIngredientRow(context, i, base.ingredients[i], foodNet),
          ],
      ],
    );
  }

  Widget _buildIngredientRow(
    BuildContext context,
    int index,
    ParsedIngredient ingredient,
    PeckishFoodNet? foodNet,
  ) {
    final text = Theme.of(context).textTheme;
    final checked = _selectedIndices.contains(index);
    final formatted = ingredient.format(scale: _scale);
    final aisle = PeckishFoodNet.classifyAisleOrFallback(
      ingredient.name.isEmpty ? formatted : ingredient.name,
      model: foodNet,
    );
    final aisleLabel = _aisleNames[aisle] ?? 'Other';
    final subLabel = ingredient.isPantryStaple
        ? '$aisleLabel · Pantry staple'
        : aisleLabel;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: InkWell(
              key: ValueKey('scanner-ingredient-$index'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() {
                if (checked) {
                  _selectedIndices.remove(index);
                } else {
                  _selectedIndices.add(index);
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppSpacing.sm,
                  horizontal: AppSpacing.xs,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: Icon(
                        checked
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        color: checked ? AppColors.sage : AppColors.stone,
                        size: 26,
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(formatted, style: text.bodyLarge),
                          Text(
                            subLabel,
                            style: text.bodySmall?.copyWith(
                              color: AppColors.secondaryText(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              key: ValueKey('scanner-edit-ingredient-$index'),
              tooltip: 'Edit ingredient',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _editIngredient(index),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepsSection(BuildContext context, ScannedRecipe scaled) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Steps', style: text.titleMedium),
        const SizedBox(height: AppSpacing.sm),
        for (final (idx, step) in scaled.steps.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${idx + 1}. ',
                  style: text.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.paprika,
                  ),
                ),
                Expanded(
                  child: Text(
                    step,
                    style: text.bodyLarge?.copyWith(height: 1.45),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPrimaryActions(BuildContext context, ScannedRecipe base) {
    final selectedCount = _selectedIndices.length;
    final groceryLabel = selectedCount == 0
        ? 'Add Ingredients to Grocery List'
        : 'Add $selectedCount Ingredients to Grocery List';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          key: const ValueKey('scanner-add-groceries-btn'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
          ),
          icon: const Icon(Icons.shopping_basket_outlined),
          label: Text(groceryLabel),
          onPressed: selectedCount > 0 ? _addSelectedToGroceries : null,
        ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          key: const ValueKey('scanner-save-recipe-btn'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
          ),
          icon: const Icon(Icons.menu_book_outlined),
          label: Text(
            _savedRecipeId == null ? 'Save to Recipe Box' : 'Update Recipe Box',
          ),
          onPressed: _saveToRecipeBox,
        ),
      ],
    );
  }
}

class _EditedCardDetails {
  const _EditedCardDetails({
    required this.title,
    required this.attribution,
    required this.servings,
  });

  final String title;
  final String attribution;
  final String servings;
}

class _EditDetailsDialog extends StatefulWidget {
  const _EditDetailsDialog({
    required this.title,
    required this.attribution,
    required this.servings,
  });

  final String title;
  final String attribution;
  final String servings;

  @override
  State<_EditDetailsDialog> createState() => _EditDetailsDialogState();
}

class _EditDetailsDialogState extends State<_EditDetailsDialog> {
  late final TextEditingController _title;
  late final TextEditingController _attribution;
  late final TextEditingController _servings;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.title);
    _attribution = TextEditingController(text: widget.attribution);
    _servings = TextEditingController(text: widget.servings);
  }

  @override
  void dispose() {
    _title.dispose();
    _attribution.dispose();
    _servings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit recipe details'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _attribution,
              decoration: const InputDecoration(
                labelText: 'Source note (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _servings,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Servings',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            _EditedCardDetails(
              title: _title.text.trim(),
              attribution: _attribution.text.trim(),
              servings: _servings.text.trim(),
            ),
          ),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _EditIngredientDialog extends StatefulWidget {
  const _EditIngredientDialog({required this.ingredient});

  final ParsedIngredient ingredient;

  @override
  State<_EditIngredientDialog> createState() => _EditIngredientDialogState();
}

class _EditIngredientDialogState extends State<_EditIngredientDialog> {
  late final TextEditingController _qty;
  late final TextEditingController _unit;
  late final TextEditingController _name;
  late final TextEditingController _prep;

  @override
  void initState() {
    super.initState();
    _qty = TextEditingController(
      text: widget.ingredient.quantity == null
          ? ''
          : formatQty(widget.ingredient.quantity!),
    );
    _unit = TextEditingController(text: widget.ingredient.unit ?? '');
    _name = TextEditingController(text: widget.ingredient.name);
    _prep = TextEditingController(text: widget.ingredient.prepNote ?? '');
  }

  @override
  void dispose() {
    _qty.dispose();
    _unit.dispose();
    _name.dispose();
    _prep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit ingredient'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('edit-ing-qty'),
              controller: _qty,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Quantity',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const ValueKey('edit-ing-unit'),
              controller: _unit,
              decoration: const InputDecoration(
                labelText: 'Unit (cup, tbsp, oz, g...)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const ValueKey('edit-ing-name'),
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'Ingredient name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const ValueKey('edit-ing-prep'),
              controller: _prep,
              decoration: const InputDecoration(
                labelText: 'Prep note (diced, melted...)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final qtyText = _qty.text.trim();
            final parsedQty = qtyText.isEmpty ? null : double.tryParse(qtyText);
            final unitText = _unit.text.trim();
            final prepText = _prep.text.trim();
            Navigator.of(context).pop(
              widget.ingredient.copyWith(
                quantity: parsedQty,
                clearQuantity: parsedQty == null,
                clearQuantityMax: true,
                unit: unitText.isEmpty ? null : unitText,
                clearUnit: unitText.isEmpty,
                name: _name.text.trim(),
                prepNote: prepText.isEmpty ? null : prepText,
                clearPrepNote: prepText.isEmpty,
              ),
            );
          },
          child: const Text('Apply'),
        ),
      ],
    );
  }
}
