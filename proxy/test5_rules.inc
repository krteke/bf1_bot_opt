/* MSK Alpha v0.5 / v0.5.1 combat, vehicle claim, respawn, and elite rules. */
enum { T5_CLAIM=1, T5_HIT=8, T5_WAIT=16, T5_SIGHT=512, T5_SMOKE=1024 };
static unsigned t5_features;
static Addr t5_world;
static unsigned t5_epoch;
static bool t5_global_driver, t5_reporting;
static volatile LONG t5_blocked;
static unsigned t5_extra_ms, t5_grace;
static bool t5_events;
static volatile LONG t5_counts[4];
static unsigned t5_scale[4] = {10000, 10000, 10000, 10000};
static unsigned t5_aim_percent = 100;
static bool t5_aim_boost, t5_damage_changed;
static volatile LONG t5_scaled[3], t5_hit_calls, t5_unknown, t5_aim_calls, t5_aim_adjusted;
static volatile LONG64 t5_latest_hit;
static volatile LONG t5_no_amount, t5_aim_ready, t5_firing, t5_aim_spread;
static SRWLOCK t5_hp_lock = SRWLOCK_INIT;
typedef struct { float raw, scaled, before, after; unsigned observed, lowered; } T5Health;
static T5Health t5_hp[2];
static volatile LONG t5_revision;
static _Thread_local struct { const BYTE *frame; float raw, scaled; LONG revision; unsigned role; } t5_pending_hit;
static void t5_read_cavalry(const WCHAR *file);
static void a5_reset_stats(void);

static void t5_reset_combat(void) {
  AcquireSRWLockExclusive(&t5_hp_lock);
  InterlockedIncrement(&t5_revision);
  memset(t5_hp, 0, sizeof t5_hp);
  ReleaseSRWLockExclusive(&t5_hp_lock);
  InterlockedExchange(&t5_firing, 0);
  InterlockedExchange(&t5_no_amount, 0);
  InterlockedExchange(&t5_aim_ready, 0);
  InterlockedExchange(&t5_aim_spread, 0);
  for (unsigned i = 0; i < 3; i++) InterlockedExchange(t5_scaled + i, 0);
  InterlockedExchange64(&t5_latest_hit, 0);
  InterlockedExchange(&t5_hit_calls, 0);
  InterlockedExchange(&t5_unknown, 0);
  InterlockedExchange(&t5_aim_calls, 0);
  InterlockedExchange(&t5_aim_adjusted, 0);
  a5_reset_stats();
}

static bool t5_read_combat(const WCHAR *file) {
  const WCHAR *s = L"OfflineAI";
  static const WCHAR *keys[] = {L"player_damage_dealt_percent", L"player_damage_taken_percent", L"ai_damage_percent"};
  unsigned global = profile_uint_setting(file, s, L"soldier_damage_percent", 100, 200);
  if (global < 50) global = 100;
  unsigned pct[3];
  bool changed = global != 100;
  for (unsigned i = 0; i < 3; i++) {
    pct[i] = profile_uint_setting(file, s, keys[i], 100, 300);
    if (pct[i] < 25) pct[i] = 100;
    if (pct[i] != 100) changed = true;
    __atomic_store_n(t5_scale + i, global * pct[i], __ATOMIC_RELAXED);
  }
  __atomic_store_n(t5_scale + 3, global * 100, __ATOMIC_RELAXED);
  __atomic_store_n(&t5_damage_changed, changed, __ATOMIC_RELAXED);
  unsigned aim = profile_uint_setting(file, L"Bots", L"AimErrorPercent", 100, 400);
  bool boost = GetPrivateProfileIntW(s, L"AimErrorBoost", 0, file) == 1;
  __atomic_store_n(&t5_aim_percent, aim, __ATOMIC_RELAXED);
  __atomic_store_n(&t5_aim_boost, boost, __ATOMIC_RELAXED);
  t5_reset_combat();
  plog("solo tuning global=%u dealt=%u taken=%u bots=%u aim=%u boost=%u", global, pct[0], pct[1], pct[2], aim, boost);
  t5_read_cavalry(file);
  return changed;
}

static float t5_native_error(void) {
  return *(const volatile float *)(repair_mod + a5m->data_aim_err);
}

