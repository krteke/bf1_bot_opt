/* Offline AI driver claims. A vacancy keeps its rank across bots, models and retries.
   Observing an occupied/disabled resource ends that opportunity. */
enum ClaimKind {
  CLAIM_UNKNOWN, CLAIM_HEAVY, CLAIM_LANDSHIP, CLAIM_LIGHT, CLAIM_ASSAULT_TANK,
  CLAIM_ARTILLERY_TRUCK, CLAIM_ASSAULT_TRUCK, CLAIM_ARMORED_CAR, CLAIM_MOTORCYCLE,
  CLAIM_GROUND_TRANSPORT, CLAIM_FIGHTER, CLAIM_ATTACK_PLANE, CLAIM_BOMBER, CLAIM_HEAVY_BOMBER,
  CLAIM_TORPEDO_BOAT, CLAIM_LANDING_CRAFT, CLAIM_DESTROYER, CLAIM_COASTAL_AIRSHIP,
  CLAIM_BEHEMOTH, CLAIM_HORSE, CLAIM_MG, CLAIM_AA, CLAIM_GUN, CLAIM_KINDS
};
enum ClaimPool { ARMOR_POOL, TRANSPORT_POOL, AIR_POOL, BOAT_POOL, BEHEMOTH_POOL, HORSE_POOL, FIXED_POOL, CLAIM_POOLS };
static const struct { const WCHAR *key; unsigned pool; } claim_types[CLAIM_KINDS] = {
  [CLAIM_HEAVY]            = {L"heavy_tank",       ARMOR_POOL},
  [CLAIM_LANDSHIP]         = {L"landship",         ARMOR_POOL},
  [CLAIM_LIGHT]            = {L"light_tank",       ARMOR_POOL},
  [CLAIM_ASSAULT_TANK]     = {L"assault_tank",     ARMOR_POOL},
  [CLAIM_ARTILLERY_TRUCK]  = {L"artillery_truck",  ARMOR_POOL},
  [CLAIM_ASSAULT_TRUCK]    = {L"assault_truck",    ARMOR_POOL},
  [CLAIM_ARMORED_CAR]      = {L"armored_car",      TRANSPORT_POOL},
  [CLAIM_MOTORCYCLE]       = {L"motorcycle",       TRANSPORT_POOL},
  [CLAIM_GROUND_TRANSPORT] = {L"ground_transport", TRANSPORT_POOL},
  [CLAIM_FIGHTER]          = {L"fighter",          AIR_POOL},
  [CLAIM_ATTACK_PLANE]     = {L"attack_plane",     AIR_POOL},
  [CLAIM_BOMBER]           = {L"bomber",           AIR_POOL},
  [CLAIM_HEAVY_BOMBER]     = {L"heavy_bomber",     AIR_POOL},
  [CLAIM_TORPEDO_BOAT]     = {L"torpedo_boat",     BOAT_POOL},
  [CLAIM_LANDING_CRAFT]    = {L"landing_craft",    BOAT_POOL},
  [CLAIM_DESTROYER]        = {L"destroyer",        BOAT_POOL},
  [CLAIM_COASTAL_AIRSHIP]  = {L"coastal_airship",  AIR_POOL},
  [CLAIM_BEHEMOTH]         = {L"behemoth",         BEHEMOTH_POOL},
  [CLAIM_HORSE]            = {L"horse",            HORSE_POOL},
  [CLAIM_MG]               = {L"stationary_mg",    FIXED_POOL},
  [CLAIM_AA]               = {L"stationary_aa",    FIXED_POOL},
  [CLAIM_GUN]              = {L"stationary_gun",   FIXED_POOL}
};
static unsigned claim_percent[CLAIM_KINDS];
static bool claim_active;

/* Test the actual vehicle path, so equipment and wrecks cannot match.
   Keep coastal Astra-Torres separate from the Zeppelin behemoth. */
