#!/usr/bin/env python3
"""Train, INT8-quantize, verify, and benchmark PeckishFoodNet (ONNX opset 17).

CPU-only, <500 MB RAM, trained on Peckish's bundled CC0 USDA food database
(assets/food/usda_foods.json, 13,652 foods) plus household grocery lines.

Outputs:
  - assets/models/peckish_food_net_int8.onnx (~75 KB, opset 17, per-channel INT8)
  - test/fixtures/peckish_food_net_parity.json (exact onnxruntime parity vectors)
  - tool/food_net/metrics.json (held-out accuracy, Macro-F1, MAE, R2, 1T CPU latency)
"""

import hashlib
import json
import math
import os
import pathlib
import re
import time
from typing import List, Tuple

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper
import onnxruntime as ort

ROOT = pathlib.Path(__file__).resolve().parents[2]
USDA_PATH = ROOT / "assets" / "food" / "usda_foods.json"
MODEL_OUT = ROOT / "assets" / "models" / "peckish_food_net_int8.onnx"
PARITY_OUT = ROOT / "test" / "fixtures" / "peckish_food_net_parity.json"
METRICS_OUT = ROOT / "tool" / "food_net" / "metrics.json"

DIM = 2048
H1 = 96
H2 = 64
NUM_AISLES = 7
AISLE_NAMES = ["produce", "meat", "dairy", "bakery", "frozen", "pantry", "other"]
MACRO_SCALE = np.array([900.0, 100.0, 100.0, 100.0], dtype=np.float32)

UNIT_STOPWORDS = {
    "lb", "lbs", "pound", "pounds", "oz", "ounce", "ounces", "g", "kg", "ml",
    "l", "cup", "cups", "tbsp", "tsp", "can", "cans", "bag", "bags", "box",
    "boxes", "pkg", "pack", "packs", "package", "bunch", "head", "clove",
    "cloves", "slice", "slices", "jar", "bottle", "stick", "sticks", "large",
    "medium", "small", "fresh", "organic", "whole", "raw", "unprepared",
    "nfs", "ns", "of", "the", "a", "an", "and", "or", "with", "without",
    "added", "regular", "style", "commercial", "prepared", "cooked",
}


def fnv1a_32(text: str) -> int:
    h = 2166136261
    for b in text.encode("utf-8"):
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def tokenize_clean(line: str) -> List[str]:
    cleaned = re.sub(r"[^a-z0-9]+", " ", line.lower()).strip()
    if not cleaned:
        return []
    raw_tokens = cleaned.split()
    kept = []
    for i, t in enumerate(raw_tokens):
        if re.fullmatch(r"\d+x?", t):
            continue
        if t in UNIT_STOPWORDS and len(raw_tokens) > 1:
            continue
        kept.append(t)
    return kept if kept else raw_tokens


def featurize(line: str) -> np.ndarray:
    vec = np.zeros(DIM, dtype=np.float32)
    tokens = tokenize_clean(line)
    if not tokens:
        return vec

    def add_feat(key: str, weight: float) -> None:
        h = fnv1a_32(key)
        idx = h & (DIM - 1)
        sign = 1.0 if ((h >> 10) & 1) == 0 else -1.0
        vec[idx] += sign * weight

    for i, w in enumerate(tokens):
        add_feat(f"w:{w}", 2.0)
        if i + 1 < len(tokens):
            add_feat(f"b:{w}_{tokens[i + 1]}", 1.5)
        if len(w) >= 2:
            padded = f"^{w}$"
            for k in range(len(padded) - 2):
                add_feat(f"c3:{padded[k:k+3]}", 0.7)
            for k in range(len(padded) - 3):
                add_feat(f"c4:{padded[k:k+4]}", 0.8)

    norm = float(np.linalg.norm(vec))
    if norm > 1e-8:
        vec /= norm
    return vec


# Existing Peckish 95-word keyword baseline (for honest before/after comparison)
_KW_FROZEN = ["frozen", "ice cream", "popsicle"]
_KW_PRODUCE = [
    "apple", "banana", "orange", "lemon", "lime", "berr", "grape", "melon",
    "peach", "pear", "plum", "mango", "avocado", "tomato", "potato", "onion",
    "garlic", "carrot", "celery", "pepper", "lettuce", "spinach", "kale",
    "broccoli", "cauliflower", "cabbage", "cucumber", "zucchini", "squash",
    "mushroom", "corn", "green bean", "pea", "herb", "cilantro", "parsley",
    "basil", "ginger", "salad",
]
_KW_MEAT = [
    "beef", "chicken", "turkey", "pork", "ham", "bacon", "sausage", "steak",
    "lamb", "fish", "salmon", "tuna", "shrimp", "meat",
]
_KW_DAIRY = [
    "milk", "cheese", "cheddar", "mozzarella", "parmesan", "yogurt", "butter",
    "cream", "egg", "sour cream",
]
_KW_BAKERY = [
    "bread", "tortilla", "bun", "roll", "bagel", "muffin", "croissant",
    "pita", "naan",
]
_KW_PANTRY = [
    "flour", "sugar", "salt", "rice", "pasta", "noodle", "bean", "lentil",
    "oil", "vinegar", "sauce", "salsa", "broth", "stock", "canned", "cereal",
    "oat", "honey", "syrup", "spice", "cumin", "paprika", "cinnamon",
    "vanilla", "chocolate", "nut", "peanut", "almond", "chip", "cracker",
    "jam", "jelly",
]