typedef struct { float movement[2], yaw, pitch; BYTE fire; } T5Command;
static void t5_spread_command(T5Command *command, unsigned bot, ULONGLONG now) {
  if (!command->fire || !t5_active() || bot >= 254) return;
  InterlockedIncrement(&t5_firing);
  unsigned pct = __atomic_load_n(&t5_aim_percent, __ATOMIC_RELAXED);
  if (pct <= 100 || !__atomic_load_n(&t5_aim_boost, __ATOMIC_RELAXED)) return;
  unsigned h = bot_choice_hash((unsigned)((now + bot * 83u) / 350) * 257u + bot + 1);
  float radius = fminf(0.15f, (pct - 100) * 0.0005f);
  float x = ((float)(h & 65535) - 32767.5f) / 32767.5f;
  float y = ((float)(h >> 16) - 32767.5f) / 32767.5f;
  float yaw = command->yaw + radius * x;
  const float turn = 6.28318530718f;
  if (yaw < 0) yaw += turn;
  else if (yaw >= turn) yaw -= turn;
  command->yaw = yaw;
  command->pitch = fmaxf(-1.4f, fminf(1.4f, command->pitch + radius * 0.5f * y));
  InterlockedIncrement(&t5_aim_spread);
}

static bool t5_grace_active(unsigned team, ULONGLONG since, ULONGLONG now) {
  return t5_grace && t5_human_team(team) && now - since < t5_grace;
}

static bool t5_allowed(enum ClaimKind kind, unsigned team, Addr entity, Addr seats, bool reserve) {
  if (kind == CLAIM_UNKNOWN || !entity || !playing_team(team)) return true;
  unsigned percent = claim_percent[kind];
  bool grace = t5_grace && reserve;
  if (percent == 100 && !grace) return true;
  ULONGLONG since = 0;
  unsigned rank = claim_vacancy(t5_world, t5_epoch, team, claim_types[kind].pool, entity, seats, &since);
  if (grace && t5_grace_active(team, since, GetTickCount64())) return false;
  if (rank <= percent) return true;
  if (!InterlockedExchange(&t5_blocked, 1))
    plog("test5 vehicle stage=reserved kind=%u team=%u percent=%u", kind, team, percent);
  return false;
}

static enum ClaimKind t5_model(Addr entity) {
  if (spot_ptr(spot_ptr(entity + 0x210)) == t5_host + 0x2cd8758) return CLAIM_HORSE;
  char model[192];
  if (!read_game_string(spot_ptr(spot_ptr(entity + 0x30) + 0x1d8), model, sizeof model)) return CLAIM_UNKNOWN;
  return classify_hull(model, repair_mod + a5m->fn_hull);
}

#include "test5_cavalry.inc"
#include "alpha5_sight.inc"

static BYTE t5_claim_enter(Addr player, Addr entity, unsigned seat) {
  if (!seat && t5_owned(player) >= 0) {
    if (!claim_active && t5_drive) return t5_enter(player, entity, seat);
    enum ClaimKind kind = t5_model(entity);
    if (!t5_drive && kind < CLAIM_MG) return 0;
    if (claim_active && !t5_allowed(kind, spot_int(player + 0x1c34), entity, spot_ptr(entity + 0x1c0), false))
      return 0;
  }
  return t5_enter(player, entity, seat);
}

static bool t5_position(Addr body, SpotVec *point) {
  return body && ((BYTE (*)(Addr, SpotVec *))(repair_mod + a5m->fn_position))(body, point);
}

static bool t5_ground(enum ClaimKind kind) {
  return kind >= CLAIM_HEAVY && kind <= CLAIM_GROUND_TRANSPORT;
}

static void t5_request_fixed(Addr player, Addr body, unsigned team, ULONGLONG now) {
  static ULONGLONG start;
  static bool issued;
  if (!t5_fixed_yield || !body || !seat_input_focused() || !(key_state('E') & 0x8000) ||
      (key_state(VK_MENU) & 0x8000) || (key_state(VK_CONTROL) & 0x8000)) {
    start = 0; issued = false; return;
  }
  if (!start) start = now;
  if (issued || now - start < 180) return;
  issued = true;
  t5_yield_fixed(player, body, team);
}

static void t5_yield_fixed(Addr player, Addr body, unsigned team) {
  SpotVec foot;
  if (!t5_position(body, &foot)) return;
  int match = -1;
  unsigned n = spot_int(repair_mod + a5m->data_bot_count);
  if (n > 254) return;
  for (unsigned i = 0; i < n; i++) {
    Addr p = spot_ptr(repair_mod + a5m->data_bot_players + 8 * i);
    T5BotView row;
    if (!p || !t5_player_view(p, &row) || row.team != team || row.seat != 0) continue;
    Addr vehicle = row.vehicle;
    if (!vehicle || vehicle == row.body || t5_owned(p) != (int)i) continue;
    union { CrewSnapshot v; BYTE native[0x170]; } live = {0};
    if (!((BYTE (*)(Addr, void *))(repair_mod + a5m->fn_veh_info))(vehicle, &live) ||
        live.v.entity != vehicle || !live.v.count || !live.v.seats || seat_occupant(&live.v, 0) != p ||
        !(distance_xz2(foot, live.v.pos) < 9 && fabsf(foot.y - live.v.pos.y) < 2) ||
        t5_model(vehicle) < CLAIM_MG) continue;
    if (match >= 0) return;
    match = (int)i;
  }
  if (match >= 0 && spot_ptr(player + 0x1d18) == body) {
    t5_leave((unsigned)match, 0x5bdca916);
    plog("test5 fixed stage=yield_requested");
  }
}