static enum ClaimKind classify_hull(const char *model, Addr classifier) {
  char lower[sizeof(((CrewSnapshot *)0)->model)];
  size_t n = strnlen(model, sizeof(lower));
  if (!n || n == sizeof(lower)) return CLAIM_UNKNOWN;
  for (size_t i = 0; i <= n; ++i)
    lower[i] = (model[i] >= 'A' && model[i] <= 'Z') ? (char)(model[i] + 'a' - 'A') : model[i];
  const char *path = strstr(lower, "gameplay/vehicles/");
  if (!path || (path != lower && path[-1] != '/') || strstr(path, "wreck") || strstr(path, "/unlocks/"))
    return CLAIM_UNKNOWN;
  static const struct { const char *part; enum ClaimKind kind; } hulls[] = {
    {"ger_a7v",CLAIM_HEAVY},{"gbr_markv",CLAIM_LANDSHIP},{"ft17",CLAIM_LIGHT},{"ft-17",CLAIM_LIGHT},
    {"chamond",CLAIM_ASSAULT_TANK},{"schneider",CLAIM_ASSAULT_TANK},
    {"putilov",CLAIM_ASSAULT_TRUCK},{"piercearrow",CLAIM_ARTILLERY_TRUCK},{"armoredtruck",CLAIM_ARTILLERY_TRUCK},
    {"artillerytruck",CLAIM_ARTILLERY_TRUCK},
    {"harleydavidson",CLAIM_MOTORCYCLE},{"harleydavidsson",CLAIM_MOTORCYCLE},
    {"nsu_1914",CLAIM_MOTORCYCLE},{"motorcycle",CLAIM_MOTORCYCLE},
    {"rollsroyce",CLAIM_ARMORED_CAR},{"rolls_royce",CLAIM_ARMORED_CAR},{"romfell",CLAIM_ARMORED_CAR},
    {"ehrhardt",CLAIM_ARMORED_CAR},{"fiat_terni",CLAIM_ARMORED_CAR},{"armoredcar",CLAIM_ARMORED_CAR},
    {"armouredcar",CLAIM_ARMORED_CAR},{"benz_mgcarrier",CLAIM_GROUND_TRANSPORT},{"dodgescoutcar",CLAIM_GROUND_TRANSPORT},
    {"mercedes_37_95",CLAIM_GROUND_TRANSPORT},{"halftrack",CLAIM_GROUND_TRANSPORT},{"half_track",CLAIM_GROUND_TRANSPORT},
    {"truck",CLAIM_GROUND_TRANSPORT},{"ilyamuromets",CLAIM_HEAVY_BOMBER},{"gothagiv",CLAIM_BOMBER},
    {"airco_dh10",CLAIM_BOMBER},{"hansa_brandenburg_gi",CLAIM_BOMBER},{"caproni",CLAIM_BOMBER},
    {"bristol_f2b",CLAIM_ATTACK_PLANE},
    {"halberstadt",CLAIM_ATTACK_PLANE},{"salmson",CLAIM_ATTACK_PLANE},{"rumpler",CLAIM_ATTACK_PLANE},
    {"sopwithcamel",CLAIM_FIGHTER},{"fokkerdr1",CLAIM_FIGHTER},{"spad_",CLAIM_FIGHTER},{"albatros_diii",CLAIM_FIGHTER},
    {"/ita_mas/",CLAIM_TORPEDO_BOAT},{"torpedoboat",CLAIM_TORPEDO_BOAT},
    {"/gbr_y_lighter/",CLAIM_LANDING_CRAFT},{"landingcraft",CLAIM_LANDING_CRAFT},
    {"hms_lance",CLAIM_DESTROYER},{"destroyer",CLAIM_DESTROYER},{"astratorres",CLAIM_COASTAL_AIRSHIP},
    {"coastalairship",CLAIM_COASTAL_AIRSHIP},{"zeppelin",CLAIM_BEHEMOTH},{"armoredtrain",CLAIM_BEHEMOTH},
    {"armouredtrain",CLAIM_BEHEMOTH},{"armored_train",CLAIM_BEHEMOTH},{"armoured_train",CLAIM_BEHEMOTH},
    {"dreadnought",CLAIM_BEHEMOTH},{"ironduke",CLAIM_BEHEMOTH},{"iron_duke",CLAIM_BEHEMOTH},{"char2c",CLAIM_BEHEMOTH},
    {"char_2c",CLAIM_BEHEMOTH},{"airship",CLAIM_BEHEMOTH},{"/horse/",CLAIM_HORSE}
  };
  for (unsigned i = 0; i < sizeof(hulls) / sizeof(*hulls); ++i)
    if (strstr(path, hulls[i].part)) return hulls[i].kind;
  if (is_bl9(model)) return CLAIM_GUN;
  unsigned fixed = ((unsigned (*)(const char *))classifier)(model);
  return fixed == 1 ? CLAIM_AA : fixed == 2 ? CLAIM_GUN : fixed == 3 ? CLAIM_MG : CLAIM_UNKNOWN;
}

