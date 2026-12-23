/* MSK 5161504 Alpha v0.5 / v0.5.1 loadout selection and elite kit management. */
static WCHAR t5_file[PATH_CAP];
static FILETIME t5_modified;
static ULONGLONG t5_next_read;
static bool t5_loadout_ready;
typedef struct {
  Addr player, kit, primary, body;
  unsigned bot, kind;
  ULONGLONG deadline;
  bool submitted, spawned;
} T5Elite;
static T5Elite t5_elites[2][8];
static LogBatch t5_build_log;
static unsigned t5_total[2], t5_last_count = UINT32_MAX;
static Addr t5_wait_body[255];
static bool t5_requested[2];
static ULONGLONG t5_kit_retry[2];

static T5Elite *t5_for_bot(Addr player, unsigned bot, unsigned side) {
  for (unsigned i = 0; i < 8; i++) {
    T5Elite *seat = &t5_elites[side][i];
    if (seat->player == player && seat->bot == bot) return seat;
  }
  return NULL;
}

static void t5_release(T5Elite *seat, ULONGLONG now, const char *reason) {
  plog("test5 elite bot=%u stage=%s", seat->bot, reason);
  if (!seat->spawned) t5_wait_body[seat->bot] = seat->player;
  *seat = (T5Elite){.deadline = seat->spawned ? now + elite_cooldown : 0};
}

static unsigned t5_logged;
static volatile LONG t5_filtered, t5_tripwire;
static struct {
  Addr player;
  unsigned failed, cls, side;
  bool smoke, assigned_elite;
} t5_plan[256];
static _Thread_local Addr t5_candidates[256];
static Addr t5_primary[255];

typedef struct {
  unsigned epoch, side, count, used;
  bool prefer;
  ULONGLONG expires;
  Addr input[64], output[64];
} T5ListResult;
static _Thread_local T5ListResult t5_lists[4][5];
static unsigned t5_list_epoch;

static bool t5_read_combat(const WCHAR *file);
static void a5_read_rules(const WCHAR *file);

static void t5_refresh(ULONGLONG now) {
  if (now < t5_next_read) return;
  t5_next_read = now + 1000;
  WIN32_FILE_ATTRIBUTE_DATA attr;
  if (!GetFileAttributesExW(t5_file, GetFileExInfoStandard, &attr)) {
    plog("test5 loadout: cannot read config.txt error=%lu", GetLastError());
    return;
  }
  if (!CompareFileTime(&attr.ftLastWriteTime, &t5_modified)) return;
  t5_modified = attr.ftLastWriteTime;
  t5_read_combat(t5_file);
  a5_read_rules(t5_file);
  __atomic_add_fetch(&t5_list_epoch, 1, __ATOMIC_RELAXED);
  const WCHAR *section = L"OfflineAI";
  read_infantry_rules(t5_file, section);
  if (banned_classes == 15) {
    plog("test5 rules: all class weights zero, using native distribution");
    weighted_classes = false;
    banned_classes = 0;
  }
  plog("test5 rules v5: weights=%u/%u/%u/%u faction=%u team1=%u smoke=%u at=%u crate=%u",
       class_weights[0], class_weights[1], class_weights[2], class_weights[3], faction_mode, team1_side,
       smoke_chance, prefer_at, prefer_crate);
  unsigned limit = GetPrivateProfileIntW(section, L"ElitePerTeam", 1, t5_file);
  unsigned delay = GetPrivateProfileIntW(section, L"EliteCooldown", 120, t5_file);
  unsigned mask = GetPrivateProfileIntW(section, L"EliteMask", 63, t5_file);
  if (GetPrivateProfileIntW(section, L"EliteBots", 1, t5_file) != 1) mask = 0;
  elite_mask = limit && limit <= 8 && delay <= 900 && mask <= 63 ? mask : 0;
  elite_limit = elite_mask ? limit : 0;
  elite_cooldown = delay * 1000ULL;
  DWORD n = GetPrivateProfileStringW(section, L"banned_weapons", L"", banned_text, ARRAYSIZE(banned_text), t5_file);
  DWORD m = GetPrivateProfileStringW(section, L"banned_gadgets", L"", gadget_text, ARRAYSIZE(gadget_text), t5_file);
  banned_text[wcscspn(banned_text, L";#")] = gadget_text[wcscspn(gadget_text, L";#")] = 0;
  if (n >= ARRAYSIZE(banned_text) - 1 || !parse_id_list(banned_text, banned_weapons, LOADOUT_MAX_WEAPONS, &weapon_count)) {
    weapon_count = 0;
    plog("test5 loadout: invalid banned_weapons");
  }
  if (m >= ARRAYSIZE(gadget_text) - 1 || !parse_id_list(gadget_text, banned_gadgets, 64, &gadget_count)) {
    gadget_count = 0;
    plog("test5 loadout: invalid banned_gadgets");
  }
  t5_logged = 0;
  memset(t5_kit_retry, 0, sizeof t5_kit_retry);
  t5_last_count = UINT32_MAX;
  t5_filtered = t5_tripwire = 0;
  plog("test5 loadout v3: elite=%u limit=%u cooldown=%u weapons=%u gadgets=%u",
       elite_mask, elite_limit, delay, weapon_count, gadget_count);
}