typedef struct {
  Addr player, vehicle;
  ULONGLONG vacant;
  SpotVec last;
  Addr body;
  unsigned team;
  ULONGLONG ready;
  bool detached;
  bool measured;
} T5Sample;
static T5Sample t5_samples[255];

static void t5_track_body(T5Sample *s, Addr p, unsigned team, Addr body) {
  if (s->player != p || s->team != team) *s = (T5Sample){.player = p, .team = team};
  if (body) { s->detached = false; s->ready = 0; }
  else if (s->body) s->detached = true;
  s->body = body;
}

static bool t5_deploy_ready(T5Sample *s, Addr player, unsigned team, ULONGLONG now) {
  if (!s->detached || s->player != player || team != s->team) return true;
  if (!s->ready) s->ready = now + t5_extra_ms;
  return now >= s->ready;
}

static bool t5_rebuild(Addr player, unsigned bot, unsigned side, ULONGLONG now, bool at_point) {
  BYTE *built = (BYTE *)(repair_mod + a5m->data_bot_built + bot);
  if (*built != 1 || t5_plan[bot].player != player || (!at_point && !t5_plan[bot].assigned_elite) ||
      t5_for_bot(player, bot, side)) return false;
  unsigned cls = spot_int(repair_mod + a5m->data_bot_class + 4 * bot);
  if (cls != t5_plan[bot].cls) return false;
  if (cls >= 6 && cls <= 11 && t5_plan[bot].assigned_elite) {
    t5_plan[bot].assigned_elite = false;
    *built = 0;
    return true;
  }
  if (!at_point || cls >= 4 || !elite_limit || t5_wait_body[bot] == player ||
      t5_requested[side] || now < t5_kit_retry[side]) return false;
  T5Elite *open = NULL;
  unsigned used = 0;
  for (unsigned i = 0; i < 8; i++) {
    T5Elite *seat = &t5_elites[side][i];
    if (seat->player || now < seat->deadline) ++used;
    else if (!open) open = seat;
  }
  if (used >= elite_limit) return false;
  t5_requested[side] = true;
  *open = (T5Elite){.player = player, .bot = bot, .deadline = now + 30000};
  *built = 0;
  return true;
}

static BYTE t5_permission(Addr controller, Addr player, BotSpawnPermission check) {
  BYTE allowed = check(controller, player);
  T5BotView live;
  if (!allowed || !t5_active() || (!t5_extra_ms && !t5_loadout_ready) ||
      !t5_player_view(player, &live) || live.body) return allowed;
  int bot = t5_owned(player);
  if (bot < 0) return allowed;
  unsigned team = live.team;
  ULONGLONG now = GetTickCount64();
  if (t5_extra_ms && !t5_deploy_ready(t5_samples + bot, player, team, now)) return 0;
  if (!t5_loadout_ready || !playing_team(team) || live.vehicle ||
      spot_int(repair_mod + a5m->data_bot_teams + 4 * bot) != team) return allowed;
  AcquireSRWLockExclusive(&elite_lock);
  bool prepare = t5_rebuild(player, bot, team - 1, now, false);
  ReleaseSRWLockExclusive(&elite_lock);
  return prepare ? 0 : allowed;
}