enum { CLAIM_CAPACITY=1024 };
typedef struct { Addr entity, seats; unsigned team, pool, rank; bool watch; ULONGLONG since; } ClaimResource;
static struct {
  Addr world;
  unsigned generation, next[3][CLAIM_POOLS][2], cursor, used;
  ULONGLONG next_observe;
  ClaimResource rows[CLAIM_CAPACITY];
} claim_round;
static SRWLOCK claim_lock = SRWLOCK_INIT;

static unsigned claim_vacancy(Addr world, unsigned generation, unsigned team, unsigned pool,
                              Addr entity, Addr seats, ULONGLONG *since) {
  Addr hash = (entity >> 4) ^ (entity >> 17) ^ (seats >> 6) ^ (seats >> 23) ^ team;
  unsigned rank = 100 - (unsigned)(hash % 100);
  AcquireSRWLockExclusive(&claim_lock);
  if (world != claim_round.world || generation != claim_round.generation) {
    memset(&claim_round, 0, sizeof(claim_round));
    claim_round.world = world;
    claim_round.generation = generation;
  }
  for (unsigned i = 0; i < CLAIM_CAPACITY; ++i) {
    ClaimResource *r = &claim_round.rows[(hash + i) & (CLAIM_CAPACITY - 1)];
    if (!r->entity) {
      *r = (ClaimResource){.entity=entity, .seats=seats, .team=team, .pool=pool};
      ++claim_round.used;
    }
    if (r->entity != entity || r->seats != seats || r->team != team || r->pool != pool) continue;
    if (!r->rank) {
      unsigned *next = &claim_round.next[team][pool][seats != 0];
      r->since = GetTickCount64();
      r->rank = 100 - (*next * 61) % 100;
      *next = (*next + 1) % 100;
    }
    r->watch = true;
    if (since) *since = r->since;
    rank = r->rank;
    break;
  }
  ReleaseSRWLockExclusive(&claim_lock);
  return rank;
}

static void observe_claim_world(ULONGLONG now, Addr current, unsigned version) {
  if (!claim_active) return;
  ClaimResource samples[16];
  unsigned slots[16], n = 0;
  AcquireSRWLockExclusive(&claim_lock);
  if (!claim_round.used || now < claim_round.next_observe) {
    ReleaseSRWLockExclusive(&claim_lock);
    return;
  }
  claim_round.next_observe = now + 200;
  Addr world = claim_round.world;
  unsigned generation = claim_round.generation;
  for (unsigned i = 0; i < CLAIM_CAPACITY && n < 16; ++i) {
    unsigned slot = claim_round.cursor++ & (CLAIM_CAPACITY - 1);
    if (claim_round.rows[slot].watch) {
      slots[n] = slot;
      samples[n++] = claim_round.rows[slot];
    }
  }
  ReleaseSRWLockExclusive(&claim_lock);
  if (!n || generation != version || world != current) return;
  for (unsigned i = 0; i < n; ++i) {
    const ClaimResource *s = &samples[i];
    Addr field = 0, occupant = 0;
    bool known, used = false;
    if (s->seats) {
      known = spot_read(s->entity + 0x1c0, &field, sizeof(field));
      if (known && field == s->seats) {
        Addr seat = spot_ptr(field);
        known = seat && spot_read(seat + 0xa8, &occupant, sizeof(occupant));
      }
      used = known && (field != s->seats || occupant);
    } else {
      BYTE enabled;
      known = spot_read(s->entity + 0x2bc, &enabled, 1);
      if (known && enabled) {
        known = spot_read(s->entity + 0x328, &field, sizeof(field)) &&
                (!field || spot_read(field, &occupant, sizeof(occupant)));
      }
      used = known && (!enabled || occupant);
    }
    if (known && !used) continue;
    AcquireSRWLockExclusive(&claim_lock);
    ClaimResource *r = &claim_round.rows[slots[i]];
    if (claim_round.world == world && claim_round.generation == generation &&
        r->entity == s->entity && r->seats == s->seats && r->rank == s->rank) {
      r->watch = false;
      if (used) r->rank = 0;
    }
    ReleaseSRWLockExclusive(&claim_lock);
  }
}
