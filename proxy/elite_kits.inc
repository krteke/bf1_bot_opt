/* Elite kit metadata and asset helpers shared by bot and player elite paths. */
#define ELITE_KIND_COUNT 6u
#define ELITE_KIND_SENTRY 0u
#define ELITE_KIND_FLAMETHROWER 1u
#define ELITE_KIND_ANTITANK 2u
#define ELITE_KIND_RAIDER 3u
#define ELITE_KIND_RUNNER 4u
#define ELITE_KIND_SENTRY_SMG 5u

static const char *const elite_names[ELITE_KIND_COUNT] = {
  "Sentry", "Flamethrower", "AntiTank", "Raider", "Runner", "SentrySMG"
};
static const char *const elite_ai_paths[ELITE_KIND_COUNT] = {
  "Gameplay/Weapons/FieldKits/ArmoredLMG/U_MaximMG0815",
  "BF1Bot/EliteDeploy/U_FlameThrower_AI",
  "BF1Bot/EliteDeploy/U_TankGewehr_AI",
  "Gameplay/Weapons/SideArms/SmithWesson/U_SmithWesson",
  "Xpack3/Gameplay/Weapons/MartiniGrenadeLauncher/U_MartiniGrenadeLauncher",
  "Gameplay/Weapons/FieldKits/VillarPerosa/U_VillarPerosa"
};
static const char *const elite_primary_paths[ELITE_KIND_COUNT] = {
  "Gameplay/Weapons/FieldKits/ArmoredLMG/U_MaximMG0815",
  "Gameplay/Weapons/FieldKits/FlameThrower/U_FlameThrower",
  "Gameplay/Weapons/FieldKits/TankGewehr/U_TankGewehr",
  "Xpack1/Gameplay/Weapons/Gadgets/Melee/SteelClub/U_RoyalClub",
  "Xpack3/Gameplay/Weapons/MartiniGrenadeLauncher/U_MartiniGrenadeLauncher",
  "Gameplay/Weapons/FieldKits/VillarPerosa/U_VillarPerosa"
};

static unsigned elite_mask, elite_limit;
static ULONGLONG elite_cooldown;
static SRWLOCK elite_lock = SRWLOCK_INIT;
static unsigned elite_cursor[2];

static bool elite_read_name(Addr asset, char *path, size_t capacity) {
  return read_game_string(spot_ptr(asset + 0x10), path, capacity);
}

/* Accept only declared short suffixes and canonical Operation IDs. */
#define OP_SUFFIX(number, name) "_" #name, "_Operation" #number "_" #name
static const char *const elite_suffixes[] = {
  OP_SUFFIX(1, ConquerHell), OP_SUFFIX(2, Kaiserschlacht), OP_SUFFIX(3, VittorioVeneto),
  OP_SUFFIX(4, OilOfEmpires), OP_SUFFIX(6, Verdun), OP_SUFFIX(7, Marne),
  OP_SUFFIX(8, Brusilov), OP_SUFFIX(9, RussianCivilWar), OP_SUFFIX(10, SandCastle)
};
#undef OP_SUFFIX

static unsigned elite_type(Addr kit, bool *suffixed) {
  static const char *const teams[] = {"AHU", "UK", "GER", "USA", "OTM", "ITA",
                                      "FRA", "RUS", "BOL", "UKG", "OTT", "UKM"};
  char path[96];
  if (!elite_read_name(kit, path, sizeof path) || _strnicmp(path, "Gameplay/Kits/", 14))
    return ELITE_KIND_COUNT;
  char *leaf = path + 14;
  char *suffix = strchr(leaf, '_');
  if (suffix) {
    /* An unknown variant cannot certify an ordinary map for appearance fallback. */
    *suffixed = true;
    size_t i = 0;
    while (i < ARRAYSIZE(elite_suffixes) && _stricmp(suffix, elite_suffixes[i])) ++i;
    if (i == ARRAYSIZE(elite_suffixes)) return ELITE_KIND_COUNT;
    *suffix = 0;
  }
  for (size_t f = 0; f < ARRAYSIZE(teams); f++) {
    size_t n = strlen(teams[f]);
    if (_strnicmp(leaf, teams[f], n)) continue;
    const char *kind = leaf + n;
    if (!_stricmp(kind, "VillarPerosa")) return ELITE_KIND_SENTRY_SMG;
    for (unsigned i = 0; i < ELITE_KIND_COUNT; i++)
      if (!_stricmp(kind, elite_names[i])) return i;
  }
  return ELITE_KIND_COUNT;
}

static Addr elite_choices(Addr kit, unsigned field) {
  Addr group = spot_ptr(kit + field), rows = group ? spot_ptr(group + 0x10) : 0;
  if (!rows || spot_int(rows - 4) - 1u >= 16)
    return 0;
  Addr first = spot_ptr(rows);
  return first ? spot_ptr(first + 0x20) : 0;
}

static bool elite_contains(Addr choices, Addr item) {
  unsigned n = choices ? spot_int(choices - 4) : 0;
  if (!item || !n || n > 256)
    return false;
  for (unsigned i = 0; i < n; i++)
    if (spot_ptr(choices + 8 * i) == item)
      return true;
  return false;
}

/* Accept only an exact pointer to the authored EBX object, blueprint or unlock. */
static unsigned elite_bound_reference(Addr instance, size_t size, Addr a, Addr b, Addr c) {
  Addr fields[0x950 / sizeof(Addr)];
  if (!instance || size > sizeof fields || !spot_read(instance, fields, size)) return 0;
  for (size_t i = 1; i < size / sizeof(Addr); i++) {
    Addr value = fields[i];
    if (value && (value == a || value == b || value == c)) return (unsigned)(i * sizeof(Addr));
  }
  return 0;
}