static unsigned t5_pick(Addr rows, unsigned count, unsigned side, T5Elite *seat) {
  unsigned candidates[ELITE_KIND_COUNT] = {0};
  for (unsigned i = 6; i < count && i <= 11; i++) {
    Addr kit = spot_ptr(rows + 8 * i);
    bool variant = false;
    unsigned k = kit ? elite_type(kit, &variant) : ELITE_KIND_COUNT;
    if (k < ELITE_KIND_COUNT && (elite_mask & (1u << k)) &&
        !path_in_list(elite_primary_paths[k], banned_weapons, weapon_count) &&
        elite_choices(kit, 0x30) && (!candidates[k] || variant)) candidates[k] = i;
  }
  if (seat->kit) {
    unsigned index = candidates[seat->kind];
    return index && spot_ptr(rows + 8 * index) == seat->kit ? index : 0;
  }
  for (unsigned j = 0; j < ELITE_KIND_COUNT; j++) {
    unsigned k = (elite_cursor[side] + j) % ELITE_KIND_COUNT;
    if (candidates[k]) {
      seat->kind = k;
      elite_cursor[side] = (k + 1) % ELITE_KIND_COUNT;
      return candidates[k];
    }
  }
  return 0;
}

typedef struct {
  Addr player, kit, role, row;
  unsigned bot, side;
} T5KitBuild;
static _Thread_local T5KitBuild *t5_building;
static void (*t5_set_role)(Addr, Addr);

static bool t5_stage_kit(Addr player, unsigned bot, unsigned side, Addr rows, Addr kit) {
  T5KitBuild *build = t5_building;
  if (!build || build->player != player || build->bot != bot) return false;
  unsigned type = spot_int(kit + 0x58);
  if (type == UINT32_MAX) return false;
  if (type || (a5_player_enabled && spot_ptr(kit) == a5_player_vtable)) {
    Addr role = spot_ptr(player + 0x11a8);
    if (!t5_set_role || !role || spot_int(role + 0x58) != 0) return false;
    unsigned i = 0;
    while (i < 4 && spot_ptr(rows + 8 * i) != role) ++i;
    if (i == 4) return false;
    build->role = role;
    build->row = rows + 8 * i;
  }
  build->kit = kit;
  build->side = side;
  return true;
}

