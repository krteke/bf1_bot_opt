/* Alpha infantry only. Each rider has a separate short list of bots
   currently following them. Never change the shared roster or a hit. */
typedef struct { Addr shooter; ULONGLONG until; } T5Pursuit;
typedef struct {
  Addr player, body, horse;
  unsigned team;
  T5Pursuit active[8];
  SpotVec pos;
  ULONGLONG sampled;
  float vx, vz;
} T5Rider;
typedef struct {
  Addr body, horse;
  ULONGLONG start, last;
  bool lower;
} T5Burst;
static SRWLOCK t5_cavalry_lock = SRWLOCK_INIT;
static struct {
  unsigned limit, horse_pct, lag;
  T5Rider riders[255];
  T5Burst bursts[254];
  unsigned peak, redirected, blocked, fire, lowered, delayed;
} t5_cav;

static void t5_clear_riders(void) {
  memset(t5_cav.riders, 0, sizeof t5_cav.riders);
  memset(t5_cav.bursts, 0, sizeof t5_cav.bursts);
  t5_cav.peak = t5_cav.redirected = t5_cav.blocked = t5_cav.fire = t5_cav.lowered = t5_cav.delayed = 0;
}
static void t5_reset_cavalry(void) {
  AcquireSRWLockExclusive(&t5_cavalry_lock);
  t5_clear_riders();
  ReleaseSRWLockExclusive(&t5_cavalry_lock);
}
static void t5_read_cavalry(const WCHAR *file) {
  const WCHAR *s = L"OfflineAI";
  unsigned limit = profile_uint_setting(file, s, L"CavalryFocusLimit", 3, 8);
  unsigned horse = profile_uint_setting(file, s, L"HorseAimPercent", 65, 100);
  unsigned lag = profile_uint_setting(file, s, L"CavalryLagMs", 160, 350);
  AcquireSRWLockExclusive(&t5_cavalry_lock);
  t5_clear_riders();
  t5_cav.limit = limit;
  t5_cav.horse_pct = horse;
  t5_cav.lag = lag;
  ReleaseSRWLockExclusive(&t5_cavalry_lock);
  plog("solo cavalry limit=%u horse=%u lag=%u", limit, horse, lag);
}

static void t5_track_rider(T5Rider *r, SpotVec pos, ULONGLONG now) {
  ULONGLONG elapsed = now - r->sampled;
  if (r->sampled && elapsed < 80) return;
  if (!isfinite(pos.x) || !isfinite(pos.z)) return;
  r->vx = r->vz = 0;
  if (r->sampled && elapsed <= 500) {
    float seconds = elapsed * 0.001f;
    float vx = (pos.x - r->pos.x) / seconds, vz = (pos.z - r->pos.z) / seconds;
    if (vx * vx + vz * vz <= 25 * 25) { r->vx = vx; r->vz = vz; }
  }
  r->sampled = now;
  r->pos = pos;
}

static bool t5_focus(T5Rider *r, Addr shooter, ULONGLONG now) {
  if (!t5_cav.limit) return true;
  T5Pursuit *open = NULL;
  unsigned used = 0;
  for (unsigned i = 0; i < t5_cav.limit; i++) {
    T5Pursuit *p = r->active + i;
    if (p->until <= now) open = p;
    else if (p->shooter == shooter) {
      p->until = now + 800;
      return true;
    } else ++used;
  }
  if (!open) return false;
  *open = (T5Pursuit){shooter, now + 800};
  if (t5_is_human(r->player, 0) && t5_cav.peak < used + 1) t5_cav.peak = used + 1;
  return true;
}