static BYTE t5_finish_kit(T5KitBuild build, BYTE ok) {
  if (!build.kit) return ok;
  Addr player = build.player;
  unsigned bot = build.bot;
  T5BotView live;
  bool owner = t5_owned(player) == (int)bot && t5_player_view(player, &live) &&
               live.team == build.side + 1 && !live.body && !live.vehicle &&
               spot_int(repair_mod + a5m->data_bot_teams + 4 * bot) == live.team;
  bool restored = !build.role;
  if (owner && build.role && spot_ptr(build.row) == build.role) {
    if (spot_ptr(player + 0x11a8) == build.kit) t5_set_role(player, build.role);
    restored = spot_ptr(player + 0x11a8) == build.role;
  }
  AcquireSRWLockExclusive(&elite_lock);
  log_batch = &t5_build_log;
  T5Elite *seat = t5_for_bot(player, bot, build.side);
  if (seat && seat->kit == build.kit && !seat->spawned) {
    if (!owner || !restored || !ok || !seat->primary) {
      t5_release(seat, GetTickCount64(), !owner ? "owner_changed" :
                 !restored ? "role_restore_failed" : "build_rejected");
      ok = 0;
    } else if (build.role) {
      plog("test5 elite team=%u bot=%u stage=role_restored", build.side + 1, bot);
    }
  }
  log_batch = NULL;
  ReleaseSRWLockExclusive(&elite_lock);
  return ok;
}

typedef unsigned (*T5Submit)(Addr, BYTE);
#define T5_REBUILD (UINT64_C(1)<<32)
static uint64_t t5_infantry(Addr service, Addr player, unsigned bot, T5Submit submit) {
  T5BotView live;
  if (!t5_loadout_ready || !t5_active() || bot >= 254 || t5_owned(player) != (int)bot ||
      !t5_player_view(player, &live) || live.body || live.vehicle || !playing_team(live.team) ||
      spot_int(repair_mod + a5m->data_bot_teams + 4 * bot) != live.team) return submit(service, 1);
  unsigned side = live.team - 1;
  AcquireSRWLockExclusive(&elite_lock);
  bool rebuild = t5_rebuild(player, bot, side, GetTickCount64(), true);
  T5Elite *seat = t5_for_bot(player, bot, side);
  bool verify = seat && seat->primary && !seat->spawned && !seat->submitted;
  ReleaseSRWLockExclusive(&elite_lock);
  if (rebuild) return T5_REBUILD;
  unsigned result = submit(service, 1);
  if (verify) {
    AcquireSRWLockExclusive(&elite_lock);
    seat = t5_for_bot(player, bot, side);
    if (seat && !seat->spawned && !seat->submitted) {
      ULONGLONG now = GetTickCount64();
      log_batch = &t5_build_log;
      plog("test5 elite team=%u bot=%u stage=submit result=%u", side + 1, bot, result);
      if (!result) {
        seat->submitted = true;
        seat->deadline = now + 30000;
      } else {
        t5_release(seat, now, "submit_rejected");
        t5_rebuild(player, bot, side, now, false);
      }
      log_batch = NULL;
    }
    ReleaseSRWLockExclusive(&elite_lock);
  }
  return result;
}

static bool t5_live_elite(const T5Elite *seat, bool *visual, bool *bound) {
  Addr hp = spot_ptr(seat->body + 0x210);
  float health;
  if (!hp || !spot_read(hp + 0x20, &health, sizeof health) || !isfinite(health) || health <= 0) return false;
  unsigned offset = spot_int(t5_host + 0x3494f10);
  if (offset >= 0x1de0 && offset <= 0x4000) {
    Addr first = spot_ptr(seat->player + offset + 8), end = spot_ptr(seat->player + offset + 16);
    *visual = first && end > first && end - first <= 128 * 8 &&
      elite_contains(elite_choices(seat->kit, 0x30), spot_ptr(first));
  }
  Addr component = spot_ptr(seat->body + 0x8e0);
  if (spot_ptr(component) != t5_host + 0x2c69858) return false;
  Addr begin = spot_ptr(component + 0x7c0), end = spot_ptr(component + 0x7c8);
  if (!begin || end <= begin || (end - begin) % 8 || end - begin > 0x200) return false;
  Addr weapon = spot_ptr(begin);
  if (spot_ptr(weapon) != t5_host + 0x2c6e6b8) return false;
  Addr bp = spot_ptr(seat->primary + 0xc8);
  *bound = elite_bound_reference(weapon, 0x2b0, seat->primary, bp, bp ? spot_ptr(bp + 0x40) : 0) != 0;
  return *visual && *bound;
}