def keyword_baseline(line: str) -> int:
    l = line.lower()
    if any(w in l for w in _KW_FROZEN):
        return 4
    if any(w in l for w in _KW_BAKERY):
        return 3
    if any(w in l for w in _KW_DAIRY):
        return 2
    if any(w in l for w in _KW_MEAT):
        return 1
    if any(w in l for w in _KW_PRODUCE):
        return 0
    if any(w in l for w in _KW_PANTRY):
        return 5
    return 6


# High-precision USDA taxonomy + household aisle oracle for training labels
FROZEN_CUES = (
    "frozen", "ice cream", "ice creams", "popsicle", "gelato", "sorbet",
    "sherbet", "fudge bar", "frozen yogurt", "tv dinner", "hot pocket",
    "tater tot", "hash brown", "fish stick", "pizza rolls", "eggo",
    "waffle, frozen", "frozen meal", "frozen dinner", "frozen pizza",
)
BAKERY_CUES = (
    "bread", "roll,", "rolls,", "bagel", "muffin", "croissant", "tortilla",
    "pita", "naan", "brioche", "ciabatta", "focaccia", "challah", "baguette",
    "sourdough", "biscuit", "scone", "danish", "donut", "doughnut", "pastry",
    "bun,", "buns,", "english muffin", "flatbread", "lavash", "pie crust",
    "cake,", "cupcake", "brownie", "cinnamon roll", "cornbread", "matzo",
)
DAIRY_CUES = (
    "milk", "cheese", "yogurt", "butter", "cream", "egg", "eggs",
    "ricotta", "brie", "feta", "gouda", "gruyere", "provolone", "swiss",
    "cheddar", "mozzarella", "parmesan", "asiago", "cottage cheese", "kefir",
    "ghee", "half and half", "buttermilk", "whey", "tzatziki", "mascarpone",
    "paneer", "halloumi", "burrata", "quark", "creme fraiche", "custard",
    "eggnog", "margarine",
)
MEAT_CUES = (
    "beef", "pork", "chicken", "turkey", "lamb", "veal", "venison", "bison",
    "duck", "goose", "fish", "salmon", "tuna", "cod", "tilapia", "halibut",
    "trout", "mackerel", "sardine", "anchovy", "herring", "catfish", "bass",
    "snapper", "pollock", "haddock", "flounder", "shrimp", "prawn", "crab",
    "lobster", "scallop", "clam", "mussel", "oyster", "squid", "calamari",
    "octopus", "bacon", "sausage", "ham,", "ham ", "salami", "pepperoni",
    "prosciutto", "bologna", "pastrami", "hot dog", "frankfurter", "bratwurst",
    "chorizo", "kielbasa", "steak", "ribeye", "brisket", "sirloin", "tenderloin",
    "roast,", "ground chuck", "meatball", "meatloaf", "poultry", "mollusks",
    "crustaceans", "game meat", "liver,", "tripe",
)
PRODUCE_CUES = (
    "apple", "banana", "orange", "lemon", "lime", "grapefruit", "tangerine",
    "clementine", "berry", "berries", "strawberry", "blueberry", "raspberry",
    "blackberry", "cranberry", "grape", "melon", "watermelon", "cantaloupe",
    "honeydew", "peach", "nectarine", "plum", "pear", "apricot", "cherry",
    "cherries", "mango", "papaya", "pineapple", "kiwi", "fig,", "figs",
    "pomegranate", "persimmon", "guava", "avocado", "tomato", "potato",
    "sweet potato", "yam", "onion", "shallot", "scallion", "leek", "chive",
    "garlic", "carrot", "celery", "pepper", "jalapeno", "habanero", "poblano",
    "lettuce", "spinach", "kale", "arugula", "chard", "collard", "mustard greens",
    "watercress", "endive", "radicchio", "bok choy", "broccoli", "cauliflower",
    "cabbage", "brussels sprout", "cucumber", "zucchini", "squash", "pumpkin",
    "eggplant", "mushroom", "asparagus", "artichoke", "radish", "turnip",
    "parsnip", "beet", "fennel", "okra", "rhubarb", "jicama", "kohlrabi",
    "cilantro", "parsley", "basil", "mint", "dill", "rosemary", "thyme",
    "oregano", "sage", "tarragon", "ginger", "salad", "coleslaw", "sprouts",
    "corn, sweet", "green bean", "snap bean", "snow pea", "sugar snap",
    "edamame", "plantain", "yuca", "taro", "daikon", "tomatillo",
)
PANTRY_CUES = (
    "flour", "sugar", "salt", "rice", "pasta", "spaghetti", "macaroni",
    "penne", "fusilli", "fettuccine", "linguine", "lasagna", "tortellini",
    "ravioli", "gnocchi", "noodle", "ramen", "udon", "couscous", "quinoa",
    "barley", "bulgur", "farro", "millet", "polenta", "grits", "oat",
    "cereal", "granola", "bean", "lentil", "chickpea", "garbanzo", "hummus",
    "oil", "vinegar", "sauce", "salsa", "ketchup", "mustard", "mayonnaise",
    "dressing", "marinade", "pesto", "sriracha", "tabasco", "miso", "tahini",
    "broth", "stock", "soup", "stew", "chili", "canned", "jarred", "pickled",
    "pickle", "olive", "caper", "honey", "syrup", "molasses", "agave", "jam",
    "jelly", "marmalade", "preserves", "peanut butter", "almond butter",
    "nut", "nuts", "almond", "walnut", "pecan", "cashew", "pistachio",
    "hazelnut", "macadamia", "seed", "chia", "flax", "sesame", "sunflower",
    "spice", "cumin", "paprika", "cinnamon", "nutmeg", "clove", "turmeric",
    "curry", "cayenne", "cardamom", "coriander", "vanilla", "baking powder",
    "baking soda", "yeast", "cornstarch", "cocoa", "chocolate", "candy",
    "chip", "chips", "cracker", "pretzel", "popcorn", "cookie", "coffee",
    "tea", "juice", "soda", "beverage", "water", "wine", "beer", "dried",
    "raisin", "date", "prune", "tofu", "tempeh", "seitan", "coconut milk",
    "condensed", "evaporated", "bouillon", "soy", "tamari", "worcestershire",
)