static unsigned t5_choose(Addr player, unsigned bot, Addr rows, unsigned ordinary) {
  if (bot >= 255 || ordinary >= 4 || !rows || !loadout_person_bot(player)) return ordinary;
  unsigned count = spot_int(rows - 4), side = spot_int(player + 0x1c34) - 1;
  if (side >= 2 || count < 4 || count > 32) return ordinary;
  ULONGLONG now = GetTickCount64();
  AcquireSRWLockExclusive(&elite_lock);
  t5_refresh(now);
  log_batch = &t5_build_log;
  unsigned failed = t5_plan[bot].player == player ? t5_plan[bot].failed : 0;
  t5_plan[bot].player = player;
  unsigned roll = loadout_roll((unsigned)now + bot * 257u);
  t5_plan[bot].smoke = loadout_roll(roll ^ 0x5981u) % 100 < smoke_chance;
  t5_plan[bot].side = side ? 3 - team1_side : team1_side;
  if (weighted_classes) {
    unsigned choice = weighted_class(rows, count, failed, roll);
    if (choice == UINT32_MAX && failed) {
      failed = 0;
      choice = weighted_class(rows, count, 0, roll);
    }
    if (choice < 4) ordinary = choice;
  }
  t5_plan[bot].failed = failed;
  T5Elite *seat = t5_for_bot(player, bot, side);
  if (seat && !seat->spawned && !failed) {
    unsigned index = t5_pick(rows, count, side, seat);
    Addr kit = index ? spot_ptr(rows + 8 * index) : 0;
    if (kit && t5_stage_kit(player, bot, side, rows, kit)) {
      seat->kit = kit;
      seat->primary = 0;
      ordinary = index | 0x100;
      plog("test5 elite team=%u bot=%u kit=%s index=%u stage=selected", side + 1, bot, elite_names[seat->kind], index);
    } else if (kit) {
      t5_release(seat, now, "role_unavailable");
    } else if (seat->kit) {
      t5_release(seat, now, "kit_changed");
    } else {
      t5_release(seat, now, "no_matching_kit");
      t5_kit_retry[side] = now + 5000;
    }
  }
  if (!weighted_classes && failed && failed != 15) {
    while (failed & (1u << ordinary)) ordinary = (ordinary + 1) % 4;
  }
  t5_plan[bot].cls = ordinary & 255;
  t5_plan[bot].assigned_elite = (ordinary & 0x100) != 0;
  log_batch = NULL;
  ReleaseSRWLockExclusive(&elite_lock);
  return ordinary;
}

static bool t5_denied(const char *path, unsigned slot) {
  if (!path) return slot < 2 && faction_mode == 2;
  if (slot < 2) return weapon_is_banned(path) || faction_denied(path);
  if (!gadget_is_banned(path)) return false;
  if (is_tripwire(path) && !InterlockedExchange(&t5_tripwire, 1))
    plog("test5 loadout stage=tripwire_blocked slot=%u", slot);
  return true;
}

typedef struct {
  unsigned bot;
  BYTE pad[8];
  unsigned count, slot, cls;
  BYTE unused[24];
  Addr entries;
} T5Pool;
_Static_assert(offsetof(T5Pool, entries) == 0x30 && offsetof(T5Pool, count) == 12, "MSK pool layout");