static void t5_observe_elites(ULONGLONG now, const T5Roster *view) {
  unsigned alive[2] = {0}, pending = 0, accepted = 0;
  LogBatch batch;
  batch.used = 0;
  log_batch = &batch;
  AcquireSRWLockExclusive(&elite_lock);
  if (t5_build_log.used) {
    batch.used = t5_build_log.used;
    memcpy(batch.text, t5_build_log.text, batch.used + 1);
    t5_build_log.used = 0;
  }
  t5_refresh(now);
  memset(t5_requested, 0, sizeof t5_requested);
  for (unsigned i = 0; i < ARRAYSIZE(t5_wait_body); ++i) {
    Addr p = t5_wait_body[i];
    if (!p) continue;
    const T5BotView *row = i < view->n ? view->bots + i : NULL;
    if (row && row->player == p) {
      if (row->body) t5_wait_body[i] = 0;
    } else if (t5_owned(p) != (int)i || spot_ptr(p + 0x1d18)) t5_wait_body[i] = 0;
  }
  for (unsigned side = 0; side < 2; side++) for (unsigned i = 0; i < 8; i++) {
    T5Elite *seat = &t5_elites[side][i];
    if (!seat->player) continue;
    Addr p = seat->player;
    const T5BotView *row = seat->bot < view->n ? view->bots + seat->bot : NULL;
    bool known = row && row->player == p;
    if (known ? row->team != side + 1 : (t5_owned(p) != (int)seat->bot || spot_int(p + 0x1c34) != side + 1)) {
      t5_release(seat, now, "owner_changed");
      continue;
    }
    Addr body = known ? row->body : spot_ptr(p + 0x1d18);
    if (seat->body && seat->body != body) {
      t5_release(seat, now, "left");
      continue;
    }
    if (!seat->spawned) {
      if (!seat->body && body) {
        seat->body = body;
        seat->deadline = now + 5000;
      }
      bool visual = false, bound = false;
      if (body && seat->primary && t5_live_elite(seat, &visual, &bound)) {
        seat->spawned = true;
        ++t5_total[side];
        plog("test5 elite team=%u bot=%u kit=%s stage=spawned", side + 1, seat->bot, elite_names[seat->kind]);
      } else if (now >= seat->deadline) {
        unsigned bot = seat->bot;
        plog("test5 elite bot=%u body=%u visual=%u primary=%u submitted=%u", bot, !!body, visual, bound, seat->submitted);
        t5_release(seat, now, body ? "spawn_unverified" : "not_deployed");
        if (!body && t5_owned(p) == (int)bot) t5_rebuild(p, bot, side, now, false);
        continue;
      }
    }
    if (seat->spawned) ++alive[side];
    else {
      ++pending;
      if (seat->submitted) ++accepted;
    }
  }
  unsigned state = alive[0] + 16 * alive[1] + 256 * pending + 65536 * accepted;
  if (state != t5_last_count) {
    plog("test5 elite count active=%u/%u pending=%u total=%u/%u accepted=%u",
         alive[0], alive[1], pending, t5_total[0], t5_total[1], accepted);
    t5_last_count = state;
  }
  ReleaseSRWLockExclusive(&elite_lock);
  log_batch = NULL;
  if (batch.used) log_write(batch.text, batch.used);
}

static bool t5_bot_victim(Addr body) {
  unsigned n = spot_int(repair_mod + a5m->data_bot_count);
  if (n > 254) return false;
  for (unsigned i = 0; i < n; i++) {
    T5Sample *s = t5_samples + i;
    if (s->body == body && t5_owned(s->player) == (int)i && spot_ptr(s->player + 0x1d18) == body) return true;
  }
  if (!n) return false;
  Addr bots[254];
  if (!spot_read(repair_mod + a5m->data_bot_players, bots, n * sizeof(Addr))) return false;
  for (unsigned i = 0; i < n; i++)
    if (bots[i] && spot_ptr(bots[i] + 0x1d18) == body && t5_owned(bots[i]) == (int)i) return true;
  return false;
}

