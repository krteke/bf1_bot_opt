/* Smoke cloud geometry and asset substring matching for Alpha v0.5 / v0.5.1 sight rules. */
static unsigned sight_reaction_ms;
static bool sight_smoke;

typedef struct { SpotVec pos; ULONGLONG from, until; } SightCloud;

static SRWLOCK sight_lock = SRWLOCK_INIT;
static SightCloud sight_clouds[32];
static unsigned sight_next;
static ULONGLONG sight_live_until;

static bool sight_asset_contains(Addr asset, const char *part) {
  Addr name = spot_ptr(asset + 0x10);
  char buf[192];
  for (size_t off = 0; name && off < sizeof(buf);) {
    size_t n = 4096 - ((name + off) & 4095);
    if (n > sizeof(buf) - off) n = sizeof(buf) - off;
    if (!spot_read(name + off, buf + off, n)) return false;
    if (memchr(buf + off, 0, n)) {
      for (const char *p = buf; *p; ++p) if (!_strnicmp(p, part, strlen(part))) return true;
      return false;
    }
    off += n;
  }
  return false;
}

static void sight_cloud_at(SpotVec pos, ULONGLONG now, unsigned delay) {
  AcquireSRWLockExclusive(&sight_lock);
  for (unsigned i = 0; i < 32; i++) {
    if (sight_clouds[i].until > now) continue;
    sight_next = i;
    break;
  }
  sight_clouds[sight_next] = (SightCloud){pos, now + delay, now + 18000};
  sight_next = (sight_next + 1) % 32;
  __atomic_store_n(&sight_live_until, now + 18000, __ATOMIC_RELAXED);
  ReleaseSRWLockExclusive(&sight_lock);
}

/* Clip to the cloud's height before testing the closest horizontal point. */
static bool sight_crosses(SpotVec a, SpotVec b, SpotVec center) {
  float dy = b.y - a.y, lo = 0, hi = 1, y = a.y - center.y;
  if (dy == 0) {
    if (fabsf(y) > 3.5f) return false;
  } else {
    float t0 = (-3.5f - y) / dy, t1 = (3.5f - y) / dy;
    lo = fmaxf(lo, fminf(t0, t1));
    hi = fminf(hi, fmaxf(t0, t1));
    if (hi < lo) return false;
  }
  float x = a.x - center.x, z = a.z - center.z, dx = b.x - a.x, dz = b.z - a.z;
  float d2 = dx * dx + dz * dz;
  float t = d2 > 0 ? fminf(hi, fmaxf(lo, -(x * dx + z * dz) / d2)) : lo;
  x += t * dx;
  z += t * dz;
  return x * x + z * z <= 9.5f * 9.5f;
}

static bool sight_obscured(SpotVec a, SpotVec b, ULONGLONG now) {
  bool hit = false;
  AcquireSRWLockShared(&sight_lock);
  for (unsigned i = 0; i < 32; i++) {
    const SightCloud *c = sight_clouds + i;
    if (now >= c->from && now < c->until && sight_crosses(a, b, c->pos)) { hit = true; break; }
  }
  ReleaseSRWLockShared(&sight_lock);
  return hit;
}