static void t5_filter(Addr player, unsigned cls, unsigned slot, T5Pool *pool) {
  if (cls >= 4 || !pool->count || pool->count > 256 || pool->bot >= 255) return;
  AcquireSRWLockShared(&elite_lock);
  plan_is_bot = t5_plan[pool->bot].player == player && player != 0;
  plan_side = t5_plan[pool->bot].side;
  plan_smoke = t5_plan[pool->bot].smoke;
  bool prefer = prefer_slot(slot, cls);
  if (plan_is_bot && (prefer || (slot < 2 ? weapon_count || faction_mode == 2 : gadget_count)) &&
      spot_read(pool->entries, t5_candidates, 8 * pool->count)) {
    unsigned column = slot <= 2 ? slot : slot == 5 ? 3 : slot == 6 ? 4 : UINT32_MAX;
    T5ListResult *cache = column < ARRAYSIZE(t5_lists[0]) &&
                          pool->count <= ARRAYSIZE(t5_lists[0][0].input) ? &t5_lists[cls][column] : NULL;
    unsigned epoch = __atomic_load_n(&t5_list_epoch, __ATOMIC_RELAXED);
    ULONGLONG now = cache ? GetTickCount64() : 0;
    unsigned side = faction_mode ? plan_side : 0;
    size_t bytes = sizeof(Addr) * pool->count;
    unsigned used = 0;
    if (cache && cache->epoch == epoch && now < cache->expires && cache->side == side &&
        cache->prefer == prefer && cache->count == pool->count &&
        !memcmp(cache->input, t5_candidates, bytes)) {
      used = cache->used;
      memcpy(t5_candidates, cache->output, used * sizeof(Addr));
    } else {
      if (cache) {
        cache->count = 0;
        memcpy(cache->input, t5_candidates, bytes);
      }
      unsigned selected = 0;
      for (unsigned j = 0; j < pool->count; j++) {
        Addr asset = t5_candidates[j];
        char path[192];
        bool named = asset && elite_read_name(asset, path, sizeof path);
        if (!named) cache = NULL;
        if (t5_denied(named ? path : NULL, slot)) continue;
        t5_candidates[used++] = asset;
        if (prefer && named && preferred_asset(path, slot, cls))
          t5_candidates[selected++] = asset;
      }
      if (used != pool->count && !InterlockedExchange(&t5_filtered, 1))
        plog("test5 loadout stage=filtered slot=%u before=%u after=%u", slot, pool->count, used);
      if (selected) used = selected;
      if (cache) {
        cache->epoch = epoch;
        cache->expires = now + 34;
        cache->side = side;
        cache->prefer = prefer;
        cache->used = used;
        memcpy(cache->output, t5_candidates, used * sizeof(Addr));
        cache->count = pool->count;
      }
    }
    if (used != pool->count) {
      pool->entries = (Addr)t5_candidates;
      pool->count = used;
    }
  }
  ReleaseSRWLockShared(&elite_lock);
}

static BYTE t5_confirm(Addr player, unsigned bot, Addr rows, Addr end) {
  if (bot >= 255 || !rows || end <= rows || end - rows > 32 * 0x60 || (end - rows) % 0x60) return 1;
  BYTE ok = 1;
  AcquireSRWLockExclusive(&elite_lock);
  log_batch = &t5_build_log;
  if (t5_plan[bot].player == player) {
    unsigned side = spot_int(player + 0x1c34) - 1;
    T5Elite *seat = side < 2 ? t5_for_bot(player, bot, side) : NULL;
    if (seat && !seat->spawned && seat->kit) {
      char primary[192];
      unsigned kind = seat->kind;
      Addr asset = spot_ptr(rows + 8);
      if (elite_read_name(asset, primary, sizeof primary) &&
          (!_stricmp(primary, elite_primary_paths[kind]) || !_stricmp(primary, elite_ai_paths[kind])) &&
          !weapon_is_banned(primary)) {
        seat->primary = asset;
        plog("test5 elite bot=%u kit=%s stage=primary_verified", bot, elite_names[kind]);
      } else {
        t5_release(seat, GetTickCount64(), "loadout_rejected");
        ok = 0;
      }
    } else if (weapon_count || gadget_count || faction_mode == 2) {
      plan_side = t5_plan[bot].side;
      unsigned count = (unsigned)((end - rows) / 0x60);
      unsigned start = weapon_count || faction_mode == 2 ? 0 : 2;
      unsigned stop = !gadget_count && count > 2 ? 2 : count;
      Addr selected[32][12];
      if (start < stop && !spot_read(rows + start * 0x60, selected + start, (stop - start) * sizeof selected[0]))
        ok = 0;
      for (unsigned i = start; ok && i < stop; i++) {
        Addr asset = selected[i][1];
        char path[192];
        if (t5_denied(asset && elite_read_name(asset, path, sizeof path) ? path : NULL, i)) { ok = 0; break; }
      }
      if (!(t5_logged & 4)) {
        t5_logged |= 4;
        plog("test5 loadout bot=%u slots=%u accepted=%u", bot, (unsigned)((end - rows) / 0x60), ok);
      }
    }
    if (ok) {
      t5_primary[bot] = spot_ptr(rows + 8);
      t5_plan[bot].failed = 0;
    } else if (t5_plan[bot].cls < 4) {
      t5_plan[bot].failed |= 1u << t5_plan[bot].cls;
    }
  }
  log_batch = NULL;
  ReleaseSRWLockExclusive(&elite_lock);
  return ok;
}