static const BYTE *t5_damage(const BYTE *hit, BYTE *local, Addr attacker, Addr body) {
  t5_pending_hit.frame = NULL;
  if (!t5_events && !__atomic_load_n(&t5_damage_changed, __ATOMIC_RELAXED)) return hit;
  if (!t5_active() || !body) return hit;
  InterlockedIncrement(&t5_hit_calls);
  bool incoming, outgoing;
  if (alpha_server) {
    incoming = t5_is_human(0, body);
    outgoing = attacker && t5_is_human(attacker, 0);
    if ((incoming && outgoing) || (!outgoing && t5_owned(attacker) < 0)) return hit;
  } else {
    Addr player = t5_human;
    Addr id = spot_ptr(repair_mod + a5m->data_local_id);
    if (!id || spot_ptr(player + 0x38) != id) return hit;
    incoming = spot_ptr(player + 0x1d18) == body;
    outgoing = !incoming && (attacker == player || (attacker && spot_ptr(attacker + 0x38) == id));
  }
  if (!t5_events && !incoming && !outgoing &&
      __atomic_load_n(t5_scale + 2, __ATOMIC_RELAXED) == 10000 &&
      __atomic_load_n(t5_scale + 3, __ATOMIC_RELAXED) == 10000) return hit;
  if (!incoming && !t5_bot_victim(body)) {
    if (outgoing) InterlockedIncrement(&t5_unknown);
    return hit;
  }
  unsigned role = incoming ? 1 : outgoing ? 0 : t5_owned(attacker) >= 0 ? 2 : 3;
  if (t5_events) InterlockedIncrement(&t5_counts[role]);
  unsigned factor = __atomic_load_n(t5_scale + role, __ATOMIC_RELAXED);
  if (factor == 10000) return hit;
  float amount;
  if (!hit || !spot_read((Addr)hit + 0x88, &amount, sizeof amount) || !isfinite(amount) || amount <= 0) {
    if (outgoing) InterlockedIncrement(&t5_no_amount);
    return hit;
  }
  const BYTE *result = scaled_hit_copy(hit, local, factor / 10000.0f);
  if (role < 3 && result == local) {
    float pair[2] = {amount, 0};
    memcpy(pair + 1, result + 0x88, sizeof(float));
    if (pair[0] != pair[1]) {
      InterlockedIncrement(t5_scaled + role);
      if (outgoing) {
        LONG64 value;
        memcpy(&value, pair, sizeof value);
        InterlockedExchange64(&t5_latest_hit, value);
      }
      if (outgoing || (incoming && t5_owned(attacker) >= 0)) {
        t5_pending_hit.frame = local;
        t5_pending_hit.raw = amount;
        t5_pending_hit.scaled = pair[1];
        t5_pending_hit.revision = InterlockedCompareExchange(&t5_revision, 0, 0);
        t5_pending_hit.role = role;
      }
    }
  }
  return result;
}

static void t5_damage_result(const BYTE *frame, float before, float after) {
  if (t5_pending_hit.frame != frame) return;
  t5_pending_hit.frame = NULL;
  if (!isfinite(before) || !isfinite(after) || before <= 0) return;
  AcquireSRWLockExclusive(&t5_hp_lock);
  if (t5_pending_hit.revision == t5_revision) {
    T5Health *hp = t5_hp + t5_pending_hit.role;
    ++hp->observed;
    if (before > after) {
      ++hp->lowered;
      hp->raw = t5_pending_hit.raw;
      hp->scaled = t5_pending_hit.scaled;
      hp->before = before;
      hp->after = after;
    }
  }
  ReleaseSRWLockExclusive(&t5_hp_lock);
}

static void t5_report_combat(void) {
  LONG64 value = InterlockedCompareExchange64(&t5_latest_hit, 0, 0);
  float pair[2];
  memcpy(pair, &value, sizeof pair);
  AcquireSRWLockShared(&t5_hp_lock);
  T5Health out = t5_hp[0], in = t5_hp[1];
  ReleaseSRWLockShared(&t5_hp_lock);
  plog("solo applied outgoing=%ld incoming=%ld bots=%ld unmatched=%ld last=%.3f/%.3f aim_native=%.2f aim_calls=%ld adjusted=%ld hit_calls=%ld"
       " soldier=1 invalid=%ld ready=%ld firing=%ld spread=%ld hp_samples=%u hp_down=%u hit=%.3f/%.3f hp=%.3f/%.3f"
       " taken_samples=%u taken_down=%u taken_hit=%.3f/%.3f taken_hp=%.3f/%.3f",
       InterlockedCompareExchange(t5_scaled, 0, 0), InterlockedCompareExchange(t5_scaled + 1, 0, 0),
       InterlockedCompareExchange(t5_scaled + 2, 0, 0), InterlockedCompareExchange(&t5_unknown, 0, 0),
       pair[0], pair[1], t5_native_error(), InterlockedCompareExchange(&t5_aim_calls, 0, 0),
       InterlockedCompareExchange(&t5_aim_adjusted, 0, 0), InterlockedCompareExchange(&t5_hit_calls, 0, 0),
       InterlockedCompareExchange(&t5_no_amount, 0, 0), InterlockedCompareExchange(&t5_aim_ready, 0, 0),
       InterlockedCompareExchange(&t5_firing, 0, 0), InterlockedCompareExchange(&t5_aim_spread, 0, 0),
       out.observed, out.lowered, out.raw, out.scaled, out.before, out.after,
       in.observed, in.lowered, in.raw, in.scaled, in.before, in.after);
  t5_report_cavalry();
  if (t5_features & T5_SIGHT) a5_report_sight();
}

static struct {
  unsigned n, samples;
  LONG64 ticks, peak;
  ULONGLONG due;
} t5_cost;

