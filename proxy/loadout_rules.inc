/* Infantry loadout rules for MSK Alpha v0.5 / v0.5.1. */
#define LOADOUT_MAX_WEAPONS 256
#define LOADOUT_MAX_GADGETS 128
static unsigned banned_classes, weapon_count, gadget_count;
enum { ENTENTE=1, CENTRAL=2, SHARED=3 };
static const struct { const char *id; unsigned side; } faction_families[] = {
#include "faction_families.inc"
};
static unsigned class_weights[4] = {25, 25, 25, 25};
static unsigned faction_mode, team1_side, smoke_chance;
static bool weighted_classes, prefer_at, prefer_crate;
static _Thread_local bool plan_is_bot, plan_smoke;
static _Thread_local unsigned plan_side;
static char banned_weapons[LOADOUT_MAX_WEAPONS][64];
static char banned_gadgets[LOADOUT_MAX_GADGETS][64];
static WCHAR banned_text[LOADOUT_MAX_WEAPONS * 64];
static WCHAR gadget_text[LOADOUT_MAX_GADGETS * 64];

static bool parse_id_list(const WCHAR *text, char (*list)[64], unsigned max, unsigned *count) {
  *count = 0;
  while (*text == ' ' || *text == '\t') ++text;
  if (!*text) return true;
  for (;;) {
    unsigned len = 0;
    if (*count == max) break;
    while ((*text >= 'A' && *text <= 'Z') || (*text >= 'a' && *text <= 'z') ||
           (*text >= '0' && *text <= '9') || *text == '_' || *text == '-') {
      if (len == 63) goto invalid;
      list[*count][len++] = (char)*text++;
    }
    if (!len) break;
    list[(*count)++][len] = 0;
    while (*text == ' ' || *text == '\t') ++text;
    if (!*text) return true;
    if (*text++ != ',') break;
    while (*text == ' ' || *text == '\t') ++text;
  }
invalid:
  *count = 0;
  return false;
}

static void read_infantry_rules(const WCHAR *path, const WCHAR *section) {
  static const WCHAR *const weights[] = {
    L"class_weight_assault", L"class_weight_medic", L"class_weight_support", L"class_weight_scout"
  };
  WCHAR mode[32], side[32];
  GetPrivateProfileStringW(section, L"faction_weapons", L"off", mode, 32, path);
  GetPrivateProfileStringW(section, L"team1_faction", L"entente", side, 32, path);
  mode[wcscspn(mode, L" \t;#")] = side[wcscspn(side, L" \t;#")] = 0;
  faction_mode = !_wcsicmp(mode, L"strict") ? 2 : !_wcsicmp(mode, L"loose");
  team1_side = !_wcsicmp(side, L"central") ? CENTRAL : ENTENTE;
  prefer_at = profile_uint_setting(path, section, L"prefer_antitank_gadgets", 0, 1) != 0;
  prefer_crate = GetPrivateProfileIntW(section, L"prefer_ammo_crate", 0, path) == 1;
  smoke_chance = profile_uint_setting(path, section, L"prefer_smoke_grenade", 0, 100);
  banned_classes = 0;
  weighted_classes = false;
  for (unsigned i = 0; i < 4; i++) {
    class_weights[i] = profile_uint_setting(path, section, weights[i], 25, 100);
    if (class_weights[i] != class_weights[0]) weighted_classes = true;
    if (!class_weights[i]) banned_classes |= 1u << i;
  }
}

static bool loadout_person_bot(Addr person) {
  Addr id = spot_ptr(person + 0x38);
  return id > UINT64_C(0x4246314400000000) && (id >> 8) == (UINT64_C(0x4246314400000000) >> 8);
}

/* Match either the variant asset name (U_Mortar_HE) or its model folder (Mortar). */
static bool path_in_list(const char *path, const char (*list)[64], unsigned count) {
  const char *leaf = strrchr(path, '/');
  if (!leaf || leaf == path || !leaf[1]) return false;
  const char *model = leaf;
  while (model > path && model[-1] != '/') --model;
  size_t n = (size_t)(leaf - model);
  for (unsigned i = 0; i < count; i++) {
    const char *id = list[i];
    if (!_stricmp(leaf + 1, id) || (strlen(id) == n && !_strnicmp(model, id, n))) return true;
  }
  return false;
}

static unsigned weapon_side(const char *path) {
  const char *leaf = strrchr(path, '/');
  if (!leaf || _strnicmp(leaf + 1, "U_", 2)) return 0;
  leaf += 3;
  size_t len = strcspn(leaf, "_");
  unsigned low = 0, high = sizeof(faction_families) / sizeof(*faction_families);
  while (low < high) {
    unsigned mid = (low + high) / 2;
    const char *id = faction_families[mid].id;
    int cmp = _strnicmp(leaf, id, len);
    if (!cmp && !id[len]) return faction_families[mid].side;
    if (cmp > 0) low = mid + 1;
    else high = mid;
  }
  return 0;
}

static bool faction_denied(const char *path) {
  return faction_mode == 2 && plan_side && !(weapon_side(path) & plan_side);
}

static bool prefer_slot(unsigned slot, unsigned cls) {
  return plan_is_bot && cls < 4 && ((slot < 2 && faction_mode == 1 && plan_side) ||
         ((slot == 2 || slot == 5) && ((cls == 2 && prefer_crate) || (cls == 0 && prefer_at))) ||
         (slot == 6 && plan_smoke));
}

static bool preferred_asset(const char *path, unsigned slot, unsigned cls) {
  if (slot < 2) return (weapon_side(path) & plan_side) != 0;
  if (slot == 6) return strstr(path, "/Smoke/") || strstr(path, "U_SmokeGrenade");
  if (cls == 2)
    return strstr(path, "AmmoCrate") || (!prefer_crate && (strstr(path, "AmmoPouch") || strstr(path, "AmmoBag")));
  static const char at[][64] = {"U_BreechGun", "U_ATGrenade", "U_Dynamite", "U_ATMine"};
  return path_in_list(path, at, 4);
}

static bool weapon_is_banned(const char *path) {
  return path_in_list(path, banned_weapons, weapon_count);
}

static bool is_tripwire(const char *path) {
  const char *leaf = strrchr(path, '/');
  return leaf && (!_stricmp(leaf + 1, "U_TripWireBomb") || !_stricmp(leaf + 1, "U_TripWireGas") ||
                  !_stricmp(leaf + 1, "U_TripWireBurn"));
}

static bool gadget_is_banned(const char *path) {
  if (path_in_list(path, banned_gadgets, gadget_count)) return true;
  if (gadget_count && is_tripwire(path))
    for (unsigned i = 0; i < gadget_count; i++)
      if (!_stricmp(banned_gadgets[i], "TripWire")) return true;
  return false;
}

static unsigned loadout_roll(unsigned seed) {
  seed ^= seed >> 16; seed *= 0x7feb352d; seed ^= seed >> 15; seed *= 0x846ca68b;
  return seed ^ (seed >> 16);
}

static unsigned weighted_class(Addr rows, unsigned count, unsigned skip, unsigned roll) {
  unsigned weights[4] = {0}, total = 0;
  for (unsigned i = 0; i < 4 && i < count && count <= 32; i++)
    if (!(skip & (1u << i)) && spot_ptr(rows + 8 * i)) total += (weights[i] = class_weights[i]);
  if (!total) return UINT32_MAX;
  roll %= total;
  for (unsigned i = 0; i < 4; i++) {
    if (roll < weights[i]) return i;
    roll -= weights[i];
  }
  return UINT32_MAX;
}
