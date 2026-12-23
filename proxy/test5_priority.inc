/* MSK 5161504 Alpha v0.5 / v0.5.1 roster, seat priority, and team transfer. */
enum { T5_SEATS=1, T5_TEAMS=2, T5_NAMES=4, T5_WORLD=8 };
#define T5_BOT_BASE UINT64_C(0x4246314400000000)
static unsigned t5_priority;
static Addr t5_host;
static Addr t5_human;
static unsigned t5_local_slot;
static NativeSeatEnter t5_enter;
static NativeTeam t5_change;
static unsigned (*t5_squad)(Addr);
static BYTE (*t5_set_squad)(Addr, Addr, unsigned, unsigned);
static struct { Addr player; unsigned target; ULONGLONG due; } t5_pending_team;
static void (*t5_assign)(Addr, unsigned);
static void (*t5_leave)(unsigned, unsigned);
static SeatRequest t5_swap;
static unsigned t5_driver_delay;
static bool t5_fixed_yield, t5_drive = true;
static BYTE t5_claim_enter(Addr player, Addr entity, unsigned seat);

static bool t5_mounted(Addr player) {
  Addr vehicle = spot_ptr(player + 0x1d38);
  return vehicle && vehicle != spot_ptr(player + 0x1d18);
}

static struct {
  Addr player, vehicle;
  unsigned seat;
  ULONGLONG due;
} t5_driver;

static unsigned t5_bot_index(Addr id) {
  return (id & ~(Addr)255) == T5_BOT_BASE ? (unsigned)(id & 255) - 1 : UINT32_MAX;
}

static int t5_owned(Addr player) {
  if (!player || player == UINTPTR_MAX) return -1;
  unsigned i = t5_bot_index(spot_ptr(player + 0x38));
  if (i >= 254 || i >= spot_int(repair_mod + a5m->data_bot_count) ||
      spot_ptr(repair_mod + a5m->data_bot_players + 8 * i) != player) return -1;
  return (int)i;
}

typedef struct {
  Addr local, candidate, requester;
  unsigned members[3], local_slot;
} T5Match;

typedef struct {
  Addr player, body, vehicle;
  unsigned team, slot, seat;
} T5BotView;
typedef struct {
  Addr player, id, body, vehicle;
  unsigned slot, team;
} T5Guest;
typedef struct {
  T5Guest players[255];
  unsigned count, teams;
  Addr slots;
} T5Guests;
typedef struct {
  T5BotView bots[254];
  unsigned n;
  T5Guests guests;
} T5Roster;

static T5Guests t5_guests;
static SRWLOCK t5_guest_lock = SRWLOCK_INIT;
static LONG t5_server_ready;

static bool t5_active(void) {
  return alpha_server ? __atomic_load_n(&t5_server_ready, __ATOMIC_ACQUIRE) != 0 : t5_human != 0;
}

static void t5_publish_guests(const T5Guests *next) {
  AcquireSRWLockExclusive(&t5_guest_lock);
  if (next) {
    t5_guests.slots = next->slots;
    t5_guests.count = next->count;
    t5_guests.teams = next->teams;
    memcpy(t5_guests.players, next->players, sizeof(T5Guest) * next->count);
  } else {
    t5_guests.count = t5_guests.teams = 0;
  }
  __atomic_store_n(&t5_server_ready, next != NULL, __ATOMIC_RELEASE);
  ReleaseSRWLockExclusive(&t5_guest_lock);
}

static bool t5_guest_live(const T5Guest *g, Addr slots) {
  return spot_ptr(slots + 8 * g->slot) == g->player && spot_ptr(g->player + 0x38) == g->id &&
         spot_int(g->player + 0x1d08) == g->slot;
}

static bool t5_is_human(Addr player, Addr body) {
  if (!alpha_server) return player && player == t5_human;
  T5Guest g = {0};
  AcquireSRWLockShared(&t5_guest_lock);
  Addr slots = t5_guests.slots;
  for (unsigned i = 0; i < t5_guests.count; i++) {
    const T5Guest *p = t5_guests.players + i;
    if (player ? p->player == player : (body && spot_ptr(p->player + 0x1d18) == body)) { g = *p; break; }
  }
  ReleaseSRWLockShared(&t5_guest_lock);
  return g.player && t5_guest_live(&g, slots) && (!body || spot_ptr(g.player + 0x1d18) == body);
}

