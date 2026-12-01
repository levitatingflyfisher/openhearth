import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import 'package:peckish/features/recipe_scanner/data/recipe_card_ocr.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_card_parser.dart';

/// Deterministic offline recipe card text parser.
final recipeCardParserProvider =
    Provider.autoDispose<RecipeCardParser>((_) => const RecipeCardParser());

/// Pluggable local OCR extractor (defaults to the offline manual fallback
/// until a local DocTR / Tesseract-5 engine is registered).
final recipeCardOcrProvider = Provider.autoDispose<RecipeCardOcrExtractor>(
  (_) => const ManualFallbackOcrExtractor(),
);

/// Photo picker callback for camera capture or gallery import. Overridable in
/// widget tests without real camera hardware.
typedef RecipeCardPhotoPicker = Future<String?> Function({
  required bool fromCamera,
});

final recipeCardPhotoPickerProvider =
    Provider.autoDispose<RecipeCardPhotoPicker>((_) => _pickRecipeCardPhoto);

Future<String?> _pickRecipeCardPhoto({required bool fromCamera}) async {
  final picker = ImagePicker();
  if (fromCamera) {
    try {
      final shot = await picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 2048,
        maxHeight: 2048,
      );
      return shot?.path;
    } catch (_) {
      final chosen = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
      );
      return chosen?.path;
    }
  }
  final chosen = await picker.pickImage(
    source: ImageSource.gallery,
    maxWidth: 2048,
    maxHeight: 2048,
  );
  return chosen?.path;
}