def label_usda_aisle(name: str) -> int:
    l = name.lower()
    # Frozen overrides raw ingredient word (e.g. "frozen peas", "chicken, frozen")
    if any(c in l for c in FROZEN_CUES):
        return 4
    # Fresh herbs even when USDA prefixes "Spices," belong in produce
    if "fresh" in l and any(h in l for h in ("rosemary", "thyme", "basil", "cilantro", "parsley", "dill", "mint", "oregano", "sage", "chive", "tarragon")):
        return 0
    # Canned / dried / sauce / soup / chips override fresh produce/meat
    if any(k in l for k in ("canned", "soup,", "sauce,", "chips,", "crackers,", "cereal,", "spices,", "oil,", "oils,", "beverages,", "candies,", "snacks,", "pasta,", "noodles,", "flour,", "rice,", "dried", "dehydrated", "powder")):
        return 5
    if any(c in l for c in BAKERY_CUES):
        return 3
    # Avoid matching "eggplant" as dairy "egg"
    if any(c in l for c in DAIRY_CUES) and "eggplant" not in l and "egg noodle" not in l and "egg roll" not in l:
        return 2
    if any(c in l for c in MEAT_CUES):
        return 1
    if any(c in l for c in PRODUCE_CUES):
        return 0
    if any(c in l for c in PANTRY_CUES):
        return 5
    return 6