static void t5_record_cost(ULONGLONG now, unsigned n, unsigned registered, LONG64 start) {
  LONG64 dt = spot_enter() - start;
  if (t5_cost.n != n) {
    t5_cost.n = n;
    t5_cost.samples = 0;
    t5_cost.ticks = t5_cost.peak = 0;
  }
  ++t5_cost.samples;
  t5_cost.ticks += dt;
  if (dt > t5_cost.peak) t5_cost.peak = dt;
  if (now < t5_cost.due) return;
  LARGE_INTEGER hz;
  QueryPerformanceFrequency(&hz);
  double us = 1e6 / hz.QuadPart;
  plog("test5 perf roster bots=%u registered=%u samples=%u avg_us=%.1f peak_us=%.1f"
       " callback_tid=%lu tid_changes=%u callback_max_ms=%.2f callback_over_50ms=%u",
       n, registered, t5_cost.samples, t5_cost.ticks * us / t5_cost.samples, t5_cost.peak * us,
       t5_cadence.tid, t5_cadence.changes, t5_cadence.peak * us / 1000., t5_cadence.over50);
  t5_cadence.peak = 0;
  if (t5_features & (T5_HIT | T5_SIGHT)) t5_report_combat();
  t5_cadence.over50 = t5_cadence.changes = 0;
  t5_cost.samples = 0;
  t5_cost.ticks = t5_cost.peak = 0;
  t5_cost.due = now + 5000;
}

static void t5_poll_roster(Addr manager, Addr slots, unsigned count, ULONGLONG now);
static unsigned t5_spawns, t5_losses;
static ULONGLONG t5_report;

static void t5_update_world(Addr manager, Addr slots, unsigned count, ULONGLONG now) {
  static ULONGLONG next;
  Addr world = spot_ptr(t5_host + 0x39c62e8);
  if (world != t5_world) {
    t5_world = world;
    t5_reset_cavalry();
    if (alpha_server) t5_server_reset();
    AcquireSRWLockExclusive(&elite_lock);
    if (t5_build_log.used) {
      log_write(t5_build_log.text, t5_build_log.used);
      t5_build_log.used = 0;
    }
    __atomic_add_fetch(&t5_list_epoch, 1, __ATOMIC_RELAXED);
    memset(t5_elites, 0, sizeof t5_elites);
    memset(t5_wait_body, 0, sizeof t5_wait_body);
    memset(t5_requested, 0, sizeof t5_requested);
    memset(t5_kit_retry, 0, sizeof t5_kit_retry);
    memset(t5_total, 0, sizeof t5_total);
    memset(t5_plan, 0, sizeof t5_plan);
    memset(t5_primary, 0, sizeof t5_primary);
    t5_logged = 0;
    t5_filtered = t5_tripwire = 0;
    t5_last_count = UINT32_MAX;
    plog("test5 elite stage=world_reset");
    ReleaseSRWLockExclusive(&elite_lock);
    AcquireSRWLockExclusive(&sight_lock);
    a5_type_count = 0;
    memset(sight_clouds, 0, sizeof sight_clouds);
    __atomic_store_n(&sight_live_until, 0, __ATOMIC_RELAXED);
    ReleaseSRWLockExclusive(&sight_lock);
    t5_reset_combat();
    t5_human = 0;
    for (unsigned i = 0; i < 4; i++) InterlockedExchange(t5_counts + i, 0);
    ++t5_epoch;
    t5_spawns = t5_losses = 0;
    memset(&t5_cost, 0, sizeof t5_cost);
    memset(&t5_cadence, 0, sizeof t5_cadence);
    memset(t5_samples, 0, sizeof t5_samples);
    next = t5_report = 0;
  }
  if (claim_active) observe_claim_world(now, world, t5_epoch);
  if (now < next || (!t5_global_driver && !t5_reporting && !t5_grace && !t5_fixed_yield &&
      !(t5_priority & (T5_SEATS | T5_TEAMS)) && !(t5_features & (T5_WAIT | T5_HIT | T5_SIGHT)))) return;
  next = now + 400;
  t5_poll_roster(manager, slots, count, now);
}