static bool t5_human_team(unsigned team) {
  if (!alpha_server) return t5_human && spot_int(t5_human + 0x1c34) == team;
  AcquireSRWLockShared(&t5_guest_lock);
  bool present = (t5_guests.teams & (1u << team)) != 0;
  ReleaseSRWLockShared(&t5_guest_lock);
  return present;
}

static bool t5_player_view(Addr p, T5BotView *b) {
  BYTE fields[0x1d40 - 0x1c34];
  if (!spot_read(p + 0x1c34, fields, sizeof fields)) return false;
  b->player = p;
  memcpy(&b->team, fields, sizeof b->team);
  memcpy(&b->slot, fields + (0x1d08 - 0x1c34), sizeof b->slot);
  memcpy(&b->body, fields + (0x1d18 - 0x1c34), sizeof b->body);
  memcpy(&b->seat, fields + (0x1d30 - 0x1c34), sizeof b->seat);
  memcpy(&b->vehicle, fields + (0x1d38 - 0x1c34), sizeof b->vehicle);
  return true;
}

static bool t5_scan(Addr slots, unsigned count, unsigned target, T5Match *match, T5Roster *view) {
  Addr roster[255], id = alpha_server ? 0 : spot_ptr(repair_mod + a5m->data_local_id);
  if ((!alpha_server && (!id || (id & ~(Addr)255) == T5_BOT_BASE)) || !slots || !count || count > 255 ||
      !spot_read(slots, roster, count * sizeof(Addr))) return false;
  Addr owners[254];
  if (view) {
    view->guests.slots = slots;
    view->n = spot_int(repair_mod + a5m->data_bot_count);
    if (view->n > ARRAYSIZE(owners) || (view->n &&
        !spot_read(repair_mod + a5m->data_bot_players, owners, view->n * sizeof(Addr)))) return false;
  }
  unsigned best = 0;
  for (unsigned i = 0; i < count; i++) {
    Addr p = roster[i];
    if (!p) continue;
    if (view) {
      T5BotView row;
      if (!t5_player_view(p, &row) || row.slot != i || row.team > 2) return false;
      Addr identity = spot_ptr(p + 0x38);
      if (alpha_server && (identity & ~(Addr)255) != T5_BOT_BASE) {
        if (!identity || identity == UINTPTR_MAX) return false;
        for (unsigned j = 0; j < view->n; j++) if (owners[j] == p) return false;
        T5Guests *guests = &view->guests;
        for (unsigned j = 0; j < guests->count; j++) if (guests->players[j].id == identity) return false;
        guests->players[guests->count++] = (T5Guest){p, identity, row.body, row.vehicle, i, row.team};
        guests->teams |= 1u << row.team;
      } else if (!alpha_server && identity == id) {
        if (match->local) return false;
        match->local = p;
        match->local_slot = i;
      } else {
        unsigned bot = t5_bot_index(identity);
        if (bot >= view->n || owners[bot] != p || view->bots[bot].player) return false;
        view->bots[bot] = row;
      }
      ++match->members[row.team];
      continue;
    }
    if (spot_int(p + 0x1d08) != i) return false;
    unsigned team = spot_int(p + 0x1c34);
    if (team > 2) return false;
    match->members[team]++;
    Addr identity = spot_ptr(p + 0x38);
    if (alpha_server && (identity & ~(Addr)255) != T5_BOT_BASE) {
      if (!t5_is_human(p, 0)) return false;
      if (p == match->requester) match->local = p;
      continue;
    }
    if (!alpha_server && identity == id) {
      if (match->local) return false;
      match->local = p;
      continue;
    }
    int bot = t5_owned(p);
    if (bot < 0) return false;
    if (!target || team != target || t5_mounted(p) ||
        spot_int(repair_mod + a5m->data_bot_teams + 4 * bot) != team) continue;
    if (t5_for_bot(p, (unsigned)bot, team - 1)) continue;
    unsigned rank = spot_ptr(p + 0x1d18) ? 1 : 2;
    if (rank >= best) { best = rank; match->candidate = p; }
  }
  return (alpha_server && view) || match->local != 0;
}