# Curated non-food / specialty household items to cover real grocery lists
EXTRA_GROCERY_ITEMS = [
    # Produce (0)
    ("2 honeycrisp apples", 0), ("organic baby spinach", 0), ("bunch of cilantro", 0),
    ("bok choy", 0), ("arugula", 0), ("shallots", 0), ("radishes", 0),
    ("fresh asparagus", 0), ("scallions", 0), ("artichoke hearts fresh", 0),
    ("fennel bulb", 0), ("collard greens", 0), ("swiss chard", 0), ("jalapeno peppers", 0),
    ("fresh basil", 0), ("fresh thyme", 0), ("fresh rosemary", 0), ("green onions", 0),
    ("sweet potatoes", 0), ("cherry tomatoes", 0), ("avocados", 0), ("limes", 0),
    ("lemons", 0), ("blueberries", 0), ("strawberries", 0), ("watermelon", 0),
    ("cantaloupe", 0), ("brussels sprouts", 0), ("eggplant", 0), ("beets", 0),
    ("leeks", 0), ("parsnips", 0), ("turnips", 0), ("fresh figs", 0), ("pomegranate", 0),
    # Meat & fish (1)
    ("1 lb ground beef", 1), ("rotisserie chicken", 1), ("ribeye steak", 1),
    ("beef brisket", 1), ("prosciutto", 1), ("cod fillets", 1), ("tilapia fillets", 1),
    ("sea scallops", 1), ("ground chuck", 1), ("pork tenderloin", 1), ("lamb chops", 1),
    ("italian sausage", 1), ("chorizo links", 1), ("smoked salmon", 1), ("raw shrimp", 1),
    ("chicken thighs", 1), ("turkey breast", 1), ("duck breast", 1), ("halibut steaks", 1),
    ("rainbow trout", 1), ("beef sirloin", 1), ("pork shoulder", 1), ("bratwurst", 1),
    ("salami", 1), ("pepperoni", 1), ("kielbasa", 1), ("pastrami", 1),
    # Dairy & eggs (2)
    ("2 cups whole milk", 2), ("shredded cheddar cheese", 2), ("greek tzatziki", 2),
    ("whole milk ricotta", 2), ("brie wedge", 2), ("feta crumbles", 2), ("gruyere", 2),
    ("provolone slices", 2), ("kefir", 2), ("clarified ghee", 2), ("half and half", 2),
    ("buttermilk", 2), ("cottage cheese", 2), ("mascarpone", 2), ("burrata", 2),
    ("halloumi", 2), ("paneer", 2), ("heavy whipping cream", 2), ("plain greek yogurt", 2),
    ("unsalted butter", 2), ("pasture raised eggs", 2), ("sour cream", 2), ("creme fraiche", 2),
    # Bakery (3)
    ("sourdough bread", 3), ("brioche buns", 3), ("ciabatta loaf", 3), ("rosemary focaccia", 3),
    ("challah loaf", 3), ("french baguette", 3), ("everything bagels", 3), ("butter croissants", 3),
    ("flour tortillas", 3), ("garlic naan", 3), ("pita pockets", 3), ("english muffins", 3),
    ("blueberry muffins", 3), ("cinnamon rolls", 3), ("cornbread", 3), ("flatbread", 3),
    ("dinner rolls", 3), ("hamburger buns", 3), ("hot dog buns", 3), ("scones", 3),
    # Frozen (4)
    ("frozen peas", 4), ("frozen chicken tenders", 4), ("vanilla gelato", 4),
    ("mango sorbet", 4), ("frozen waffles", 4), ("frozen blueberries", 4),
    ("frozen spinach", 4), ("frozen broccoli", 4), ("frozen pizza", 4), ("ice cream sandwiches", 4),
    ("popsicles", 4), ("frozen dumplings", 4), ("frozen edamame", 4), ("frozen hash browns", 4),
    ("tater tots", 4), ("frozen pie crust", 4), ("frozen salmon fillets", 4), ("frozen shrimp", 4),
    ("frozen strawberries", 4), ("chocolate ice cream", 4), ("frozen burritos", 4), ("frozen corn", 4),
    # Pantry (5)
    ("1 can black beans", 5), ("olive oil", 5), ("tahini paste", 5), ("white quinoa", 5),
    ("canned chickpeas", 5), ("white miso paste", 5), ("sriracha", 5), ("soy sauce", 5),
    ("dried tortellini", 5), ("pearl couscous", 5), ("yellow polenta", 5), ("rolled oats", 5),
    ("basmati rice", 5), ("spaghetti", 5), ("marinara sauce", 5), ("balsamic vinegar", 5),
    ("apple cider vinegar", 5), ("chicken broth", 5), ("vegetable stock", 5), ("maple syrup", 5),
    ("raw honey", 5), ("peanut butter", 5), ("almond butter", 5), ("roasted almonds", 5),
    ("walnuts", 5), ("cashews", 5), ("chia seeds", 5), ("all purpose flour", 5),
    ("brown sugar", 5), ("kosher salt", 5), ("smoked paprika", 5), ("ground cumin", 5),
    ("coconut milk", 5), ("canned diced tomatoes", 5), ("dill pickles", 5), ("kalamata olives", 5),
    ("tortilla chips", 5), ("saltine crackers", 5), ("dark chocolate bar", 5), ("ground coffee", 5),
    # Everything else / non-food household (6)
    ("birthday candles", 6), ("paper towels", 6), ("toilet paper", 6), ("dish soap", 6),
    ("laundry detergent", 6), ("trash bags", 6), ("aluminum foil", 6), ("parchment paper", 6),
    ("plastic wrap", 6), ("ziploc bags", 6), ("kitchen sponges", 6), ("hand soap", 6),
    ("toothpaste", 6), ("dental floss", 6), ("shampoo", 6), ("conditioner", 6),
    ("body wash", 6), ("bandages", 6), ("ibuprofen", 6), ("paper plates", 6),
    ("napkins", 6), ("dryer sheets", 6), ("bleach", 6), ("glass cleaner", 6),
    ("aa batteries", 6), ("light bulbs", 6), ("matches", 6), ("dog food", 6),
    ("cat litter", 6), ("diapers", 6), ("baby wipes", 6), ("sunscreen", 6),
    ("chapstick", 6), ("tissues", 6), ("deodorant", 6), ("razors", 6),
    ("dishwashing pods", 6), ("fabric softener", 6), ("scotch tape", 6), ("freezer bags", 6),
]


USDA_GENERIC_PREFIXES = {
    "fish", "crustaceans", "mollusks", "nuts", "seeds", "spices", "beverages",
    "snacks", "candies", "soups", "sauces", "cereals", "cereals ready-to-eat",
    "fast foods", "restaurant", "babyfood", "meals", "entrees", "poultry",
}