static __attribute__((noinline)) void t5_poll_roster(Addr manager, Addr slots, unsigned count, ULONGLONG now) {
  LONG64 start = spot_enter();
  T5Match match = {0};
  T5Roster view = {0};
  bool first_local = !t5_active();
  t5_human = 0;
  if (!t5_scan(slots, count, 0, &match, &view) || manager != spot_ptr(spot_ptr(t5_host + 0x39c62e0) + 0x68)) {
    if (alpha_server) t5_server_reset();
    return;
  }
  if (alpha_server) t5_server_roster(&view.guests, now);
  unsigned registered = match.members[0] + match.members[1] + match.members[2] - (alpha_server ? view.guests.count : 1);
  if (first_local && !alpha_server) plog("test5 roster local=1 teams=%u/%u", match.members[1], match.members[2]);
  bool sample = (t5_reporting || t5_events) && now >= t5_report;
  unsigned n = view.n, alive = 0, mounted = 0, walking = 0, still = 0;
  t5_human = match.local;
  t5_local_slot = match.local_slot;
  if (sight_smoke) {
    if (t5_human) a5_inventory(t5_human, spot_ptr(t5_human + 0x1d18), -1);
    for (unsigned i = 0; i < view.guests.count; i++) {
      const T5Guest *g = view.guests.players + i;
      if (t5_guest_live(g, view.guests.slots)) a5_inventory(g->player, g->body, -1);
    }
  }
  if (t5_loadout_ready) t5_observe_elites(now, &view);
  bool track = t5_global_driver || t5_reporting || t5_extra_ms || (t5_features & T5_HIT) || sight_smoke;
  if (n < t5_cost.n) memset(t5_samples + n, 0, (t5_cost.n - n) * sizeof *t5_samples);
  for (unsigned i = 0; track && i < n; i++) {
    const T5BotView *row = view.bots + i;
    Addr p = row->player;
    if (!p) { t5_samples[i] = (T5Sample){0}; continue; }
    unsigned team = row->team;
    Addr body = row->body, vehicle = row->vehicle;
    if (body == vehicle) vehicle = 0;
    T5Sample *s = &t5_samples[i];
    Addr last = s->player == p ? s->body : 0;
    t5_track_body(s, p, team, body);
    if (sight_smoke && body && !vehicle) a5_inventory(p, body, (int)i);
    if (s->vehicle != vehicle) { s->vehicle = vehicle; s->vacant = 0; s->measured = false; }
    if (body) ++alive;
    if (vehicle) ++mounted;
    if (last && !body) ++t5_losses;
    if (!last && body) ++t5_spawns;
    if (!body) s->measured = false;
    if (sample && t5_reporting && body && !vehicle) {
      SpotVec pos;
      if (t5_position(body, &pos)) {
        if (s->measured) {
          if (distance_xz2(pos, s->last) >= 1) walking++; else still++;
        }
        s->last = pos; s->measured = true;
      }
    }
    if (!t5_global_driver || !vehicle || !body || !playing_team(team) || t5_swap.vehicle == vehicle ||
        t5_driver.vehicle == vehicle) continue;
    unsigned seat = row->seat;
    CrewSnapshot v = {0};
    if (!seat || !t5_vehicle(vehicle, &v) || seat >= v.count || seat_occupant(&v, seat) != p ||
        seat_occupant(&v, 0) != 0) { s->vacant = 0; continue; }
    if (!s->vacant) s->vacant = now;
    if (now < s->vacant + t5_driver_delay) continue;
    s->vacant = now + 1500;
    enum ClaimKind kind = t5_model(vehicle);
    if (!t5_ground(kind) || !t5_allowed(kind, team, vehicle, v.seats, false)) continue;
    bool first = true;
    for (unsigned j = 1; j < seat; j++) if (t5_owned(seat_occupant(&v, j)) >= 0) { first = false; break; }
    if (first && t5_owned(p) == (int)i && spot_ptr(p + 0x1d38) == vehicle && spot_ptr(p + 0x1d18) == body &&
        spot_int(p + 0x1c34) == team && spot_int(p + 0x1d30) == seat &&
        seat_occupant(&v, seat) == p && !seat_occupant(&v, 0)) {
      t5_enter(p, vehicle, 0);
      plog("test5 takeover seat=%u confirmed=%u", seat, seat_occupant(&v, 0) == p);
    }
  }
  if (sample) {
    if (t5_events) plog("test5 combat outgoing=%ld incoming=%ld bots=%ld other=%ld",
        InterlockedExchange(t5_counts, 0), InterlockedExchange(t5_counts + 1, 0),
        InterlockedExchange(t5_counts + 2, 0), InterlockedExchange(t5_counts + 3, 0));
    if (t5_reporting) plog("test5 sample bots=%u alive=%u mounted=%u moving=%u still=%u appeared=%u disappeared=%u",
         n, alive, mounted, walking, still, t5_spawns, t5_losses);
    t5_spawns = t5_losses = 0;
    t5_report = now + 5000;
  }
  t5_record_cost(now, n, registered, start);
}