static bool t5_match(Addr slots, unsigned count, unsigned target, T5Match *match) {
  return t5_scan(slots, count, target, match, NULL);
}

static bool t5_transfer(Addr bot, unsigned from, unsigned to) {
  int i = t5_owned(bot);
  if (i < 0 || spot_int(bot + 0x1c34) != from || t5_mounted(bot) ||
      spot_int(repair_mod + a5m->data_bot_teams + 4 * i) != from) return false;
  if (spot_ptr(bot + 0x1d18)) t5_change(t5_host + 0x3a06cf0, bot, to, 1, 0);
  else t5_assign(bot, to);
  if (spot_int(bot + 0x1c34) != to) return false;
  *(unsigned *)(repair_mod + a5m->data_bot_teams + 4 * i) = to;
  *(BYTE *)(repair_mod + a5m->data_bot_built + i) = 0; /* rebuild for the new faction */
  return true;
}

static bool t5_open(Addr manager, Addr player, unsigned from, unsigned expected) {
  T5Match check = {.requester = player};
  return manager == spot_ptr(spot_ptr(t5_host + 0x39c62e0) + 0x68) &&
    t5_match(spot_ptr(manager + 0x2c0), spot_int(manager + 0x10), 0, &check) &&
    check.local == player && spot_int(player + 0x1c34) == from &&
    !spot_ptr(player + 0x1d18) && !spot_ptr(player + 0x1d38) &&
    check.members[3 - from] == expected && expected < check.members[from];
}

static BYTE t5_team(Addr service, Addr player, unsigned to, BYTE flag, BYTE check_capacity) {
  (void)check_capacity;
  Addr manager = spot_ptr(spot_ptr(t5_host + 0x39c62e0) + 0x68);
  unsigned from = spot_int(player + 0x1c34);
  T5Match match = {.requester = player};
  if (service != t5_host + 0x3a06cf0 || !playing_team(from) || to != 3 - from ||
      !t5_match(spot_ptr(manager + 0x2c0), spot_int(manager + 0x10), to, &match) ||
      player != match.local) {
    plog("test5 team from=%u to=%u confirmed=0 reason=roster", from, to);
    return 0;
  }
  Addr bot = match.candidate;
  bool moved = bot && match.members[to] >= match.members[from] && t5_transfer(bot, to, from);
  unsigned expected = match.members[to] - moved;
  if (t5_swap.player == player) t5_swap = (SeatRequest){0};
  if (t5_driver.player == player) t5_driver.due = 0;
  t5_change(service, player, to, flag, 0);
  unsigned squad = 0, step = 0;
  if (t5_open(manager, player, from, expected)) {
    squad = t5_squad(player);
    if (squad && squad <= 32) {
      t5_set_squad(service, player, 0, 0);
      if (t5_open(manager, player, from, expected) && !t5_squad(player)) {
        step = 1;
        t5_change(service, player, to, flag, 0);
      }
    }
    if (squad <= 32 && t5_open(manager, player, from, expected) && !t5_squad(player)) {
      step = 2;
      t5_assign(player, to);
    }
  }
  bool changed = spot_int(player + 0x1c34) == to;
  if (!changed) {
    if (squad && squad <= 32 && t5_open(manager, player, from, expected) && !t5_squad(player))
      t5_set_squad(service, player, squad, 0);
    if (moved && !t5_transfer(bot, from, to)) plog("test5 priority: bot team rollback failed");
  }
  t5_pending_team.player = changed ? player : 0;
  t5_pending_team.target = to;
  t5_pending_team.due = GetTickCount64() + 750;
  plog("test5 team from=%u to=%u before=%u/%u swap=%u confirmed=%u step=%u squad=%u", from, to,
       match.members[1], match.members[2], moved, changed, step, squad);
  return changed;
}