def naturalize_usda_name(name: str) -> str:
    """Turn 'Fish, salmon, Atlantic, cooked' -> 'Atlantic salmon'."""
    parts = [p.strip() for p in name.split(",") if p.strip()]
    if len(parts) <= 1:
        return name
    if parts[0].lower() in USDA_GENERIC_PREFIXES and len(parts) >= 2:
        parts = parts[1:]
    # Drop boilerplate suffixes
    drop = {"raw", "unprepared", "nfs", "ns as to fat", "commercial", "regular"}
    clean = [p for p in parts if p.lower() not in drop]
    if not clean:
        clean = parts
    if len(clean) <= 1:
        return clean[0]
    # Reverse the first two/three chunks into natural English order
    if len(clean) >= 3:
        return f"{clean[2]} {clean[1]} {clean[0]}"
    return f"{clean[1]} {clean[0]}"


def stable_split(key: str) -> bool:
    """True -> train (80%), False -> held-out test (20%)."""
    h = int(hashlib.sha256(key.encode("utf-8")).hexdigest()[:8], 16)
    return (h % 10) < 8


def build_dataset():
    data = json.loads(USDA_PATH.read_text(encoding="utf-8"))
    foods = data["foods"]

    train_x, train_aisle, train_macro, train_has_macro = [], [], [], []
    test_x, test_aisle, test_macro, test_has_macro, test_names = [], [], [], [], []

    for row in foods:
        fdc_id, _src, name, kcal, prot, carb, fat = row[:7]
        if kcal is None or prot is None or carb is None or fat is None:
            continue
        kcal = float(max(0.0, min(900.0, kcal)))
        prot = float(max(0.0, min(100.0, prot)))
        carb = float(max(0.0, min(100.0, carb)))
        fat = float(max(0.0, min(100.0, fat)))
        aisle = label_usda_aisle(name)
        macro_norm = np.array([kcal, prot, carb, fat], dtype=np.float32) / MACRO_SCALE
        is_train = stable_split(f"usda:{fdc_id}")

        if is_train:
            train_x.append(featurize(name))
            train_aisle.append(aisle)
            train_macro.append(macro_norm)
            train_has_macro.append(1.0)
            # Natural-order augmentation on training set only (zero test leakage)
            nat = naturalize_usda_name(name)
            if nat != name:
                train_x.append(featurize(nat))
                train_aisle.append(aisle)
                train_macro.append(macro_norm)
                train_has_macro.append(1.0)
        else:
            test_x.append(featurize(name))
            test_aisle.append(aisle)
            test_macro.append(macro_norm)
            test_has_macro.append(1.0)
            test_names.append(name)

    # Add curated household grocery items (80/20 split, upweighted in train so
    # non-food 'other' and specialty supermarket items are sharply learned)
    household_test = []
    for idx, (phrase, aisle) in enumerate(EXTRA_GROCERY_ITEMS):
        is_train = stable_split(f"extra:{idx}:{phrase}")
        feat = featurize(phrase)
        if is_train:
            # Non-food household items (aisle 6) are absent from USDA, so repeat
            # them cleanly; food items only need light reinforcement so USDA
            # macro representations stay sharp.
            reps = 10 if aisle == 6 else 2
            for _ in range(reps):
                train_x.append(feat)
                train_aisle.append(aisle)
                train_macro.append(np.zeros(4, dtype=np.float32))
                train_has_macro.append(0.0)
        else:
            household_test.append((phrase, feat, aisle))

    return (
        np.stack(train_x),
        np.array(train_aisle, dtype=np.int64),
        np.stack(train_macro),
        np.array(train_has_macro, dtype=np.float32),
        np.stack(test_x),
        np.array(test_aisle, dtype=np.int64),
        np.stack(test_macro),
        test_names,
        household_test,
    )


def softmax(logits: np.ndarray) -> np.ndarray:
    z = logits - logits.max(axis=1, keepdims=True)
    e = np.exp(z)
    return e / e.sum(axis=1, keepdims=True)


def macro_f1(y_true: np.ndarray, y_pred: np.ndarray, n_classes: int) -> float:
    f1s = []
    for c in range(n_classes):
        tp = int(((y_true == c) & (y_pred == c)).sum())
        fp = int(((y_true != c) & (y_pred == c)).sum())
        fn = int(((y_true == c) & (y_pred != c)).sum())
        if tp + fp + fn == 0:
            continue
        p = tp / (tp + fp) if (tp + fp) > 0 else 0.0
        r = tp / (tp + fn) if (tp + fn) > 0 else 0.0
        f1s.append(2 * p * r / (p + r) if (p + r) > 0 else 0.0)
    return float(np.mean(f1s))