static void t5_rider_aim(T5Command *cmd, unsigned bot, const T5Rider *r, float distance, ULONGLONG now) {
  bool local = t5_is_human(r->player, 0);
  if (local) ++t5_cav.fire;
  if (!(distance > 0 && distance < 1000) || !isfinite(cmd->yaw) || !isfinite(cmd->pitch)) return;
  T5Burst *b = t5_cav.bursts + bot;
  if (b->body != r->body || b->horse != r->horse || now - b->last > 300 || now - b->start >= 1200) {
    unsigned roll = bot_choice_hash((unsigned)now + bot * 257u + t5_epoch * 65537u);
    *b = (T5Burst){.body = r->body, .horse = r->horse, .start = now, .lower = roll % 100 < t5_cav.horse_pct};
  }
  b->last = now;
  float horizontal = fmaxf(3.0f, distance * cosf(cmd->pitch));
  if (b->lower) {
    float drop = atan2f(1.1f * cosf(cmd->pitch), fmaxf(3.0f, distance - 1.1f * sinf(cmd->pitch)));
    cmd->pitch = fmaxf(-1.4f, cmd->pitch - drop);
    if (local) ++t5_cav.lowered;
  }
  if (t5_cav.lag && now - r->sampled <= 500) {
    float lateral = r->vx * cosf(cmd->yaw) + r->vz * sinf(cmd->yaw);
    if (fabsf(lateral) < 0.5f) return;
    float error = atan2f(lateral * t5_cav.lag * 0.001f, horizontal);
    cmd->yaw += fmaxf(-0.18f, fminf(0.18f, error));
    const float turn = 6.28318530718f;
    if (cmd->yaw < 0) cmd->yaw += turn;
    else if (cmd->yaw >= turn) cmd->yaw -= turn;
    if (local) ++t5_cav.delayed;
  }
}

static bool t5_cavalry(Addr target, Addr body, unsigned bot, const SpotVec *pos,
                       T5Command *cmd, float distance, ULONGLONG now) {
  T5BotView rider, infantry;
  if (!t5_active() || !target || !body || bot >= 254 ||
      !t5_player_view(target, &rider) || rider.body != body || !rider.vehicle ||
      rider.vehicle == body || rider.slot >= 255 || !playing_team(rider.team) ||
      (spot_ptr(spot_ptr(rider.vehicle + 0x210)) != t5_host + 0x2cd8758 && /* ServerHorseHealthComponent */
       t5_model(rider.vehicle) != CLAIM_HORSE)) return true;
  Addr shooter = spot_ptr(repair_mod + a5m->data_bot_players + 8 * bot);
  if (t5_owned(shooter) != (int)bot || !t5_player_view(shooter, &infantry) ||
      !infantry.body || (infantry.vehicle && infantry.vehicle != infantry.body) ||
      infantry.team != 3 - rider.team) return true;
  AcquireSRWLockExclusive(&t5_cavalry_lock);
  T5Rider *r = t5_cav.riders + rider.slot;
  if (r->player != target || r->body != body || r->horse != rider.vehicle || r->team != rider.team)
    *r = (T5Rider){.player = target, .body = body, .horse = rider.vehicle, .team = rider.team};
  if (pos) t5_track_rider(r, *pos, now);
  bool allowed = t5_focus(r, shooter, now);
  if (!allowed && t5_is_human(target, 0)) {
    if (cmd) ++t5_cav.blocked;
    else ++t5_cav.redirected;
  }
  if (allowed && cmd) t5_rider_aim(cmd, bot, r, distance, now);
  ReleaseSRWLockExclusive(&t5_cavalry_lock);
  return allowed;
}

static void t5_report_cavalry(void) {
  AcquireSRWLockShared(&t5_cavalry_lock);
  unsigned peak = t5_cav.peak, redirected = t5_cav.redirected, blocked = t5_cav.blocked;
  unsigned fire = t5_cav.fire, lowered = t5_cav.lowered, delayed = t5_cav.delayed;
  ReleaseSRWLockShared(&t5_cavalry_lock);
  plog("solo rider peak=%u redirected=%u blocked=%u fire=%u lowered=%u delayed=%u",
       peak, redirected, blocked, fire, lowered, delayed);
}