static void t5_check_team(Addr slots, unsigned count, ULONGLONG now) {
  if (!t5_pending_team.player || now < t5_pending_team.due) return;
  T5Match m = {.requester = t5_pending_team.player};
  if (t5_match(slots, count, 0, &m) && m.local == t5_pending_team.player) {
    unsigned actual = spot_int(m.local + 0x1c34);
    plog("test5 team check target=%u actual=%u teams=%u/%u confirmed=%u",
         t5_pending_team.target, actual, m.members[1], m.members[2], actual == t5_pending_team.target);
  } else {
    plog("test5 team check unavailable");
  }
  t5_pending_team.player = 0;
}

static bool t5_vehicle(Addr vehicle, CrewSnapshot *v) {
  Addr bounds[2];
  if (!spot_read(vehicle + 0x1c0, bounds, sizeof bounds) || !bounds[0] || bounds[1] <= bounds[0] ||
      bounds[1] - bounds[0] > 64 * sizeof(Addr) || (bounds[1] - bounds[0]) % sizeof(Addr)) return false;
  v->seats = bounds[0];
  v->count = (unsigned)((bounds[1] - bounds[0]) / sizeof(Addr));
  return true;
}

static enum ClaimKind t5_model(Addr entity);
static BYTE (*a5_dismount)(Addr, BYTE, BYTE);

static bool a5_giant(Addr vehicle, unsigned team) {
  return a5_dismount && vehicle && playing_team(team) && spot_int(vehicle + 0x154) == team &&
         t5_model(vehicle) == CLAIM_BEHEMOTH;
}

static bool a5_exit(Addr player, Addr vehicle, unsigned seat, const CrewSnapshot *v) {
  if (seat >= v->count || seat_occupant(v, seat) != player || spot_ptr(player + 0x1d38) != vehicle ||
      spot_int(player + 0x1d30) != seat || spot_ptr(player + 0x1d58) != vehicle ||
      spot_int(player + 0x1d50) != seat) return false;
  a5_dismount(player, 0, 1);
  return seat_occupant(v, seat) == 0 && spot_ptr(player + 0x1d38) != vehicle;
}

static void t5_seat(Addr player, Addr vehicle, unsigned keys, ULONGLONG now) {
  SeatRequest *r = &t5_swap;
  CrewSnapshot v = {0};
  unsigned team = spot_int(player + 0x1c34), from = spot_int(player + 0x1d30);
  if (!vehicle || !playing_team(team) || !t5_vehicle(vehicle, &v) || from >= v.count ||
      spot_ptr(player + 0x1d38) != vehicle || seat_occupant(&v, from) != player) {
    *r = (SeatRequest){0};
    return;
  }
  if (!r->vehicle && keys) {
    unsigned to = (unsigned)__builtin_ctz(keys);
    if (to == from || to >= v.count) return;
    Addr bot = seat_occupant(&v, to);
    if (!bot) {
      t5_enter(player, vehicle, to);
      plog("test5 seat from=%u to=%u confirmed=%u refill=0", from, to,
           seat_occupant(&v, to) == player && spot_int(player + 0x1d30) == to);
      return;
    }
    int i = t5_owned(bot);
    if (i < 0 || spot_int(bot + 0x1c34) != team || spot_ptr(bot + 0x1d38) != vehicle ||
        spot_int(bot + 0x1d30) != to) return;
    *r = (SeatRequest){player, vehicle, v.seats, bot, from, to, team, now + 2200, 0};
    bool accepted = false;
    for (unsigned j = 1; j < v.count; j++) if (!seat_occupant(&v, j)) {
      accepted = t5_enter(bot, vehicle, j) != 0 || seat_occupant(&v, j) == bot;
      break;
    }
    if (!accepted && seat_occupant(&v, to) == bot) {
      if (a5_giant(vehicle, team)) a5_exit(bot, vehicle, to, &v);
      else t5_leave((unsigned)i, 0x5bdca916);
    }
    plog("test5 seat from=%u to=%u pending=1", from, to);
  }
  if (!r->vehicle) return;
  Addr bot = r->bot;
  if (now >= r->expires || r->player != player || r->vehicle != vehicle || r->seats != v.seats ||
      r->team != team || r->to >= v.count || r->from >= v.count || (from != r->from && from != r->to) ||
      t5_owned(bot) < 0 || spot_int(bot + 0x1c34) != team) goto cancel;
  Addr other = spot_ptr(bot + 0x1d38);
  if (other && other != vehicle && other != spot_ptr(bot + 0x1d18)) goto cancel;
  if (from == r->from) {
    Addr current = seat_occupant(&v, r->to);
    if (current == bot || now < r->retry_at) return;
    if (current) goto cancel;
    r->retry_at = now + 120;
    t5_enter(player, vehicle, r->to);
    if (seat_occupant(&v, r->to) != player || spot_int(player + 0x1d30) != r->to) return;
    r->retry_at = 0;
  }
  if (!seat_occupant(&v, r->from) && now >= r->retry_at) {
    r->retry_at = now + 150;
    t5_claim_enter(bot, vehicle, r->from);
  }
  if (seat_occupant(&v, r->from) == bot && spot_ptr(bot + 0x1d38) == vehicle && spot_int(bot + 0x1d30) == r->from) {
    plog("test5 seat from=%u to=%u confirmed=1 refill=1", r->from, r->to);
    *r = (SeatRequest){0};
  }
  return;
cancel:
  plog("test5 seat from=%u to=%u cancelled=1", r->from, r->to);
  *r = (SeatRequest){0};
}