def train_mlp(X_tr, y_a_tr, y_m_tr, m_mask_tr, X_te, y_a_te, y_m_te):
    rng = np.random.default_rng(20261201)
    # He initialization
    params = {
        "W1": (rng.standard_normal((DIM, H1)) * math.sqrt(2.0 / DIM)).astype(np.float32),
        "b1": np.zeros(H1, dtype=np.float32),
        "W2": (rng.standard_normal((H1, H2)) * math.sqrt(2.0 / H1)).astype(np.float32),
        "b2": np.zeros(H2, dtype=np.float32),
        "Wa": (rng.standard_normal((H2, NUM_AISLES)) * math.sqrt(2.0 / H2)).astype(np.float32),
        "ba": np.zeros(NUM_AISLES, dtype=np.float32),
        "Wm": (rng.standard_normal((H2, 4)) * math.sqrt(2.0 / H2)).astype(np.float32),
        "bm": np.array([0.22, 0.08, 0.22, 0.08], dtype=np.float32),
    }

    # Inverse-sqrt class weights so rare aisles (frozen/bakery/other) get sharp recall
    counts = np.bincount(y_a_tr, minlength=NUM_AISLES).astype(np.float32)
    class_w = (counts.mean() / np.maximum(counts, 1.0)) ** 0.35
    class_w /= class_w.mean()

    m_adam = {k: np.zeros_like(v) for k, v in params.items()}
    v_adam = {k: np.zeros_like(v) for k, v in params.items()}
    beta1, beta2, eps = 0.9, 0.999, 1e-8
    weight_decay = 1e-4

    n = len(X_tr)
    batch_size = 256
    epochs = 26
    step = 0

    for epoch in range(epochs):
        lr = 4e-3 * (0.5 * (1.0 + math.cos(math.pi * epoch / epochs)))
        lr = max(lr, 2e-4)
        perm = rng.permutation(n)
        for start in range(0, n, batch_size):
            idx = perm[start:start + batch_size]
            xb = X_tr[idx]
            ya = y_a_tr[idx]
            ym = y_m_tr[idx]
            mm = m_mask_tr[idx][:, None]
            bsz = len(idx)

            # Forward
            z1 = xb @ params["W1"] + params["b1"]
            h1 = np.maximum(z1, 0.0)
            z2 = h1 @ params["W2"] + params["b2"]
            h2 = np.maximum(z2, 0.0)
            logits_a = h2 @ params["Wa"] + params["ba"]
            pred_m = h2 @ params["Wm"] + params["bm"]

            # Classification gradient (weighted cross-entropy)
            probs = softmax(logits_a)
            w_sample = class_w[ya]
            d_logits_a = probs.copy()
            d_logits_a[np.arange(bsz), ya] -= 1.0
            d_logits_a *= (w_sample[:, None] / bsz)

            # Regression gradient (Smooth L1 / Huber loss, delta = 0.08, weighted 6.0x)
            diff = (pred_m - ym) * mm
            delta = 0.08
            abs_d = np.abs(diff)
            d_huber = np.where(abs_d <= delta, diff / delta, np.sign(diff))
            denom = max(float(mm.sum()), 1.0)
            d_pred_m = 6.0 * d_huber / (denom * 4.0)

            # Backprop heads
            grads = {}
            grads["Wa"] = h2.T @ d_logits_a
            grads["ba"] = d_logits_a.sum(axis=0)
            grads["Wm"] = h2.T @ d_pred_m
            grads["bm"] = d_pred_m.sum(axis=0)

            d_h2 = d_logits_a @ params["Wa"].T + d_pred_m @ params["Wm"].T
            d_z2 = d_h2 * (z2 > 0.0)
            grads["W2"] = h1.T @ d_z2
            grads["b2"] = d_z2.sum(axis=0)

            d_h1 = d_z2 @ params["W2"].T
            d_z1 = d_h1 * (z1 > 0.0)
            grads["W1"] = xb.T @ d_z1
            grads["b1"] = d_z1.sum(axis=0)

            # AdamW step
            step += 1
            for k, p in params.items():
                g = grads[k]
                if k.startswith("W"):
                    p *= (1.0 - lr * weight_decay)
                m_adam[k] = beta1 * m_adam[k] + (1.0 - beta1) * g
                v_adam[k] = beta2 * v_adam[k] + (1.0 - beta2) * (g * g)
                m_hat = m_adam[k] / (1.0 - beta1 ** step)
                v_hat = v_adam[k] / (1.0 - beta2 ** step)
                p -= lr * m_hat / (np.sqrt(v_hat) + eps)

        if (epoch + 1) in (1, 10, 20, epochs):
            h1_t = np.maximum(X_te @ params["W1"] + params["b1"], 0.0)
            h2_t = np.maximum(h1_t @ params["W2"] + params["b2"], 0.0)
            pa_t = (h2_t @ params["Wa"] + params["ba"]).argmax(axis=1)
            pm_t = np.maximum(h2_t @ params["Wm"] + params["bm"], 0.0) * MACRO_SCALE
            acc = float((pa_t == y_a_te).mean())
            kcal_mae = float(np.abs(pm_t[:, 0] - y_m_te[:, 0] * MACRO_SCALE[0]).mean())
            print(f"Epoch {epoch+1:2d}/{epochs} | test aisle acc={acc*100:.2f}% | kcal MAE={kcal_mae:.1f}")

    return params