static void t5_vacancy(Addr player, Addr vehicle, ULONGLONG now) {
  unsigned seat = vehicle ? spot_int(player + 0x1d30) : UINT32_MAX;
  if (!vehicle || !seat || t5_swap.vehicle || player != t5_driver.player || vehicle != t5_driver.vehicle)
    t5_driver.due = 0;
  else if (!t5_driver.seat)
    t5_driver.due = now + t5_driver_delay;
  t5_driver.player = player;
  t5_driver.vehicle = vehicle;
  t5_driver.seat = seat;
}

static void t5_takeover(Addr player, Addr vehicle) {
  CrewSnapshot v = {0};
  unsigned team = spot_int(player + 0x1c34), seat = spot_int(player + 0x1d30);
  if (!playing_team(team) || !seat || !t5_vehicle(vehicle, &v) || seat >= v.count ||
      seat_occupant(&v, seat) != player || seat_occupant(&v, 0) != 0) return;
  for (unsigned j = 1; j < v.count; ++j) {
    Addr p = seat_occupant(&v, j);
    if (p == player || t5_owned(p) < 0 || spot_ptr(p + 0x1d38) != vehicle ||
        spot_int(p + 0x1d30) != j || spot_int(p + 0x1c34) != team) continue;
    t5_claim_enter(p, vehicle, 0);
    plog("test5 takeover seat=%u confirmed=%u", j, seat_occupant(&v, 0) == p);
    break;
  }
}

static bool a5_board(Addr player, unsigned team) {
  unsigned n = spot_int(repair_mod + a5m->data_veh_count);
  if (n > 512 || !spot_ptr(player + 0x1d18) || t5_mounted(player)) return false;
  Addr full = 0, bot = 0, table = 0;
  unsigned first = 0;
  for (unsigned i = 0; i < n; i++) {
    CrewSnapshot row, v = {0};
    if (!spot_read(repair_mod + a5m->data_veh_list + i * sizeof row, &row, sizeof row) || !row.entity ||
        row.team != team || !a5_giant(row.entity, team) || !t5_vehicle(row.entity, &v) ||
        row.seats != v.seats || row.count != v.count) continue;
    for (unsigned j = 0; j < v.count; j++) {
      Addr who = seat_occupant(&v, j);
      if (!who) {
        t5_enter(player, row.entity, j);
        if (seat_occupant(&v, j) == player && spot_ptr(player + 0x1d38) == row.entity) return true;
        if (t5_mounted(player)) return false;
      } else if (t5_owned(who) >= 0 && spot_int(who + 0x1c34) == team && (!full || (!first && j))) {
        full = row.entity; table = v.seats; first = j; bot = who;
      }
    }
  }
  CrewSnapshot v = {0};
  if (!full || !a5_giant(full, team) || !t5_vehicle(full, &v) || v.seats != table ||
      t5_owned(bot) < 0 || spot_int(bot + 0x1c34) != team || !a5_exit(bot, full, first, &v)) return false;
  if (!seat_occupant(&v, first)) t5_enter(player, full, first);
  if (seat_occupant(&v, first) == player && spot_ptr(player + 0x1d38) == full) return true;
  if (!seat_occupant(&v, first) && t5_owned(bot) >= 0) t5_enter(bot, full, first);
  return false;
}

static void a5_vehicle_request(const T5BotView *live, unsigned op) {
  Addr p = live->player, vehicle = live->vehicle;
  if (!a5_dismount || !(t5_priority & T5_SEATS) || !playing_team(live->team) || !live->body) return;
  bool ok = false;
  if (op == 11 && (!vehicle || vehicle == live->body)) ok = a5_board(p, live->team);
  else if (op == 12 && vehicle && vehicle != live->body && a5_giant(vehicle, live->team)) {
    CrewSnapshot v = {0};
    if (t5_swap.player == p) t5_swap = (SeatRequest){0};
    if (t5_vehicle(vehicle, &v)) ok = a5_exit(p, vehicle, live->seat, &v);
  }
  plog("alpha5 behemoth action=%u confirmed=%u", op, ok);
}

static void t5_request_fixed(Addr player, Addr body, unsigned team, ULONGLONG now);
static void t5_yield_fixed(Addr player, Addr body, unsigned team);
#include "alpha5_server.inc"
static void t5_update_world(Addr manager, Addr slots, unsigned count, ULONGLONG now);

static struct {
  LONG64 last, peak;
  unsigned over50, changes;
  DWORD tid;
} t5_cadence;

static void t5_measure_gap(LONG64 start, DWORD tid) {
  static LONG64 threshold;
  if (!threshold) {
    LARGE_INTEGER hz;
    QueryPerformanceFrequency(&hz);
    threshold = hz.QuadPart / 20;
  }
  if (t5_cadence.last) {
    LONG64 gap = start - t5_cadence.last;
    if (gap > t5_cadence.peak) t5_cadence.peak = gap;
    if (gap > threshold) ++t5_cadence.over50;
    if (t5_cadence.tid != tid) ++t5_cadence.changes;
  }
  t5_cadence.tid = tid;
  t5_cadence.last = start;
}