def quantize_per_col_int8(w: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    max_abs = np.max(np.abs(w), axis=0)
    scale = np.maximum(max_abs / 127.0, 1e-8).astype(np.float32)
    q = np.clip(np.rint(w / scale[None, :]), -127, 127).astype(np.int8)
    return q, scale


def export_int8_onnx(params: dict, out_path: pathlib.Path) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    inits = []
    nodes = []

    def add_quant_linear(prefix: str, x_name: str, out_name: str, W: np.ndarray, b: np.ndarray):
        q, s = quantize_per_col_int8(W)
        zp = np.zeros(W.shape[1], dtype=np.int8)
        inits.append(numpy_helper.from_array(q, name=f"{prefix}_q"))
        inits.append(numpy_helper.from_array(s, name=f"{prefix}_scale"))
        inits.append(numpy_helper.from_array(zp, name=f"{prefix}_zp"))
        inits.append(numpy_helper.from_array(b.astype(np.float32), name=f"{prefix}_b"))
        nodes.append(helper.make_node(
            "DequantizeLinear",
            inputs=[f"{prefix}_q", f"{prefix}_scale", f"{prefix}_zp"],
            outputs=[f"{prefix}_w_deq"],
            axis=1,
        ))
        nodes.append(helper.make_node(
            "MatMul",
            inputs=[x_name, f"{prefix}_w_deq"],
            outputs=[f"{prefix}_mm"],
        ))
        nodes.append(helper.make_node(
            "Add",
            inputs=[f"{prefix}_mm", f"{prefix}_b"],
            outputs=[out_name],
        ))

    add_quant_linear("w1", "features", "z1", params["W1"], params["b1"])
    nodes.append(helper.make_node("Relu", inputs=["z1"], outputs=["h1"]))

    add_quant_linear("w2", "h1", "z2", params["W2"], params["b2"])
    nodes.append(helper.make_node("Relu", inputs=["z2"], outputs=["h2"]))

    add_quant_linear("wa", "h2", "aisle_logits", params["Wa"], params["ba"])

    add_quant_linear("wm", "h2", "macro_raw", params["Wm"], params["bm"])
    nodes.append(helper.make_node("Relu", inputs=["macro_raw"], outputs=["macro_pos"]))
    inits.append(numpy_helper.from_array(MACRO_SCALE, name="macro_scale"))
    nodes.append(helper.make_node(
        "Mul",
        inputs=["macro_pos", "macro_scale"],
        outputs=["macros_per_100g"],
    ))

    graph = helper.make_graph(
        nodes,
        "peckish_food_net_int8",
        inputs=[helper.make_tensor_value_info("features", TensorProto.FLOAT, [None, DIM])],
        outputs=[
            helper.make_tensor_value_info("aisle_logits", TensorProto.FLOAT, [None, NUM_AISLES]),
            helper.make_tensor_value_info("macros_per_100g", TensorProto.FLOAT, [None, 4]),
        ],
        initializer=inits,
    )
    model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)])
    model.ir_version = 9
    model.producer_name = "OpenHearth Peckish FoodNet"
    model.model_version = 1
    onnx.checker.check_model(model, full_check=True)
    onnx.save(model, str(out_path))