static void t5_handle_roster(Addr manager, Addr slots, unsigned count) {
  static bool held;
  ULONGLONG now = GetTickCount64();
  if (spot_ptr(repair_mod + a5m->host_base) != t5_host) return;
  t5_check_team(slots, count, now);
  t5_update_world(manager, slots, count, now);
  if (alpha_server) {
    t5_server_input(slots, count, now);
    return;
  }
  if (!(t5_priority & (T5_SEATS | T5_TEAMS)) && !t5_fixed_yield) return;
  Addr local = t5_human;
  unsigned slot = t5_local_slot;
  T5BotView live;
  if (!local || slot >= count || spot_ptr(slots + 8 * slot) != local ||
      spot_ptr(local + 0x38) != spot_ptr(repair_mod + a5m->data_local_id) ||
      !t5_player_view(local, &live) || live.slot != slot) {
    t5_swap = (SeatRequest){0};
    Addr none = 0;
    t5_vacancy(0, 0, now);
    seat_keys(&none);
    return;
  }
  Addr vehicle = live.vehicle, body = live.body;
  if (vehicle == body) vehicle = 0;
  t5_request_fixed(local, vehicle ? 0 : body, live.team, now);
  bool down = (t5_priority & T5_TEAMS) && seat_input_focused() && (key_state(VK_F10) & 0x8000) &&
              !(key_state(VK_MENU) & 0x8000) && !(key_state(VK_CONTROL) & 0x8000) && !(key_state(VK_SHIFT) & 0x8000);
  bool change_team = down && !held && playing_team(live.team);
  held = down;
  if (change_team) {
    t5_team(t5_host + 0x3a06cf0, local, 3 - live.team, 1, 1);
    return;
  }
  if (!(t5_priority & T5_SEATS)) return;
  static bool toggle;
  bool pressed = a5_dismount && seat_input_focused() && (key_state(VK_F9) & 0x8000) &&
                 !(key_state(VK_MENU) & 0x8000) && !(key_state(VK_CONTROL) & 0x8000) && !(key_state(VK_SHIFT) & 0x8000);
  bool change = pressed && !toggle;
  toggle = pressed;
  if (change) { a5_vehicle_request(&live, vehicle ? 12 : 11); return; }
  unsigned keys = seat_keys(&vehicle);
  t5_vacancy(local, vehicle, now);
  bool takeover = t5_driver.due && now >= t5_driver.due;
  if (!keys && !t5_swap.vehicle && !takeover) return;
  T5Match m = {0};
  if (!vehicle || !t5_match(slots, count, 0, &m) || m.local != local) {
    t5_swap = (SeatRequest){0};
    t5_driver.due = 0;
    return;
  }
  if (keys || t5_swap.vehicle) t5_seat(local, vehicle, keys, now);
  if (takeover && !t5_swap.vehicle) {
    t5_driver.due = 0;
    t5_takeover(local, vehicle);
  }
}

static int t5_name(char *out, size_t size, unsigned number) {
  if (!number || number > 255 || size != 24) return 0;
  unsigned slot = number <= name_count ? name_slot(number - 1, name_count, 0) :
    name_count + name_slot(number - 1 - name_count, 255 - name_count, 0);
  return snprintf(out, size, "%s", bot_names[slot]);
}

static void t5_setup_priority(Addr mod, Addr host, const WCHAR *config) {
  t5_priority = T5_WORLD;
  t5_drive = GetPrivateProfileIntW(L"Bots", L"VehicleDrive", 1, config) != 0;
  t5_driver_delay = GetPrivateProfileIntW(L"OfflineAI", L"DriverDelay", 1500, config);
  if (t5_driver_delay > 5000) t5_driver_delay = 1500;
  if (GetPrivateProfileIntW(L"OfflineAI", L"SeatPriority", 1, config) == 1) t5_priority |= T5_SEATS;
  if (GetPrivateProfileIntW(L"OfflineAI", L"TeamPriority", 1, config) == 1) t5_priority |= T5_TEAMS;
  if (GetPrivateProfileIntW(L"OfflineAI", L"RandomBotNames", 1, config) == 1) {
    LARGE_INTEGER counter;
    QueryPerformanceCounter(&counter);
    name_seed = counter.LowPart ^ GetCurrentProcessId();
    load_bot_names(g_namespath);
    t5_priority |= T5_NAMES;
  }
  plog("test5 priority v4: mask=%u squad=%u", t5_priority, GetPrivateProfileIntW(L"Bots", L"Squad", 0, config));
  t5_host = host;
  if (spot_bytes(t5_host + 0xcf8490, "\x48\x8b\xc1\x48\x8b\x89\xa8\x11\x00\x00\x48\x3b\xd1", 13))
    t5_set_role = (void (*)(Addr, Addr))(t5_host + 0xcf8490);
  else
    plog("test5 elite stage=role_selector_unavailable");
  t5_enter = (NativeSeatEnter)(t5_host + 0xd48d60);
  t5_change = (NativeTeam)(t5_host + 0x1580730);
  t5_squad = (unsigned (*)(Addr))(mod + a5m->fn_squad);
  t5_set_squad = (BYTE (*)(Addr, Addr, unsigned, unsigned))(t5_host + 0x1580600);
  t5_assign = (void (*)(Addr, unsigned))(t5_host + 0xd56200);
  t5_leave = (void (*)(unsigned, unsigned))(mod + a5m->fn_leave);
}