def main() -> None:
    t0 = time.perf_counter()
    (
        X_tr, y_a_tr, y_m_tr, m_mask_tr,
        X_te, y_a_te, y_m_te, test_names, household_test
    ) = build_dataset()
    print(f"Dataset ready in {time.perf_counter() - t0:.2f}s | train={len(X_tr)} | held-out USDA test={len(X_te)} | held-out household={len(household_test)}")

    params = train_mlp(X_tr, y_a_tr, y_m_tr, m_mask_tr, X_te, y_a_te, y_m_te)
    export_int8_onnx(params, MODEL_OUT)
    size_bytes = MODEL_OUT.stat().st_size
    sha256 = hashlib.sha256(MODEL_OUT.read_bytes()).hexdigest()
    print(f"Exported {MODEL_OUT.name}: {size_bytes:,} bytes ({size_bytes/1024:.1f} KB) | sha256={sha256[:16]}...")

    # Benchmark & evaluate in 1-thread CPU ONNX Runtime
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 1
    opts.inter_op_num_threads = 1
    sess = ort.InferenceSession(str(MODEL_OUT), sess_options=opts, providers=["CPUExecutionProvider"])

    # Held-out USDA evaluation
    logits_te, macros_te = sess.run(None, {"features": X_te.astype(np.float32)})
    preds_te = logits_te.argmax(axis=1)
    usda_acc = float((preds_te == y_a_te).mean())
    usda_f1 = macro_f1(y_a_te, preds_te, NUM_AISLES)

    # Keyword baseline on same held-out USDA set
    kw_te = np.array([keyword_baseline(n) for n in test_names], dtype=np.int64)
    kw_usda_acc = float((kw_te == y_a_te).mean())
    kw_usda_f1 = macro_f1(y_a_te, kw_te, NUM_AISLES)

    # Held-out household grocery items evaluation
    hh_x = np.stack([h[1] for h in household_test]).astype(np.float32)
    hh_y = np.array([h[2] for h in household_test], dtype=np.int64)
    hh_logits, _ = sess.run(None, {"features": hh_x})
    hh_preds = hh_logits.argmax(axis=1)
    hh_acc = float((hh_preds == hh_y).mean())
    hh_kw = np.array([keyword_baseline(h[0]) for h in household_test], dtype=np.int64)
    hh_kw_acc = float((hh_kw == hh_y).mean())

    # Macro regression metrics on held-out 20% unseen USDA foods
    true_macros = y_m_te * MACRO_SCALE
    maes = np.mean(np.abs(macros_te - true_macros), axis=0)
    ss_res = np.sum((macros_te - true_macros) ** 2, axis=0)
    ss_tot = np.sum((true_macros - true_macros.mean(axis=0)) ** 2, axis=0)
    r2s = 1.0 - ss_res / np.maximum(ss_tot, 1e-8)

    # 1-thread single-item latency benchmark (500 runs)
    x_one = X_te[:1].astype(np.float32)
    for _ in range(30):
        sess.run(None, {"features": x_one})
    lat_ms = []
    for _ in range(500):
        ts = time.perf_counter()
        sess.run(None, {"features": x_one})
        lat_ms.append((time.perf_counter() - ts) * 1000.0)
    p50_ms = float(np.percentile(lat_ms, 50))
    p95_ms = float(np.percentile(lat_ms, 95))

    # Export parity test vectors for Dart verification
    parity_phrases = [
        "2 honeycrisp apples",
        "1 lb ground beef",
        "rotisserie chicken",
        "2 cups whole milk",
        "shredded cheddar cheese",
        "frozen peas",
        "frozen chicken tenders",
        "sourdough bread",
        "1 can black beans",
        "olive oil",
        "birthday candles",
        "whole milk ricotta",
        "bok choy",
        "ribeye steak",
        "brioche buns",
        "tahini paste",
        "paper towels",
        "grilled salmon fillet",
        "rolled oats",
        "avocado",
    ]
    parity_rows = []
    for phrase in parity_phrases:
        feat = featurize(phrase)[None, :]
        l_out, m_out = sess.run(None, {"features": feat})
        probs = softmax(l_out)[0]
        aisle_idx = int(probs.argmax())
        parity_rows.append({
            "text": phrase,
            "aisleIndex": aisle_idx,
            "aisle": AISLE_NAMES[aisle_idx],
            "confidence": round(float(probs[aisle_idx]), 6),
            "logits": [round(float(v), 6) for v in l_out[0]],
            "macrosPer100g": {
                "kcal": round(float(m_out[0, 0]), 4),
                "proteinG": round(float(m_out[0, 1]), 4),
                "carbG": round(float(m_out[0, 2]), 4),
                "fatG": round(float(m_out[0, 3]), 4),
            },
        })
    PARITY_OUT.parent.mkdir(parents=True, exist_ok=True)
    PARITY_OUT.write_text(json.dumps({"model": MODEL_OUT.name, "sha256": sha256, "cases": parity_rows}, indent=2) + "\n")

    metrics = {
        "modelFile": str(MODEL_OUT.relative_to(ROOT)),
        "sizeBytes": size_bytes,
        "sizeKb": round(size_bytes / 1024.0, 2),
        "sha256": sha256,
        "opset": 17,
        "quantization": "per-channel-symmetric-int8",
        "params": int(DIM * H1 + H1 + H1 * H2 + H2 + H2 * NUM_AISLES + NUM_AISLES + H2 * 4 + 4),
        "trainSamples": int(len(X_tr)),
        "heldOutUsdaSamples": int(len(X_te)),
        "heldOutHouseholdSamples": int(len(household_test)),
        "usdaAisleAccuracy": round(usda_acc, 4),
        "usdaAisleMacroF1": round(usda_f1, 4),
        "keywordBaselineUsdaAccuracy": round(kw_usda_acc, 4),
        "keywordBaselineUsdaMacroF1": round(kw_usda_f1, 4),
        "householdAisleAccuracy": round(hh_acc, 4),
        "keywordBaselineHouseholdAccuracy": round(hh_kw_acc, 4),
        "heldOutMacroMae": {
            "kcal": round(float(maes[0]), 2),
            "proteinG": round(float(maes[1]), 2),
            "carbG": round(float(maes[2]), 2),
            "fatG": round(float(maes[3]), 2),
        },
        "heldOutMacroR2": {
            "kcal": round(float(r2s[0]), 4),
            "proteinG": round(float(r2s[1]), 4),
            "carbG": round(float(r2s[2]), 4),
            "fatG": round(float(r2s[3]), 4),
        },
        "cpu1ThreadLatencyMs": {"p50": round(p50_ms, 4), "p95": round(p95_ms, 4)},
    }
    METRICS_OUT.write_text(json.dumps(metrics, indent=2) + "\n")
    print("\n=== VERIFIED METRICS (1-THREAD CPU ONNX RUNTIME) ===")
    print(json.dumps(metrics, indent=2))
    print("\n=== SAMPLE PREDICTIONS ===")
    for row in parity_rows:
        m = row["macrosPer100g"]
        print(f"  {row['text']:26s} -> {row['aisle']:8s} ({row['confidence']*100:5.1f}%) | {m['kcal']:5.0f} kcal P:{m['proteinG']:4.1f} C:{m['carbG']:4.1f} F:{m['fatG']:4.1f}")


if __name__ == "__main__":
    main()
